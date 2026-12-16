import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// AWS Signature Version 4 helpers for S3 GET requests (empty payload).
class S3Signing {
  S3Signing._();

  static final String emptyPayloadHash = sha256.convert(const <int>[]).toString();

  /// RFC 3986 encoding as AWS requires: only unreserved characters stay.
  static String uriEncode(String input, {bool encodeSlash = true}) {
    final bytes = utf8.encode(input);
    final out = StringBuffer();
    for (final byte in bytes) {
      final isUnreserved =
          (byte >= 0x41 && byte <= 0x5A) ||
          (byte >= 0x61 && byte <= 0x7A) ||
          (byte >= 0x30 && byte <= 0x39) ||
          byte == 0x2D || // -
          byte == 0x5F || // _
          byte == 0x2E || // .
          byte == 0x7E; // ~
      if (isUnreserved || (!encodeSlash && byte == 0x2F)) {
        out.writeCharCode(byte);
      } else {
        out.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return out.toString();
  }

  /// Canonical query string: encoded, sorted by key then value, null skipped.
  static String canonicalQuery(Map<String, String?> parameters) {
    final pairs = <MapEntry<String, String>>[];
    parameters.forEach((key, value) {
      if (value == null) return;
      pairs.add(
        MapEntry(uriEncode(key, encodeSlash: true), uriEncode(value, encodeSlash: true)),
      );
    });
    pairs.sort((a, b) {
      final byKey = a.key.compareTo(b.key);
      return byKey != 0 ? byKey : a.value.compareTo(b.value);
    });
    return pairs.map((e) => '${e.key}=${e.value}').join('&');
  }

  static String amzDate(DateTime now) {
    final utc = now.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${utc.year.toString().padLeft(4, '0')}${two(utc.month)}${two(utc.day)}'
        'T${two(utc.hour)}${two(utc.minute)}${two(utc.second)}Z';
  }

  static String dateStamp(DateTime now) {
    final utc = now.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${utc.year.toString().padLeft(4, '0')}${two(utc.month)}${two(utc.day)}';
  }

  /// Builds the Authorization header value. [headers] must use lowercase
  /// names and include `host` and `x-amz-date`.
  static String authorization({
    required String method,
    required String canonicalUri,
    required String canonicalQuery,
    required Map<String, String> headers,
    required String payloadHash,
    required DateTime now,
    required String accessKey,
    required String secretKey,
    required String region,
    String service = 's3',
  }) {
    final lower = <String, String>{
      for (final entry in headers.entries)
        entry.key.toLowerCase(): entry.value.trim(),
    };
    final names = lower.keys.toList()..sort();
    final canonicalHeaders = names.map((name) => '$name:${lower[name]}\n').join();
    final signedHeaders = names.join(';');
    final canonicalRequest =
        '$method\n$canonicalUri\n$canonicalQuery\n$canonicalHeaders\n'
        '$signedHeaders\n$payloadHash';

    final amz = lower['x-amz-date'] ?? amzDate(now);
    final stamp = amz.length >= 8 ? amz.substring(0, 8) : dateStamp(now);
    final scope = '$stamp/$region/$service/aws4_request';
    final stringToSign =
        'AWS4-HMAC-SHA256\n$amz\n$scope\n${sha256.convert(utf8.encode(canonicalRequest))}';

    final kDate = _hmac(utf8.encode('AWS4$secretKey'), stamp);
    final kRegion = _hmac(kDate, region);
    final kService = _hmac(kRegion, service);
    final kSigning = _hmac(kService, 'aws4_request');
    final signature = _hmacHex(kSigning, stringToSign);

    return 'AWS4-HMAC-SHA256 Credential=$accessKey/$scope, '
        'SignedHeaders=$signedHeaders, Signature=$signature';
  }

  static List<int> _hmac(List<int> key, String data) {
    return Hmac(sha256, key).convert(utf8.encode(data)).bytes;
  }

  static String _hmacHex(List<int> key, String data) {
    return Hmac(sha256, key).convert(utf8.encode(data)).toString();
  }
}

// Keeps the typed_data import meaningful for consumers that pass Uint8List.
typedef SignatureBytes = Uint8List;
