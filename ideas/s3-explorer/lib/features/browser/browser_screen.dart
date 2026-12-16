import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/filter_spec.dart';
import '../../models/scan_status.dart';
import '../connect/app_controller.dart';
import 'browser_controller.dart';
import 'browser_row.dart';
import 'filter_bar.dart';
import 'object_row.dart';
import 'scan_banner.dart';

class BrowserView extends StatefulWidget {
  const BrowserView({super.key, required this.controller});

  final AppController controller;

  @override
  State<BrowserView> createState() => _BrowserViewState();
}

class _BrowserViewState extends State<BrowserView> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _fragmentController = TextEditingController();
  final TextEditingController _minController = TextEditingController();
  final TextEditingController _maxController = TextEditingController();
  SizePreset _sizePreset = SizePreset.any;
  SizeUnit _minUnit = SizeUnit.mb;
  SizeUnit _maxUnit = SizeUnit.mb;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _fragmentController.dispose();
    _minController.dispose();
    _maxController.dispose();
    super.dispose();
  }

  void _onScroll() {
    final browser = widget.controller.browser;
    if (browser == null || !_scrollController.hasClients) return;
    if (!browser.hasMore || browser.isLoading || browser.isLoadingMore) return;
    if (browser.error != null) return;
    final position = _scrollController.position;
    if (position.maxScrollExtent - position.pixels <= 1200) {
      unawaited(browser.loadMore());
    }
  }

  void _onPresetChanged(SizePreset preset) {
    final browser = widget.controller.browser;
    if (browser == null) return;
    setState(() => _sizePreset = preset);
    switch (preset) {
      case SizePreset.any:
        browser.setSizeRange(null, null);
      case SizePreset.under1mb:
        browser.setSizeRange(0, 1024 * 1024 - 1);
      case SizePreset.between1mbAnd100mb:
        browser.setSizeRange(1024 * 1024, 100 * 1024 * 1024 - 1);
      case SizePreset.over100mb:
        browser.setSizeRange(100 * 1024 * 1024, null);
      case SizePreset.custom:
        break;
    }
  }

  void _applyCustomSizes() {
    final browser = widget.controller.browser;
    if (browser == null) return;
    int? parse(TextEditingController controller, SizeUnit unit) {
      final text = controller.text.trim();
      if (text.isEmpty) return null;
      final value = int.tryParse(text);
      if (value == null || value < 0) return null;
      return value * unit.multiplier;
    }

    browser.setSizeRange(
      parse(_minController, _minUnit),
      parse(_maxController, _maxUnit),
    );
  }

  void _clearAll() {
    final browser = widget.controller.browser;
    if (browser == null) return;
    _fragmentController.clear();
    _minController.clear();
    _maxController.clear();
    setState(() => _sizePreset = SizePreset.any);
    browser.clearFilters();
  }

  Future<void> _download(BrowserRow row) async {
    try {
      await widget.controller.downloadObject(row.key, knownSize: row.size);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Could not start the download. Check the folder and try again.')),
      );
    }
  }

  Future<void> _openObjectMenu(BuildContext context, BrowserRow row, Offset position) async {
    final overlayBox = Overlay.of(context).context.findRenderObject() as RenderBox?;
    final size = overlayBox?.size ?? MediaQuery.sizeOf(context);
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(position.dx, position.dy, 1, 1),
        Offset.zero & size,
      ),
      items: const [
        PopupMenuItem<String>(
          key: ValueKey('menu-download'),
          value: 'download',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.download_outlined, size: 20),
              SizedBox(width: 8),
              Text('Download'),
            ],
          ),
        ),
      ],
    );
    if (!mounted || selected != 'download') return;
    await _download(row);
  }

  @override
  Widget build(BuildContext context) {
    final browser = widget.controller.browser;
    if (browser == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: browser,
      builder: (context, _) {
        final rows = browser.visibleRows;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (browser.filterActive) ScanBanner(browser: browser),
            FilterBar(
              browser: browser,
              fragmentController: _fragmentController,
              onFragmentChanged: (value) {
                browser.setFragment(value);
                setState(() {});
              },
              sizePreset: _sizePreset,
              onSizePresetChanged: _onPresetChanged,
              minController: _minController,
              maxController: _maxController,
              minUnit: _minUnit,
              maxUnit: _maxUnit,
              onMinUnitChanged: (unit) => setState(() => _minUnit = unit),
              onMaxUnitChanged: (unit) => setState(() => _maxUnit = unit),
              onApplyCustomSizes: _applyCustomSizes,
              onClearAll: _clearAll,
            ),
            if (browser.filterActive)
              _SortHeader(browser: browser)
            else
              _Breadcrumbs(browser: browser),
            if (browser.error != null && rows.isNotEmpty)
              _InlineError(
                message: browser.error!,
                onRetry: () => browser.retry(),
              ),
            Expanded(child: _buildRows(context, browser, rows)),
          ],
        );
      },
    );
  }

  Widget _buildRows(BuildContext context, BrowserController browser, List<BrowserRow> rows) {
    if (browser.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (rows.isEmpty) {
      if (browser.error != null) {
        return _ErrorState(
          message: browser.error!,
          onRetry: () => browser.retry(),
        );
      }
      final String message;
      if (browser.filterActive) {
        final state = browser.scanStatus.state;
        message = (state == ScanState.scanning || state == ScanState.waiting)
            ? 'No results so far…'
            : 'No objects match these filters.';
      } else {
        message = 'This folder is empty.';
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(message, textAlign: TextAlign.center),
        ),
      );
    }
    final showFooter = browser.isLoadingMore;
    return Scrollbar(
      controller: _scrollController,
      child: ListView.builder(
        controller: _scrollController,
        itemExtent: 48,
        itemCount: rows.length + (showFooter ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= rows.length) {
            return const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          final row = rows[index];
          return ObjectRow(
            key: ValueKey('row-${row.key}'),
            row: row,
            onOpenFolder: row.isFolder ? () => browser.openFolder(row.key) : null,
            onOpenObjectMenu: row.isFolder
                ? null
                : (position) => _openObjectMenu(context, row, position),
          );
        },
      ),
    );
  }
}

