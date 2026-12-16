import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../index/index_database.dart';
import '../../index/scan_manager.dart';
import '../../index/scan_runner.dart';
import '../../models/filter_spec.dart';
import '../../models/object_models.dart';
import '../../models/scan_status.dart';
import '../../storage/storage_client.dart';
import 'browser_row.dart';

class Breadcrumb {
  const Breadcrumb(this.label, this.prefix);

  final String label;
  final String prefix;
}

/// State for one bucket view. Live listing and whole-bucket filter results
/// live side by side; only one is visible at a time.
class BrowserController extends ChangeNotifier {
  BrowserController({
    required this.bucket,
    required this.client,
    required this.db,
    required this.scanManager,
    required this.scanRequest,
    this.pageSize = 1000,
    this.filterPageSize = 200,
    this.debounceDuration = const Duration(milliseconds: 250),
  }) {
    _lastScanSignature = _signature(scanManager.statusFor(scopeId));
    scanManager.addListener(_onScanChanged);
  }

  final String bucket;
  final StorageClient client;
  final IndexDatabase db;
  final ScanManager scanManager;
  final ScanRequest scanRequest;
  final int pageSize;
  final int filterPageSize;
  final Duration debounceDuration;

  int get scopeId => scanRequest.scopeId;

  bool _disposed = false;

  // Live listing state
  String _prefix = '';
  String get prefix => _prefix;

  List<BrowserRow> rows = [];
  bool loadingInitial = false;
  bool loadingMore = false;
  bool liveHasMore = false;
  String? liveError;
  String? _nextToken;
  int _liveGeneration = 0;
  CancelToken? _liveCancel;

  // Filter state
  BucketFilter _filter = const BucketFilter();
  BucketFilter get filter => _filter;
  bool get filterActive => _filter.isActive;
  String _pendingFragment = '';
  Timer? _debounce;

  List<BrowserRow> filteredRows = [];
  bool filterLoading = false;
  bool filterLoadingMore = false;
  bool filterHasMore = false;
  String? filterError;
  int _filterGeneration = 0;
  bool _suppressScanReload = false;

  late String _lastScanSignature;

  ScanStatus get scanStatus => scanManager.statusFor(scopeId);

  List<BrowserRow> get visibleRows => filterActive ? filteredRows : rows;

  bool get isLoading => filterActive
      ? filterLoading && filteredRows.isEmpty
      : loadingInitial && rows.isEmpty;

  bool get isLoadingMore => filterActive ? filterLoadingMore : loadingMore;

  bool get hasMore => filterActive ? filterHasMore : liveHasMore;

  String? get error => filterActive ? filterError : liveError;

  List<Breadcrumb> get breadcrumbs {
    final result = <Breadcrumb>[Breadcrumb(bucket, '')];
    var built = '';
    for (final segment in _prefix.split('/')) {
      if (segment.isEmpty) continue;
      built += '$segment/';
      result.add(Breadcrumb(segment, built));
    }
    return result;
  }

  String _signature(ScanStatus status) =>
      '${status.state.name}:${status.scannedCount}:${status.lastError ?? ''}';

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  // ---------- Live listing ----------

  Future<void> loadInitial() => _reloadLive();

  Future<void> openFolder(String prefix) {
    var normalized = prefix;
    if (normalized.isNotEmpty && !normalized.endsWith('/')) {
      normalized = '$normalized/';
    }
    _prefix = normalized;
    return _reloadLive();
  }

  Future<void> reloadLive() => _reloadLive();

  Future<void> _reloadLive() async {
    _liveGeneration++;
    _liveCancel?.cancel();
    _liveCancel = null;
    loadingInitial = true;
    loadingMore = false;
    liveError = null;
    liveHasMore = false;
    _nextToken = null;
    rows = [];
    _safeNotify();
    await _fetchLivePage(first: true, generation: _liveGeneration);
  }

