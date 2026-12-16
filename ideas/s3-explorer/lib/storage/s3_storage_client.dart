import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../models/bucket_info.dart';
import '../models/object_models.dart';
import 's3_signing.dart';
import 'storage_client.dart';

/// Minimal S3 client: SigV4, path-style or virtual-hosted, GET only.
class S3StorageClient implements StorageClient {
  S3StorageClient(
    this.connection, {
    http.Client Function()? clientFactory,
    DateTime Function()? clock,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _clock = clock ?? DateTime.now {
    _endpoint = _parseEndpoint(connection.endpoint);
  }

  final StorageConnection connection;
  final Duration requestTimeout;
  final http.Client Function() _clientFactory;
  final DateTime Function() _clock;
  late final Uri _endpoint;

  static Uri _parseEndpoint(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw const StorageException(
        StorageErrorKind.endpoint,
        'Endpoint must be a valid http:// or https:// URL.',
      );
    }
    if (uri.hasQuery || uri.hasFragment) {
      throw const StorageException(
        StorageErrorKind.endpoint,
        'Endpoint must not include a query or a fragment.',
      );
    }
    return uri;
  }

  @override
  Future<List<BucketInfo>> listBuckets({CancelToken? cancel}) async {
    final body = await _getText(
      _buildTarget(),
      cancel,
      notFoundMessage: 'No buckets were found.',
    );
    final doc = _parseXml(body);
    final result = <BucketInfo>[];
    for (final bucket in doc.findAllElements('Bucket')) {
      final name = bucket.getElement('Name')?.innerText.trim();
      if (name == null || name.isEmpty) continue;
      final created = bucket.getElement('CreationDate')?.innerText.trim();
      result.add(
        BucketInfo(
          name: name,
          creationDate: created == null ? null : DateTime.tryParse(created)?.toUtc(),
        ),
      );
    }
    return result;
  }

  @override
  Future<ObjectPage> listPage({
    required String bucket,
    String prefix = '',
    String? delimiter,
    String? continuationToken,
    int maxKeys = 1000,
    CancelToken? cancel,
  }) async {
    final query = <String, String?>{
      'list-type': '2',
      'prefix': prefix.isEmpty ? null : prefix,
      'delimiter': delimiter,
      'continuation-token': continuationToken,
      'max-keys': maxKeys.toString(),
    };
    final body = await _getText(
      _buildTarget(bucket: bucket, query: query),
      cancel,
      notFoundMessage: 'Bucket not found.',
    );
    final doc = _parseXml(body);
    final root = doc.rootElement;
    if (root.name.local != 'ListBucketResult') {
      throw const StorageException(
        StorageErrorKind.badResponse,
        'The storage server sent an unexpected response.',
      );
    }
    try {
      final objects = <StorageObject>[];
      for (final node in root.findElements('Contents')) {
        final key = node.getElement('Key')?.innerText;
        if (key == null) continue;
        final size = int.tryParse(node.getElement('Size')?.innerText.trim() ?? '');
        final modified = node.getElement('LastModified')?.innerText.trim();
        objects.add(
          StorageObject(
            key: key,
            size: size ?? 0,
            lastModified: modified == null ? null : DateTime.tryParse(modified)?.toUtc(),
          ),
        );
      }
      final prefixes = <String>[];
      for (final node in root.findElements('CommonPrefixes')) {
        final prefixValue = node.getElement('Prefix')?.innerText;
        if (prefixValue != null && prefixValue.isNotEmpty) prefixes.add(prefixValue);
      }
      final truncated =
          (root.getElement('IsTruncated')?.innerText.trim().toLowerCase() ?? 'false') ==
          'true';
      final token = root.getElement('NextContinuationToken')?.innerText.trim();
      return ObjectPage(
        objects: objects,
        commonPrefixes: prefixes,
        isTruncated: truncated,
        nextToken: (token == null || token.isEmpty) ? null : token,
      );
    } on StorageException {
      rethrow;
    } catch (_) {
      throw const StorageException(
        StorageErrorKind.badResponse,
        'The storage server sent an unexpected response.',
      );
    }
  }

  @override
  Future<DownloadStream> openObject({
    required String bucket,
    required String key,
    CancelToken? cancel,
  }) async {
    final client = _clientFactory();
    void onCancel() => client.close();
    if (cancel?.isCancelled ?? false) {
      client.close();
      throw _cancelled;
    }
    cancel?.addListener(onCancel);

    try {
      final target = _buildTarget(bucket: bucket, key: key);
      final request = http.Request('GET', target.url)
        ..headers.addAll(_signedHeaders('GET', target));
      final sendFuture = client.send(request);
      final response = await _race(sendFuture, cancel);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await _race(response.stream.bytesToString(), cancel);
        throw _mapHttpError(
          response.statusCode,
          body,
          notFoundMessage: 'Object not found.',
        );
      }

      final length =
          response.contentLength ??
          int.tryParse(response.headers['content-length'] ?? '');
      final controller = StreamController<List<int>>();
      late StreamSubscription<List<int>> subscription;

      controller.onListen = () {
        subscription = response.stream.listen(
          controller.add,
          onError: (Object error, StackTrace stack) {
            cancel?.removeListener(onCancel);
            client.close();
            controller.addError(_mapError(error, cancel));
            controller.close();
          },
          onDone: () {
            cancel?.removeListener(onCancel);
            client.close();
            controller.close();
          },
          cancelOnError: true,
        );
      };
      controller.onPause = () => subscription.pause();
      controller.onResume = () => subscription.resume();
      controller.onCancel = () async {
        cancel?.removeListener(onCancel);
        await subscription.cancel();
        client.close();
      };

      return DownloadStream(stream: controller.stream, contentLength: length);
    } catch (error) {
      cancel?.removeListener(onCancel);
      client.close();
      throw _mapError(error, cancel);
    }
  }

