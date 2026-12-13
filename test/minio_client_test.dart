// Unit tests for MinioClient's Result mapping and missing-object contract.
//
// The vendor error objects are produced by a real zuraffa_minio delegate
// talking to a loopback HTTP server. The delegate is built directly (rather
// than through MinioClient) because the wrapper's endpoint cannot carry a
// port; the pure mapping helpers under test are the same ones every request
// goes through.

import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_minio/minio.dart' as official;
import 'package:zuraffa_storage/zuraffa_storage.dart';

String _s3ErrorXml(String code, String message) =>
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<Error><Code>$code</Code><Message>$message</Message>'
    '<Resource>/bucket/key</Resource><RequestId>req-1</RequestId>'
    '<HostId>host-1</HostId></Error>';

/// Serves [statusCode] / [body] on a loopback port, runs [request] against a
/// delegate pointed at it, and returns the [official.MinioS3Error] it threw.
Future<official.MinioS3Error> _captureError({
  required int statusCode,
  String body = '',
  required Future<void> Function(official.Minio delegate) request,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((httpRequest) async {
    httpRequest.response.statusCode = statusCode;
    httpRequest.response.headers.contentType = ContentType(
      'application',
      'xml',
    );
    // A HEAD response carries no body; the stat path relies on the status.
    if (httpRequest.method != 'HEAD') {
      httpRequest.response.write(body);
    }
    await httpRequest.response.close();
  });
  final delegate = official.Minio(
    endPoint: '127.0.0.1',
    port: server.port,
    accessKey: 'test-key',
    secretKey: 'test-secret',
    useSSL: false,
  );
  try {
    await request(delegate);
    fail('expected the request to fail');
  } on official.MinioS3Error catch (error) {
    return error;
  } finally {
    delegate.close();
    await server.close(force: true);
  }
}

void main() {
  group('403 mapping distinguishes credentials from policy', () {
    test('InvalidAccessKeyId maps to UnauthenticatedFailure', () async {
      final error = await _captureError(
        statusCode: 403,
        body: _s3ErrorXml(
          'InvalidAccessKeyId',
          'The AWS Access Key Id you provided does not exist.',
        ),
        request: (delegate) async {
          await delegate.getObject('bucket', 'key');
        },
      );

      final failure = MinioClient.mapFailure(
        error,
        StackTrace.current,
        'getObject',
      );

      expect(failure, isA<UnauthenticatedFailure>());
    });

    test('SignatureDoesNotMatch maps to UnauthenticatedFailure', () async {
      final error = await _captureError(
        statusCode: 403,
        body: _s3ErrorXml(
          'SignatureDoesNotMatch',
          'The request signature we calculated does not match.',
        ),
        request: (delegate) async {
          await delegate.getObject('bucket', 'key');
        },
      );

      final failure = MinioClient.mapFailure(
        error,
        StackTrace.current,
        'getObject',
      );

      expect(failure, isA<UnauthenticatedFailure>());
    });

    test('AccessDenied maps to PolicyDeniedFailure', () async {
      final error = await _captureError(
        statusCode: 403,
        body: _s3ErrorXml('AccessDenied', 'Access Denied.'),
        request: (delegate) async {
          await delegate.getObject('bucket', 'key');
        },
      );

      final failure = MinioClient.mapFailure(
        error,
        StackTrace.current,
        'getObject',
      );

      expect(failure, isA<PolicyDeniedFailure>());
    });

    test('a bare 401 maps to UnauthenticatedFailure', () async {
      final error = await _captureError(
        statusCode: 401,
        request: (delegate) async {
          await delegate.getObject('bucket', 'key');
        },
      );

      final failure = MinioClient.mapFailure(
        error,
        StackTrace.current,
        'getObject',
      );

      expect(failure, isA<UnauthenticatedFailure>());
    });
  });

  group('missing object', () {
    test('a 404 NoSuchKey is recognized and maps to NotFoundFailure', () async {
      final error = await _captureError(
        statusCode: 404,
        body: _s3ErrorXml('NoSuchKey', 'The specified key does not exist.'),
        request: (delegate) async {
          await delegate.getObject('bucket', 'missing');
        },
      );

      expect(MinioClient.isMissingObject(error), isTrue);
      expect(
        MinioClient.mapFailure(error, StackTrace.current, 'getObject'),
        isA<NotFoundFailure>(),
      );
    });

    test(
      'a 404 HEAD is recognized (statObject carries no error code)',
      () async {
        final error = await _captureError(
          statusCode: 404,
          request: (delegate) async {
            await delegate.statObject('bucket', 'missing');
          },
        );

        expect(MinioClient.isMissingObject(error), isTrue);
      },
    );

    test('a 403 is not a missing object', () async {
      final error = await _captureError(
        statusCode: 403,
        body: _s3ErrorXml('AccessDenied', 'Access Denied.'),
        request: (delegate) async {
          await delegate.getObject('bucket', 'key');
        },
      );

      expect(MinioClient.isMissingObject(error), isFalse);
    });
  });
}