  Future<void> loadMoreLive() async {
    if (loadingInitial || loadingMore || !liveHasMore || liveError != null) {
      return;
    }
    final token = _nextToken;
    if (token == null) return;
    loadingMore = true;
    _safeNotify();
    await _fetchLivePage(
      first: false,
      generation: _liveGeneration,
      continuationToken: token,
    );
  }

  Future<void> _fetchLivePage({
    required bool first,
    required int generation,
    String? continuationToken,
  }) async {
    final requestPrefix = _prefix;
    final cancel = CancelToken();
    _liveCancel = cancel;
    try {
      final page = await client.listPage(
        bucket: bucket,
        prefix: requestPrefix,
        delimiter: '/',
        continuationToken: continuationToken,
        maxKeys: pageSize,
        cancel: cancel,
      );
      if (_disposed || generation != _liveGeneration) return;
      final newRows = _rowsFromPage(requestPrefix, page);
      rows = first ? newRows : [...rows, ...newRows];
      _nextToken = page.nextToken;
      liveHasMore = page.hasNextPage;
      liveError = null;
      loadingInitial = false;
      loadingMore = false;
      _liveCancel = null;
      _safeNotify();
    } on StorageException catch (error) {
      if (_disposed || generation != _liveGeneration) return;
      if (cancel.isCancelled || error.kind == StorageErrorKind.cancelled) {
        return;
      }
      liveError = error.message;
      loadingInitial = false;
      loadingMore = false;
      _liveCancel = null;
      _safeNotify();
    } catch (_) {
      if (_disposed || generation != _liveGeneration) return;
      liveError = 'Could not load this folder. Check the connection and try again.';
      loadingInitial = false;
      loadingMore = false;
      _liveCancel = null;
      _safeNotify();
    }
  }

  Future<void> retryLive() async {
    if (rows.isEmpty) {
      await _reloadLive();
      return;
    }
    liveError = null;
    loadingMore = false;
    _safeNotify();
    if (liveHasMore && _nextToken != null) {
      await loadMoreLive();
    }
  }

  List<BrowserRow> _rowsFromPage(String prefix, ObjectPage page) {
    final folders = <BrowserRow>[];
    for (final commonPrefix in page.commonPrefixes) {
      if (commonPrefix == prefix) continue;
      folders.add(BrowserRow.folder(commonPrefix));
    }
    folders.sort((a, b) {
      final byLower = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byLower != 0 ? byLower : a.name.compareTo(b.name);
    });

    final objects = <BrowserRow>[];
    for (final object in page.objects) {
      // Directory markers (keys ending with /) are not files.
      if (object.key.endsWith('/')) continue;
      if (object.key == prefix) continue;
      final name = object.key.startsWith(prefix)
          ? object.key.substring(prefix.length)
          : object.key;
      if (name.isEmpty) continue;
      objects.add(
        BrowserRow.object(
          key: object.key,
          name: name,
          size: object.size,
          modified: object.lastModified,
          type: categoryForKey(object.key),
        ),
      );
    }
    objects.sort((a, b) {
      final byLower = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byLower != 0 ? byLower : a.name.compareTo(b.name);
    });
    return [...folders, ...objects];
  }

  // ---------- Filters ----------

  void setFragment(String value) {
    _pendingFragment = value;
    _debounce?.cancel();
    _debounce = Timer(debounceDuration, () {
      _debounce = null;
      _filter = _filter.copyWith(fragment: _pendingFragment);
      _applyFilters();
    });
  }

  void setCategory(FileTypeCategory? category) {
    _debounce?.cancel();
    _debounce = null;
    _filter = _filter.copyWith(fragment: _pendingFragment, category: category);
    _applyFilters();
  }

  void setSizeRange(int? minBytes, int? maxBytes) {
    _debounce?.cancel();
    _debounce = null;
    _filter = _filter.copyWith(
      fragment: _pendingFragment,
      minBytes: minBytes,
      maxBytes: maxBytes,
    );
    _applyFilters();
  }