class _SortHeader extends StatelessWidget {
  const _SortHeader({required this.browser});

  final BrowserController browser;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    Widget cell(String label, SortField field, int flex, {required bool alignRight}) {
      final active = browser.filter.sortField == field;
      final icon = active
          ? (browser.filter.sortDirection == SortDirection.asc
                ? Icons.arrow_upward
                : Icons.arrow_downward)
          : Icons.unfold_more;
      return Expanded(
        flex: flex,
        child: InkWell(
          key: ValueKey('sort-${field.name}'),
          onTap: () => browser.setSort(field),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
            child: Row(
              mainAxisAlignment: alignRight ? MainAxisAlignment.end : MainAxisAlignment.start,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(icon, size: 14, color: active ? scheme.primary : scheme.outline),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: scheme.surfaceContainerLow,
      child: Row(
        children: [
          const SizedBox(width: 32),
          cell('Name', SortField.name, 5, alignRight: false),
          cell('Size', SortField.size, 2, alignRight: true),
          const SizedBox(width: 12),
          cell('Modified', SortField.modified, 3, alignRight: true),
        ],
      ),
    );
  }
}

class _Breadcrumbs extends StatelessWidget {
  const _Breadcrumbs({required this.browser});

  final BrowserController browser;

  @override
  Widget build(BuildContext context) {
    final crumbs = browser.breadcrumbs;
    return Container(
      height: 40,
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            for (var i = 0; i < crumbs.length; i++) ...[
              if (i > 0)
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: Theme.of(context).colorScheme.outline,
                ),
              TextButton(
                key: ValueKey('crumb-${crumbs[i].prefix}'),
                onPressed: i == crumbs.length - 1
                    ? null
                    : () => browser.openFolder(crumbs[i].prefix),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  crumbs[i].label,
                  key: i == 0 ? const ValueKey('crumb-root') : null,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _InlineError extends StatelessWidget {
  const _InlineError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.errorContainer,
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: TextStyle(color: scheme.onErrorContainer)),
          ),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 40, color: Theme.of(context).colorScheme.error),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.tonal(
              key: const ValueKey('retry-list'),
              onPressed: onRetry,
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}
