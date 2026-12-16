import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:s3_explorer/storage/s3_signing.dart';
import 'package:s3_explorer/storage/s3_storage_client.dart';
import 'package:s3_explorer/storage/storage_client.dart';

const _connection = StorageConnection(
  endpoint: 'http://localhost:9000',
  region: 'us-east-1',
  accessKey: 'AK',
  secretKey: 'SK-super-secret',
  pathStyle: true,
);

String? _header(http.BaseRequest request, String name) {
  for (final entry in request.headers.entries) {
    if (entry.key.toLowerCase() == name.toLowerCase()) return entry.value;
  }
  return null;
}

void main() {
  group('S3Signing', () {
    test('matches the AWS GET Object example vector', () {
      final now = DateTime.utc(2013, 5, 24);
      final amz = S3Signing.amzDate(now);
      expect(amz, '20130524T000000Z');
      final auth = S3Signing.authorization(
        method: 'GET',
        canonicalUri: '/test.txt',
        canonicalQuery: '',
        headers: {
          'host': 'examplebucket.s3.amazonaws.com',
          'range': 'bytes=0-9',
          'x-amz-content-sha256': S3Signing.emptyPayloadHash,
          'x-amz-date': amz,
        },
        payloadHash: S3Signing.emptyPayloadHash,
        now: now,
        accessKey: 'AKIAIOSFODNN7EXAMPLE',
        secretKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
        region: 'us-east-1',
      );
      expect(
        auth,
        'AWS4-HMAC-SHA256 '
        'Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, '
        'SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, '
        'Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41',
      );
    });

    test('encodes URI and query per AWS rules', () {
      expect(S3Signing.uriEncode('a b+c%d/e?f'), 'a%20b%2Bc%25d%2Fe%3Ff');
      expect(S3Signing.uriEncode('a b/c', encodeSlash: false), 'a%20b/c');
      expect(S3Signing.uriEncode('héllo'), 'h%C3%A9llo');
      expect(
        S3Signing.canonicalQuery({
          'prefix': 'photos/2024',
          'list-type': '2',
          'continuation-token': 'tok+1/2=',
          'skip': null,
          'marker': '',
        }),
        'continuation-token=tok%2B1%2F2%3D&list-type=2&marker=&prefix=photos%2F2024',
      );
    });
  });

  group('S3StorageClient', () {
    test('listBuckets sends a signed path-style request and parses buckets', () async {
      late http.Request captured;
      final client = S3StorageClient(
        _connection,
        clock: () => DateTime.utc(2026, 1, 2, 3, 4, 5),
        clientFactory: () => MockClient((request) async {
          captured = request;
          return http.Response(
            '<?xml version="1.0"?><ListAllMyBucketsResult>'
            '<Buckets><Bucket><Name>alpha</Name>'
            '<CreationDate>2024-01-02T03:04:05.000Z</CreationDate></Bucket>'
            '<Bucket><Name>beta</Name></Bucket></Buckets></ListAllMyBucketsResult>',
            200,
          );
        }),
      );

      final buckets = await client.listBuckets();
      expect(buckets.map((b) => b.name), ['alpha', 'beta']);
      expect(buckets.first.creationDate, DateTime.utc(2024, 1, 2, 3, 4, 5));
      expect(buckets.last.creationDate, isNull);

      expect(captured.method, 'GET');
      expect(captured.url.toString(), 'http://localhost:9000/');
      final auth = _header(captured, 'authorization')!;
      expect(auth, startsWith('AWS4-HMAC-SHA256 Credential=AK/20260102/us-east-1/s3/aws4_request'));
      expect(auth, contains('SignedHeaders=host;x-amz-content-sha256;x-amz-date'));
      expect(_header(captured, 'x-amz-date'), '20260102T030405Z');
      expect(_header(captured, 'x-amz-content-sha256'), S3Signing.emptyPayloadHash);
      expect(captured.headers.values.join(), isNot(contains('SK-super-secret')));
    });

    test('listPage encodes prefix, delimiter and continuation token and parses a page', () async {
      late http.Request captured;
      final client = S3StorageClient(
        _connection,
        clientFactory: () => MockClient((request) async {
          captured = request;
          return http.Response(
            '<ListBucketResult>'
            '<Name>my-bucket</Name><Prefix>photos/</Prefix><Delimiter>/</Delimiter>'
            '<IsTruncated>true</IsTruncated>'
            '<NextContinuationToken>tok+1/2=</NextContinuationToken>'
            '<Contents><Key>photos/a.jpg</Key><LastModified>2024-05-06T07:08:09.000Z</LastModified>'
            '<ETag>"e"</ETag><Size>1234</Size><StorageClass>STANDARD</StorageClass></Contents>'
            '<Contents><Key>photos/b c.png</Key><LastModified>2024-05-07T07:08:09.000Z</LastModified>'
            '<Size>50</Size></Contents>'
            '<CommonPrefixes><Prefix>photos/2024/</Prefix></CommonPrefixes>'
            '</ListBucketResult>',
            200,
          );
        }),
      );

      final page = await client.listPage(
        bucket: 'my-bucket',
        prefix: 'photos/',
        delimiter: '/',
        continuationToken: 'tok 1',
      );
      expect(page.objects.map((o) => o.key), ['photos/a.jpg', 'photos/b c.png']);
      expect(page.objects.first.size, 1234);
      expect(page.objects.first.lastModified, DateTime.utc(2024, 5, 6, 7, 8, 9));
      expect(page.commonPrefixes, ['photos/2024/']);
      expect(page.isTruncated, isTrue);
      expect(page.nextToken, 'tok+1/2=');
      expect(page.hasNextPage, isTrue);

      expect(captured.url.path, '/my-bucket');
      expect(captured.url.queryParameters, {
        'list-type': '2',
        'prefix': 'photos/',
        'delimiter': '/',
        'continuation-token': 'tok 1',
        'max-keys': '1000',
      });
    });

    test('virtual-hosted style uses the bucket as host and encodes keys', () async {
      late http.Request captured;
      final client = S3StorageClient(
        const StorageConnection(
          endpoint: 'https://s3.example.com',
          region: 'eu-west-1',
          accessKey: 'AK',
          secretKey: 'SK',
          pathStyle: false,
        ),
        clientFactory: () => MockClient((request) async {
          captured = request;
          return http.Response.bytes([1, 2, 3, 4], 200, headers: {'content-length': '4'});
        }),
      );

      final download = await client.openObject(bucket: 'photos', key: 'dir/a b+c.txt');
      final bytes = await download.stream.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(bytes, [1, 2, 3, 4]);
      expect(download.contentLength, 4);
      expect(captured.url.host, 'photos.s3.example.com');
      expect(captured.url.toString(), 'https://photos.s3.example.com/dir/a%20b%2Bc.txt');
      final auth = _header(captured, 'authorization')!;
      expect(auth, contains('Credential=AK/'));
      expect(auth, contains('/eu-west-1/s3/aws4_request'));
    });

    test('path-style keeps a base path and endpoint port', () async {
      late http.Request captured;
      final client = S3StorageClient(
        const StorageConnection(
          endpoint: 'http://localhost:9000/gateway/',
          region: 'us-east-1',
          accessKey: 'AK',
          secretKey: 'SK',
          pathStyle: true,
        ),
        clientFactory: () => MockClient((request) async {
          captured = request;
          return http.Response(
            '<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>',
            200,
          );
        }),
      );

      final page = await client.listPage(bucket: 'b');
      expect(page.objects, isEmpty);
      expect(page.hasNextPage, isFalse);
      expect(captured.url.toString(), 'http://localhost:9000/gateway/b?list-type=2&max-keys=1000');
    });

    test('maps 403 to unauthorized without leaking the secret', () async {
      final client = S3StorageClient(
        _connection,
        clientFactory: () => MockClient(
          (_) async => http.Response(
            '<Error><Code>SignatureDoesNotMatch</Code><Message>bad sig</Message></Error>',
            403,
          ),
        ),
      );
      await expectLater(
        client.listBuckets(),
        throwsA(
          isA<StorageException>()
              .having((e) => e.kind, 'kind', StorageErrorKind.unauthorized)
              .having((e) => e.message, 'message', contains('Access denied'))
              .having((e) => e.message, 'secret', isNot(contains('SK-super-secret'))),
        ),
      );
    });

    test('maps 404, redirect, invalid XML and bad endpoints', () async {
      Future<StorageException> failWith(int status, String body) async {
        final client = S3StorageClient(
          _connection,
          clientFactory: () => MockClient((_) async => http.Response(body, status)),
        );
        try {
          await client.listPage(bucket: 'b');
          fail('expected an exception');
        } on StorageException catch (e) {
          return e;
        }
      }

      final missing = await failWith(404, '<Error><Code>NoSuchBucket</Code></Error>');
      expect(missing.kind, StorageErrorKind.notFound);
      expect(missing.message, 'Bucket not found.');

      final redirect = await failWith(301, '<Error><Code>PermanentRedirect</Code></Error>');
      expect(redirect.kind, StorageErrorKind.endpoint);
      expect(redirect.message, contains('redirected'));

      final serverError = await failWith(500, '<Error><Code>InternalError</Code></Error>');
      expect(serverError.kind, StorageErrorKind.badResponse);
      expect(serverError.message, contains('HTTP 500'));
      expect(serverError.message, isNot(contains('SK')));

      final malformed = await failWith(200, 'not xml at all');
      expect(malformed.kind, StorageErrorKind.badResponse);

      expect(
        () => S3StorageClient(
          const StorageConnection(
            endpoint: 'localhost:9000',
            region: 'us-east-1',
            accessKey: 'AK',
            secretKey: 'SK',
            pathStyle: true,
          ),
        ),
        throwsA(isA<StorageException>().having((e) => e.kind, 'kind', StorageErrorKind.endpoint)),
      );
    });

    test('maps socket and TLS errors to clear messages', () async {
      StorageClient failing(Object error) => S3StorageClient(
        _connection,
        clientFactory: () => MockClient((_) async => throw error),
      );

      try {
        await failing(const SocketException('refused')).listBuckets();
        fail('expected an exception');
      } on StorageException catch (e) {
        expect(e.kind, StorageErrorKind.endpoint);
        expect(e.message, contains('Cannot reach'));
      }

      try {
        await failing(const HandshakeException('bad cert')).listBuckets();
        fail('expected an exception');
      } on StorageException catch (e) {
        expect(e.kind, StorageErrorKind.tls);
        expect(e.message, contains('TLS'));
      }
    });

    test('times out when the server does not answer', () async {
      final never = Completer<http.Response>();
      final client = S3StorageClient(
        _connection,
        requestTimeout: const Duration(milliseconds: 30),
        clientFactory: () => MockClient((_) => never.future),
      );
      await expectLater(
        client.listBuckets(),
        throwsA(isA<StorageException>().having((e) => e.kind, 'kind', StorageErrorKind.timeout)),
      );
    });

    test('cancel stops an in-flight request', () async {
      final never = Completer<http.Response>();
      final client = S3StorageClient(
        _connection,
        clientFactory: () => MockClient((_) => never.future),
      );
      final token = CancelToken();
      final future = client.listBuckets(cancel: token);
      Future<void>.delayed(const Duration(milliseconds: 10), token.cancel);
      await expectLater(
        future,
        throwsA(isA<StorageException>().having((e) => e.kind, 'kind', StorageErrorKind.cancelled)),
      );
    });

    test('already-cancelled token does not send a request', () async {
      var calls = 0;
      final client = S3StorageClient(
        _connection,
        clientFactory: () => MockClient((_) async {
          calls++;
          return http.Response('', 200);
        }),
      );
      final token = CancelToken()..cancel();
      await expectLater(
        client.listBuckets(cancel: token),
        throwsA(isA<StorageException>().having((e) => e.kind, 'kind', StorageErrorKind.cancelled)),
      );
      expect(calls, 0);
    });

    test('openObject maps error responses and UTF-8 does not break parsing', () async {
      final client = S3StorageClient(
        _connection,
        clientFactory: () => MockClient(
          (_) async => http.Response('<Error><Code>NoSuchKey</Code></Error>', 404),
        ),
      );
      await expectLater(
        client.openObject(bucket: 'b', key: 'missing'),
        throwsA(
          isA<StorageException>()
              .having((e) => e.kind, 'kind', StorageErrorKind.notFound)
              .having((e) => e.message, 'message', 'Object not found.'),
        ),
      );

      final unicode = S3StorageClient(
        _connection,
        clientFactory: () => MockClient((request) async {
          expect(request.url.path, contains('caf%C3%A9'));
          return http.Response.bytes(utf8.encode('café'), 200);
        }),
      );
      final stream = await unicode.openObject(bucket: 'b', key: 'café.txt');
      final bytes = await stream.stream.expand((x) => x).toList();
      expect(utf8.decode(bytes), 'café');
    });
  });

  test('CancelToken notifies listeners once', () {
    final token = CancelToken();
    var calls = 0;
    token.addListener(() => calls++);
    token.cancel();
    token.cancel();
    expect(calls, 1);
    expect(token.isCancelled, isTrue);
  });

  test('signing produces different signatures for different regions', () {
    final now = DateTime.utc(2026, 1, 1);
    String auth(String region) => S3Signing.authorization(
      method: 'GET',
      canonicalUri: '/',
      canonicalQuery: 'list-type=2&max-keys=1000',
      headers: {
        'host': 'localhost:9000',
        'x-amz-content-sha256': S3Signing.emptyPayloadHash,
        'x-amz-date': S3Signing.amzDate(now),
      },
      payloadHash: S3Signing.emptyPayloadHash,
      now: now,
      accessKey: 'AK',
      secretKey: 'SK',
      region: region,
    );
    expect(auth('us-east-1'), isNot(auth('eu-west-1')));
    expect(auth('us-east-1'), contains('/us-east-1/s3/aws4_request'));
  });

  test('openObject stream passes Uint8List chunks', () async {
    final client = S3StorageClient(
      _connection,
      clientFactory: () => MockClient(
        (_) async => http.Response.bytes(Uint8List.fromList([9, 8, 7]), 200),
      ),
    );
    final stream = await client.openObject(bucket: 'b', key: 'k');
    final chunks = await stream.stream.toList();
    expect(chunks.expand((c) => c), [9, 8, 7]);
  });
}