  void clearFilters() {
    _debounce?.cancel();
    _debounce = null;
    _pendingFragment = '';
    _filter = const BucketFilter();
    _applyFilters();
  }

  void setSort(SortField field) {
    final direction = _filter.sortField == field
        ? (_filter.sortDirection == SortDirection.asc
              ? SortDirection.desc
              : SortDirection.asc)
        : SortDirection.asc;
    _filter = _filter.copyWith(sortField: field, sortDirection: direction);
    if (_filter.isActive) {
      _debounce?.cancel();
      _debounce = null;
      if (_pendingFragment != _filter.fragment) {
        _filter = _filter.copyWith(fragment: _pendingFragment);
      }
      _applyFilters();
    } else {
      _safeNotify();
    }
  }

  void _applyFilters() {
    _debounce?.cancel();
    _debounce = null;
    _filterGeneration++;
    if (!_filter.isActive) {
      filterLoading = false;
      filterLoadingMore = false;
      filterError = null;
      filterHasMore = false;
      filteredRows = [];
      _safeNotify();
      return;
    }
    _suppressScanReload = true;
    scanManager.ensureScan(scanRequest);
    _suppressScanReload = false;
    unawaited(_reloadFiltered());
  }

  Future<void> _reloadFiltered() async {
    if (!_filter.isActive) return;
    final generation = ++_filterGeneration;
    filterLoading = true;
    filterLoadingMore = false;
    filterError = null;
    _safeNotify();
    try {
      final result = db.queryFiltered(
        scopeId,
        _filter,
        limit: filterPageSize,
        offset: 0,
      );
      if (_disposed || generation != _filterGeneration) return;
      filteredRows = result.map(_filteredRow).toList(growable: false);
      filterHasMore = result.length == filterPageSize;
      filterLoading = false;
      _safeNotify();
    } catch (_) {
      if (_disposed || generation != _filterGeneration) return;
      filterLoading = false;
      filterError = 'Could not run the filter on the local index.';
      _safeNotify();
    }
  }

  Future<void> loadMoreFiltered() async {
    if (!_filter.isActive ||
        filterLoading ||
        filterLoadingMore ||
        !filterHasMore ||
        filterError != null) {
      return;
    }
    final generation = _filterGeneration;
    filterLoadingMore = true;
    _safeNotify();
    try {
      final result = db.queryFiltered(
        scopeId,
        _filter,
        limit: filterPageSize,
        offset: filteredRows.length,
      );
      if (_disposed || generation != _filterGeneration) return;
      filteredRows = [...filteredRows, ...result.map(_filteredRow)];
      filterHasMore = result.length == filterPageSize;
      filterLoadingMore = false;
      _safeNotify();
    } catch (_) {
      if (_disposed || generation != _filterGeneration) return;
      filterLoadingMore = false;
      filterError = 'Could not load more filter results.';
      _safeNotify();
    }
  }

  BrowserRow _filteredRow(IndexedObject object) {
    return BrowserRow.object(
      key: object.key,
      name: object.key,
      size: object.sizeBytes,
      modified: object.modified,
      type: object.type,
    );
  }

  Future<void> loadMore() =>
      filterActive ? loadMoreFiltered() : loadMoreLive();

  Future<void> retry() => filterActive ? _reloadFiltered() : retryLive();

  void _onScanChanged() {
    if (_disposed) return;
    final status = scanManager.statusFor(scopeId);
    final signature = _signature(status);
    if (signature == _lastScanSignature) return;
    _lastScanSignature = signature;
    if (!_suppressScanReload && filterActive) {
      unawaited(_reloadFiltered());
    } else {
      _safeNotify();
    }
  }

  // Scan actions used by the banner.

  void cancelScan() => scanManager.cancel(scopeId);

  void retryScan() => scanManager.retry(scanRequest);

  void rescan() => scanManager.rescan(scanRequest);

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _liveCancel?.cancel();
    scanManager.removeListener(_onScanChanged);
    super.dispose();
  }
}
