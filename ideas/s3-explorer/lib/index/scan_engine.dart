import 'package:sqlite3/sqlite3.dart';

import '../models/object_models.dart';
import '../models/scan_status.dart';
import '../storage/storage_client.dart';
import 'index_store.dart';

/// Thrown by [ScanEngine] when a scan stops because it was cancelled. Rows
/// already inserted stay in the index.
class ScanCancelledException implements Exception {
  const ScanCancelledException(this.count);

  final int count;

  @override
  String toString() => 'Scan cancelled after $count objects.';
}

/// One full Bucket scan. Writes in one transaction per page.
class ScanEngine {
  ScanEngine({
    required this.db,
    required this.client,
    required this.scopeId,
    required this.bucket,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Database db;
  final StorageClient client;
  final int scopeId;
  final String bucket;
  final DateTime Function() _clock;

  Future<int> run({
    required bool clearExisting,
    required bool Function() isCancelled,
    void Function(int count)? onProgress,
    CancelToken? token,
    int maxKeys = 1000,
  }) async {
    final started = _clock().toUtc();
    if (clearExisting) {
      clearObjects(db, scopeId);
    }
    var count = countObjects(db, scopeId);
    writeScanStatus(
      db,
      ScanStatus(
        scopeId: scopeId,
        state: ScanState.scanning,
        startedUtc: started,
        scannedCount: count,
      ),
    );

    bool cancelledNow() => isCancelled() || (token?.isCancelled ?? false);

    try {
      String? continuationToken;
      while (true) {
        if (cancelledNow()) {
          throw ScanCancelledException(count);
        }
        final page = await client.listPage(
          bucket: bucket,
          continuationToken: continuationToken,
          maxKeys: maxKeys,
          cancel: token,
        );
        final indexed = page.objects.map(indexedObjectFor).toList(growable: false);
        insertObjectsPage(db, scopeId, indexed);
        count = countObjects(db, scopeId);
        writeScanStatus(
          db,
          ScanStatus(
            scopeId: scopeId,
            state: ScanState.scanning,
            startedUtc: started,
            scannedCount: count,
          ),
        );
        onProgress?.call(count);

        if (!page.isTruncated || page.nextToken == null || page.nextToken!.isEmpty) {
          break;
        }
        if (page.nextToken == continuationToken) {
          throw const StorageException(
            StorageErrorKind.badResponse,
            'The storage server sent the same page again.',
          );
        }
        continuationToken = page.nextToken;
      }

      if (cancelledNow()) {
        throw ScanCancelledException(count);
      }
      writeScanStatus(
        db,
        ScanStatus(
          scopeId: scopeId,
          state: ScanState.complete,
          startedUtc: started,
          finishedUtc: _clock().toUtc(),
          scannedCount: count,
        ),
      );
      return count;
    } catch (error) {
      final countNow = countObjects(db, scopeId);
      final cancelled =
          error is ScanCancelledException ||
          cancelledNow() ||
          (error is StorageException &&
              error.kind == StorageErrorKind.cancelled);
      if (cancelled) {
        writeScanStatus(
          db,
          ScanStatus(
            scopeId: scopeId,
            state: ScanState.idle,
            startedUtc: started,
            finishedUtc: _clock().toUtc(),
            scannedCount: countNow,
          ),
        );
        throw ScanCancelledException(countNow);
      }
      final message = error is StorageException
          ? error.message
          : 'Scan failed. Check the connection and try again.';
      writeScanStatus(
        db,
        ScanStatus(
          scopeId: scopeId,
          state: ScanState.failed,
          startedUtc: started,
          finishedUtc: _clock().toUtc(),
          lastError: message,
          scannedCount: countNow,
        ),
      );
      rethrow;
    }
  }
}
