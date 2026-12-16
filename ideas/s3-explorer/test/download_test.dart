import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:s3_explorer/features/downloads/download_manager.dart';
import 'package:s3_explorer/models/object_models.dart';
import 'package:s3_explorer/storage/storage_client.dart';

import 'fakes/fake_storage_client.dart';

Future<void> _waitUntil(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > timeout) fail('Timed out waiting for condition');
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

void main() {
  late Directory dir;
  late DownloadManager manager;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('s3_explorer_dl_');
    manager = DownloadManager(progressInterval: Duration.zero);
  });

  tearDown(() async {
    manager.dispose();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  String target(String name) => p.join(dir.path, name);

  test('streams to .part, renames on success and reports progress', () async {
    final bytes = List<int>.generate(100, (i) => i);
    final fake = FakeStorageClient(
      contents: {'b': {'dir/k.txt': bytes}},
      chunkSize: 10,
    );
    final states = <DownloadState>[];
    manager.addListener(() {
      final task = manager.tasks.first;
      if (states.isEmpty || states.last != task.state) states.add(task.state);
    });
    final task = manager.enqueue(
      client: fake,
      bucket: 'b',
      key: 'dir/k.txt',
      savePath: target('k.txt'),
    );
    expect(task.state, DownloadState.queued);
    await _waitUntil(() => task.state == DownloadState.done);
    expect(states, [DownloadState.queued, DownloadState.running, DownloadState.done]);
    expect(task.received, 100);
    expect(task.total, 100);
    expect(task.progress, 1.0);
    expect(task.error, isNull);
    expect(await File(target('k.txt')).readAsBytes(), bytes);
    expect(await File(target('k.txt.part')).exists(), isFalse);
    expect(task.fileName, 'k.txt');
  });

  test('desktop flow overwrites an existing target file', () async {
    await File(target('out.txt')).writeAsString('old');
    final fake = FakeStorageClient(contents: {'b': {'k': [1, 2, 3]}});
    final task = manager.enqueue(client: fake, bucket: 'b', key: 'k', savePath: target('out.txt'));
    await _waitUntil(() => task.state == DownloadState.done);
    expect(await File(target('out.txt')).readAsBytes(), [1, 2, 3]);
  });

  test('cancel during streaming deletes the .part file', () async {
    final bytes = List<int>.generate(100, (_) => 7);
    final fake = FakeStorageClient(
      contents: {'b': {'k.bin': bytes}},
      chunkSize: 10,
      chunkDelay: const Duration(milliseconds: 20),
    );
    final task = manager.enqueue(
      client: fake,
      bucket: 'b',
      key: 'k.bin',
      savePath: target('k.bin'),
      knownSize: 100,
    );
    await _waitUntil(() => task.state == DownloadState.running && task.received >= 10);
    expect(await File(target('k.bin.part')).exists(), isTrue);
    manager.cancel(task.id);
    await _waitUntil(() => task.state == DownloadState.cancelled);
    expect(task.error, isNull);
    expect(await File(target('k.bin')).exists(), isFalse);
    expect(await File(target('k.bin.part')).exists(), isFalse);
    expect(task.received, lessThan(100));
  });

  test('cancel before the server answers leaves no files', () async {
    final fake = FakeStorageClient(
      contents: {'b': {'k.bin': [1, 2, 3]}},
      openObjectDelay: const Duration(milliseconds: 40),
    );
    final task = manager.enqueue(client: fake, bucket: 'b', key: 'k.bin', savePath: target('k.bin'));
    await _waitUntil(() => task.state == DownloadState.running);
    manager.cancel(task.id);
    await _waitUntil(() => task.state == DownloadState.cancelled);
    expect(await File(target('k.bin')).exists(), isFalse);
    expect(await File(target('k.bin.part')).exists(), isFalse);
  });

  test('error during streaming deletes the .part file and keeps the message', () async {
    final fake = FakeStorageClient(
      openObjectHandler: (bucket, key, cancel) async {
        return DownloadStream(
          contentLength: 3,
          stream: (() async* {
            yield [1, 2, 3];
            throw const StorageException(StorageErrorKind.endpoint, 'Connection lost.');
          })(),
        );
      },
    );
    final task = manager.enqueue(client: fake, bucket: 'b', key: 'k', savePath: target('k'));
    await _waitUntil(() => task.state == DownloadState.failed);
    expect(task.error, 'Connection lost.');
    expect(await File(target('k')).exists(), isFalse);
    expect(await File(target('k.part')).exists(), isFalse);
  });

  test('missing object fails with the server message', () async {
    final fake = FakeStorageClient(contents: {});
    final task = manager.enqueue(client: fake, bucket: 'b', key: 'missing', savePath: target('missing'));
    await _waitUntil(() => task.state == DownloadState.failed);
    expect(task.error, 'Object not found.');
    expect(await File(target('missing')).exists(), isFalse);
    expect(await File(target('missing.part')).exists(), isFalse);
  });

  test('runs one download at a time in queue order', () async {
    final fake = FakeStorageClient(
      contents: {
        'b': {
          'k1': [1],
          'k2': [2],
          'k3': [3],
        },
      },
      chunkDelay: const Duration(milliseconds: 5),
    );
    final t1 = manager.enqueue(client: fake, bucket: 'b', key: 'k1', savePath: target('out1'));
    final t2 = manager.enqueue(client: fake, bucket: 'b', key: 'k2', savePath: target('out2'));
    final t3 = manager.enqueue(client: fake, bucket: 'b', key: 'k3', savePath: target('out3'));
    await _waitUntil(() => manager.active != null);
    expect(t1.state, DownloadState.running);
    expect(t2.state, DownloadState.queued);
    expect(t3.state, DownloadState.queued);
    expect(manager.queuedCount, 2);
    await _waitUntil(() => fake.openObjectCalls.isNotEmpty);
    expect(fake.openObjectCalls, ['b/k1']);

    await _waitUntil(() => [t1, t2, t3].every((t) => t.state == DownloadState.done));
    expect(fake.openObjectCalls, ['b/k1', 'b/k2', 'b/k3']);
    expect(await File(target('out1')).readAsBytes(), [1]);
    expect(await File(target('out2')).readAsBytes(), [2]);
    expect(await File(target('out3')).readAsBytes(), [3]);
    expect(manager.active, isNull);
    expect(manager.queuedCount, 0);
  });

  test('cancelling a queued download skips it', () async {
    final fake = FakeStorageClient(
      contents: {
        'b': {'k1': [1], 'k2': [2], 'k3': [3]},
      },
      chunkDelay: const Duration(milliseconds: 5),
    );
    final t1 = manager.enqueue(client: fake, bucket: 'b', key: 'k1', savePath: target('out1'));
    final t2 = manager.enqueue(client: fake, bucket: 'b', key: 'k2', savePath: target('out2'));
    final t3 = manager.enqueue(client: fake, bucket: 'b', key: 'k3', savePath: target('out3'));
    await _waitUntil(() => manager.active != null);
    manager.cancel(t2.id);
    expect(t2.state, DownloadState.cancelled);
    await _waitUntil(() => [t1, t2, t3].every((t) => t.state == DownloadState.done || t.state == DownloadState.cancelled));
    expect(t1.state, DownloadState.done);
    expect(t3.state, DownloadState.done);
    expect(fake.openObjectCalls, ['b/k1', 'b/k3']);
    expect(await File(target('out2')).exists(), isFalse);
  });

  test('known size gives determinate progress before headers arrive', () async {
    final fake = FakeStorageClient(
      contents: {'b': {'k': [1, 2, 3, 4]}},
      openObjectDelay: const Duration(milliseconds: 20),
    );
    final task = manager.enqueue(
      client: fake,
      bucket: 'b',
      key: 'k',
      savePath: target('k'),
      knownSize: 4,
    );
    await _waitUntil(() => task.state == DownloadState.running);
    expect(task.total, 4);
    expect(task.progress, 0.0);
    await _waitUntil(() => task.state == DownloadState.done);
    expect(task.progress, 1.0);
  });

  test('latestFinished and clearFinished', () async {
    final fake = FakeStorageClient(contents: {'b': {'k': [1]}});
    expect(manager.latestFinished, isNull);
    final task = manager.enqueue(client: fake, bucket: 'b', key: 'k', savePath: target('k'));
    await _waitUntil(() => task.state == DownloadState.done);
    expect(manager.latestFinished, same(task));
    manager.clearFinished();
    expect(manager.tasks, isEmpty);
    expect(manager.latestFinished, isNull);
  });
}
