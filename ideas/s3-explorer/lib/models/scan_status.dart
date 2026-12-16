enum ScanState { idle, waiting, scanning, complete, failed }

class ScanStatus {
  const ScanStatus({
    required this.scopeId,
    this.state = ScanState.idle,
    this.startedUtc,
    this.finishedUtc,
    this.lastError,
    this.scannedCount = 0,
  });

  final int scopeId;
  final ScanState state;
  final DateTime? startedUtc;
  final DateTime? finishedUtc;
  final String? lastError;
  final int scannedCount;

  ScanStatus copyWith({
    ScanState? state,
    DateTime? startedUtc,
    bool clearStarted = false,
    DateTime? finishedUtc,
    bool clearFinished = false,
    String? lastError,
    bool clearError = false,
    int? scannedCount,
  }) {
    return ScanStatus(
      scopeId: scopeId,
      state: state ?? this.state,
      startedUtc: clearStarted ? null : (startedUtc ?? this.startedUtc),
      finishedUtc: clearFinished ? null : (finishedUtc ?? this.finishedUtc),
      lastError: clearError ? null : (lastError ?? this.lastError),
      scannedCount: scannedCount ?? this.scannedCount,
    );
  }
}
