import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/scan_status.dart';
import 'index_database.dart';
import 'scan_engine.dart';
import 'scan_runner.dart';

class _QueuedScan {
  const _QueuedScan(this.request, this.reset);

  final ScanRequest request;
  final bool reset;
}

class _ActiveScan {
  _ActiveScan(this.request, this.handle, this.reset);

  final ScanRequest request;
  final ScanHandle handle;
  final bool reset;
  StreamSubscription<ScanEvent>? subscription;
  ScanRequest? rescanAfterCancel;
}

/// Owns scan state for all buckets in this app session. One scan runs at a
/// time; other requests wait in a queue and show `waiting`.
class ScanManager extends ChangeNotifier {
  ScanManager({
    required this.db,
    required this.runner,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    db.resetStaleScans();
  }

  final IndexDatabase db;
  final ScanRunner runner;
  final DateTime Function() _clock;

  final Map<int, ScanStatus> _statuses = {};
  final List<_QueuedScan> _queue = [];
  _ActiveScan? _active;
  bool _disposed = false;

  ScanStatus statusFor(int scopeId) {
    final cached = _statuses[scopeId];
    if (cached != null) return cached;
    final fromDb = db.scanStatus(scopeId);
    final status = fromDb ?? ScanStatus(scopeId: scopeId);
    _statuses[scopeId] = status;
    return status;
  }

  void _setStatus(ScanStatus status, {bool notify = true}) {
    _statuses[status.scopeId] = status;
    db.writeScanStatus(status);
    if (notify && !_disposed) notifyListeners();
  }

  /// Starts a scan if this scope is idle. Complete, running or waiting scopes
  /// are left alone; a failed scope waits for [retry] or [rescan].
  void ensureScan(ScanRequest request) {
    final status = statusFor(request.scopeId);
    if (status.state != ScanState.idle) return;
    _enqueue(request, reset: false);
  }

  /// Starts a scan after a failure or cancel. Rows already indexed stay.
  void retry(ScanRequest request) {
    final status = statusFor(request.scopeId);
    if (status.state == ScanState.scanning || status.state == ScanState.waiting) {
      return;
    }
    _enqueue(request, reset: false);
  }

  /// Clears this bucket's rows and scans it again from page 1.
  void rescan(ScanRequest request) {
    final scopeId = request.scopeId;
    final active = _active;
    if (active != null && active.request.scopeId == scopeId) {
      active.rescanAfterCancel = request;
      active.handle.cancel();
      return;
    }
    _queue.removeWhere((item) => item.request.scopeId == scopeId);
    if (_active == null) {
      _start(request, reset: true);
    } else {
      _queue.add(_QueuedScan(request, true));
      _markWaiting(scopeId);
    }
  }

  void cancel(int scopeId) {
    final active = _active;
    if (active != null && active.request.scopeId == scopeId) {
      active.handle.cancel();
      return;
    }
    final before = _queue.length;
    _queue.removeWhere((item) => item.request.scopeId == scopeId);
    if (_queue.length != before) {
      _markIdle(scopeId);
    }
  }

  void _enqueue(ScanRequest request, {required bool reset}) {
    final scopeId = request.scopeId;
    if (_active == null) {
      _start(request, reset: reset);
      return;
    }
    _queue.removeWhere((item) => item.request.scopeId == scopeId);
    _queue.add(_QueuedScan(request, reset));
    _markWaiting(scopeId);
  }

  void _markWaiting(int scopeId) {
    final existing = statusFor(scopeId);
    _setStatus(
      existing.copyWith(
        state: ScanState.waiting,
        clearError: true,
        clearFinished: true,
        scannedCount: db.countObjects(scopeId),
      ),
    );
  }

  void _markIdle(int scopeId) {
    final existing = statusFor(scopeId);
    _setStatus(
      existing.copyWith(
        state: ScanState.idle,
        clearError: true,
        clearFinished: true,
        scannedCount: db.countObjects(scopeId),
      ),
    );
  }

  void _start(ScanRequest request, {required bool reset}) {
    final scopeId = request.scopeId;
    if (reset) {
      db.clearObjects(scopeId);
    }
    final status = ScanStatus(
      scopeId: scopeId,
      state: ScanState.scanning,
      startedUtc: _clock().toUtc(),
      scannedCount: db.countObjects(scopeId),
    );
    _setStatus(status);
    final handle = runner.start(request, reset: reset);
    final active = _ActiveScan(request, handle, reset);
    _active = active;
    active.subscription = handle.events.listen(
      (event) => _onEvent(scopeId, event),
      onError: (Object error, StackTrace stack) {
        _onEvent(scopeId, const ScanFailedEvent('Scan failed.'));
      },
    );
  }

  void _onEvent(int scopeId, ScanEvent event) {
    if (_disposed) return;
    final active = _active;
    if (active == null || active.request.scopeId != scopeId) return;
    final current = statusFor(scopeId);

    switch (event) {
      case ScanProgressEvent(:final count):
        _setStatus(
          current.copyWith(state: ScanState.scanning, scannedCount: count),
        );
      case ScanDoneEvent(:final count):
        _finishActive(active);
        _setStatus(
          current.copyWith(
            state: ScanState.complete,
            finishedUtc: _clock().toUtc(),
            clearError: true,
            scannedCount: count,
          ),
        );
        _startNext();
      case ScanCancelledEvent(:final count):
        _finishActive(active);
        _setStatus(
          current.copyWith(
            state: ScanState.idle,
            finishedUtc: _clock().toUtc(),
            clearError: true,
            scannedCount: count,
          ),
        );
        final followUp = active.rescanAfterCancel;
        if (followUp != null) {
          _start(followUp, reset: true);
        } else {
          _startNext();
        }
      case ScanFailedEvent(:final message):
        _finishActive(active);
        _setStatus(
          current.copyWith(
            state: ScanState.failed,
            finishedUtc: _clock().toUtc(),
            lastError: message,
            scannedCount: db.countObjects(scopeId),
          ),
        );
        _startNext();
    }
  }

  void _finishActive(_ActiveScan active) {
    final subscription = active.subscription;
    active.subscription = null;
    _active = null;
    subscription?.cancel();
    active.handle.dispose();
  }

  void _startNext() {
    if (_active != null || _queue.isEmpty) return;
    final next = _queue.removeAt(0);
    _start(next.request, reset: next.reset);
  }

  @override
  void dispose() {
    _disposed = true;
    final active = _active;
    _active = null;
    active?.subscription?.cancel();
    active?.handle.dispose();
    _queue.clear();
    super.dispose();
  }
}

/// Thrown nowhere; exported so callers can refer to the type without importing
/// the engine.
typedef ScanEngineCancel = ScanCancelledException;