  @override
  Future<void> close() async {}

  Future<String> _getText(
    _Target target,
    CancelToken? cancel, {
    required String notFoundMessage,
  }) async {
    final client = _clientFactory();
    void onCancel() => client.close();
    if (cancel?.isCancelled ?? false) {
      client.close();
      throw _cancelled;
    }
    cancel?.addListener(onCancel);
    try {
      final request = http.Request('GET', target.url)
        ..headers.addAll(_signedHeaders('GET', target));
      final sendFuture = client.send(request);
      final response = await _race(sendFuture, cancel);
      final body = await _race(response.stream.bytesToString(), cancel);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _mapHttpError(
          response.statusCode,
          body,
          notFoundMessage: notFoundMessage,
        );
      }
      return body;
    } catch (error) {
      throw _mapError(error, cancel);
    } finally {
      cancel?.removeListener(onCancel);
      client.close();
    }
  }

  Future<T> _race<T>(Future<T> future, CancelToken? cancel) {
    final withTimeout = future.timeout(requestTimeout);
    if (cancel == null) return withTimeout;
    return Future.any<T>([
      withTimeout,
      cancel.whenCancelled.then<T>((_) => throw _cancelled),
    ]);
  }

  _Target _buildTarget({
    String? bucket,
    String? key,
    Map<String, String?> query = const {},
  }) {
    final baseSegments = _endpoint.pathSegments.where((s) => s.isNotEmpty).toList();
    final String hostName;
    final List<String> segments;
    if (bucket == null) {
      hostName = _endpoint.host;
      segments = baseSegments;
    } else if (connection.pathStyle) {
      hostName = _endpoint.host;
      segments = [...baseSegments, bucket, if (key != null) ...key.split('/')];
    } else {
      hostName = '$bucket.${_endpoint.host}';
      segments = [...baseSegments, if (key != null) ...key.split('/')];
    }
    final canonicalUri = segments.isEmpty
        ? '/'
        : '/${segments.map((s) => S3Signing.uriEncode(s, encodeSlash: false)).join('/')}';
    final canonicalQuery = S3Signing.canonicalQuery(query);
    final authority = _endpoint.hasPort ? '$hostName:${_endpoint.port}' : hostName;
    final url = Uri.parse(
      '${_endpoint.scheme}://$authority$canonicalUri'
      '${canonicalQuery.isEmpty ? '' : '?$canonicalQuery'}',
    );
    return _Target(
      url: url,
      canonicalUri: canonicalUri,
      canonicalQuery: canonicalQuery,
      host: authority,
    );
  }

  Map<String, String> _signedHeaders(String method, _Target target) {
    final now = _clock().toUtc();
    final amz = S3Signing.amzDate(now);
    final payloadHash = S3Signing.emptyPayloadHash;
    final canonicalHeaders = <String, String>{
      'host': target.host,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amz,
    };
    final auth = S3Signing.authorization(
      method: method,
      canonicalUri: target.canonicalUri,
      canonicalQuery: target.canonicalQuery,
      headers: canonicalHeaders,
      payloadHash: payloadHash,
      now: now,
      accessKey: connection.accessKey,
      secretKey: connection.secretKey,
      region: connection.region,
    );
    return {
      'x-amz-date': amz,
      'x-amz-content-sha256': payloadHash,
      'authorization': auth,
    };
  }

  static const StorageException _cancelled = StorageException(
    StorageErrorKind.cancelled,
    'The request was cancelled.',
  );

  static XmlDocument _parseXml(String body) {
    try {
      return XmlDocument.parse(body);
    } on XmlException {
      throw const StorageException(
        StorageErrorKind.badResponse,
        'The storage server sent an unexpected response.',
      );
    }
  }

  static StorageException _mapHttpError(
    int status,
    String body, {
    required String notFoundMessage,
  }) {
    String? code;
    try {
      final doc = XmlDocument.parse(body);
      code = doc.findAllElements('Code').firstOrNull?.innerText.trim();
    } catch (_) {
      code = null;
    }

    const authCodes = {
      'AccessDenied',
      'InvalidAccessKeyId',
      'SignatureDoesNotMatch',
      'ExpiredToken',
      'TokenRefreshRequired',
    };
    const redirectCodes = {
      'PermanentRedirect',
      'Redirect',
      'TemporaryRedirect',
      'AuthorizationHeaderMalformed',
      'InvalidRegion',
      'IllegalLocationConstraintException',
    };

    if (status == 403 || (code != null && authCodes.contains(code))) {
      return const StorageException(
        StorageErrorKind.unauthorized,
        'Access denied. Check the access key, secret key and region.',
      );
    }
    if (code == 'NoSuchKey') {
      return StorageException(StorageErrorKind.notFound, notFoundMessage);
    }
    if (status == 404 || code == 'NoSuchBucket') {
      return StorageException(StorageErrorKind.notFound, notFoundMessage);
    }
    if (status == 301 ||
        status == 302 ||
        status == 307 ||
        (code != null && redirectCodes.contains(code))) {
      return const StorageException(
        StorageErrorKind.endpoint,
        'The server redirected the request. Check the endpoint and region.',
      );
    }
    final suffix = code == null || code.isEmpty ? '' : ', $code';
    return StorageException(
      StorageErrorKind.badResponse,
      'Storage server error (HTTP $status$suffix).',
    );
  }

  static StorageException _mapError(Object error, CancelToken? cancel) {
    if (error is StorageException) return error;
    if (cancel?.isCancelled ?? false) {
      return _cancelled;
    }
    if (error is TimeoutException) {
      return const StorageException(
        StorageErrorKind.timeout,
        'The server did not answer in time.',
      );
    }
    if (error is HandshakeException || error is TlsException) {
      return const StorageException(
        StorageErrorKind.tls,
        'The TLS certificate is not trusted. Use a trusted certificate or http:// on a local network.',
      );
    }
    if (error is SocketException ||
        error is HttpException ||
        error is http.ClientException) {
      return const StorageException(
        StorageErrorKind.endpoint,
        'Cannot reach the endpoint. Check the URL and network.',
      );
    }
    if (error is FormatException) {
      return const StorageException(
        StorageErrorKind.badResponse,
        'The storage server sent an unexpected response.',
      );
    }
    return const StorageException(
      StorageErrorKind.unknown,
      'The request failed. Check the endpoint and try again.',
    );
  }
}

class _Target {
  const _Target({
    required this.url,
    required this.canonicalUri,
    required this.canonicalQuery,
    required this.host,
  });

  final Uri url;
  final String canonicalUri;
  final String canonicalQuery;
  final String host;
}
