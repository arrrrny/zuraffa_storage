// Unit tests for the MinioClient wrapper: error mapping, operation names,
// header sanitization and the request shapes. A loopback HTTP server stands in
// for MinIO: an HttpOverrides connection factory redirects the delegate's
// sockets to it, so the wrapper runs end to end without a server or a port in
// the endpoint.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_minio/minio.dart' as official;
import 'package:zuraffa_storage/zuraffa_storage.dart';

/// Redirects every socket the HTTP client opens to [port].
class _RedirectingOverrides extends HttpOverrides {
  _RedirectingOverrides(this.port);

  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionFactory = (uri, proxyHost, proxyPort) =>
        Socket.startConnect(InternetAddress.loopbackIPv4, port);
    return client;
  }
}

class _Request {
  _Request(this.method, this.uri, this.headers, this.body);

  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final Uint8List body;

  String get path => uri.path;
}

/// A loopback S3-ish server: records requests, answers [status]/[body].
class _Loopback {
  late HttpServer _server;
  final requests = <_Request>[];
  int status = 200;
  String body = '';
  bool abrupt = false;

  int get port => _server.port;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      final chunks = <int>[];
      await for (final chunk in request) {
        chunks.addAll(chunk);
      }
      final headers = <String, String>{};
      request.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(',');
      });
      requests.add(
        _Request(
          request.method,
          request.uri,
          headers,
          Uint8List.fromList(chunks),
        ),
      );
      if (abrupt) {
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.destroy();
        return;
      }
      request.response.statusCode = status;
      if (request.method != 'HEAD') request.response.write(body);
      await request.response.close();
    });
  }

  Future<void> stop() => _server.close(force: true);
}

Future<T> _onServer<T>(_Loopback server, Future<T> Function() body) {
  return HttpOverrides.runZoned(
    body,
    createHttpClient: (_) =>
        _RedirectingOverrides(server.port).createHttpClient(null),
  );
}

MinioClient _client({String endpoint = 'http://127.0.0.1'}) => MinioClient(
  endpoint: endpoint,
  accessKey: 'test-access-key',
  secretKey: 'test-secret-key',
);

String _s3Xml(String code, String message) =>
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<Error><Code>$code</Code><Message>$message</Message>'
    '<Resource>/bucket/key</Resource><RequestId>req-1</RequestId>'
    '<HostId>host-1</HostId></Error>';

void main() {
  final kernel = ZfaContext.root();

  group('mapFailure', () {
    final stackTrace = StackTrace.current;
    AppFailure map(Object error) =>
        MinioClient.mapFailure(error, stackTrace, 'op');

    test('an AppFailure passes through unchanged', () {
      final failure = AppFailure.network(message: 'x');
      expect(map(failure), same(failure));
    });

    test('a ZfaContextAbortedException answers its failure', () {
      final failure = AppFailure.cancelled(message: 'stop');
      expect(map(ZfaContextAbortedException(failure)), same(failure));
    });

    test('a TimeoutException maps to a timeout', () {
      expect(map(TimeoutException('slow')), isA<TimeoutFailure>());
    });

    final unauthenticated = <official.MinioError>[
      official.MinioAnonymousRequestError('anonymous'),
      official.MinioAccessKeyRequiredError('access key'),
      official.MinioSecretKeyRequiredError('secret key'),
    ];
    for (final error in unauthenticated) {
      test('${error.runtimeType} maps to unauthenticated', () {
        expect(map(error), isA<UnauthenticatedFailure>());
      });
    }

    test('a cancelled request maps to cancelled', () {
      expect(
        map(official.MinioRequestCancelledError('cancelled')),
        isA<CancelledFailure>(),
      );
    });

    final invalidArguments = <official.MinioError>[
      official.MinioInvalidBucketNameError('x'),
      official.MinioInvalidObjectNameError('x'),
      official.MinioInvalidArgumentError('x'),
      official.MinioExpiresParamError('x'),
      official.MinioInvalidDateError('x'),
      official.MinioInvalidPrefixError('x'),
      official.MinioIncorrectSizeError('x'),
      official.MinioInvalidXMLError('x'),
      official.MinioInvalidPortError('x'),
      official.MinioInvalidEndpointError('x'),
    ];
    for (final error in invalidArguments) {
      test('${error.runtimeType} maps to an invalid-argument unexpected', () {
        final failure = map(error);
        expect(failure, isA<UnexpectedFailure>());
        expect((failure as UnexpectedFailure).code, 'minio.invalid_argument');
      });
    }

    test('an unlisted MinioError maps to minio.error', () {
      final failure = map(official.MinioInvalidBucketPolicyError('x'));
      expect(failure, isA<UnexpectedFailure>());
      expect((failure as UnexpectedFailure).code, 'minio.error');
    });

    test('a SocketException is a connect network failure', () {
      final failure = map(const SocketException('refused'));
      expect(failure, isA<NetworkFailure>());
      final network = failure as NetworkFailure;
      expect(network.reason, NetworkFailureReason.connect);
      expect(network.vendorCode, 'socket');
    });

    test('a HandshakeException is a tls network failure', () {
      final failure = map(HandshakeException('bad certificate'));
      expect(failure, isA<NetworkFailure>());
      final network = failure as NetworkFailure;
      expect(network.reason, NetworkFailureReason.tls);
      expect(network.vendorCode, 'tls');
    });

    test('an HttpException is a protocol network failure', () {
      final failure = map(HttpException('bad response'));
      expect(failure, isA<NetworkFailure>());
      final network = failure as NetworkFailure;
      expect(network.reason, NetworkFailureReason.protocol);
      expect(network.vendorCode, 'http');
    });

    test('a FormatException is a boundary violation', () {
      expect(
        map(const FormatException('bad')),
        isA<BoundaryViolationFailure>(),
      );
    });

    test('an unknown error falls back to AppFailure.from', () {
      final error = StateError('boom');
      expect(
        map(error).runtimeType,
        AppFailure.from(error, stackTrace).runtimeType,
      );
    });
  });

  group('S3 error mapping', () {
    Future<AppFailure> s3Failure({
      required int status,
      String code = '',
      String message = 'm',
    }) async {
      final server = _Loopback()
        ..status = status
        ..body = code.isEmpty ? '' : _s3Xml(code, message);
      await server.start();
      addTearDown(server.stop);
      final result = await _onServer(
        server,
        () => _client().putObject(
          bucket: 'bucket',
          key: 'key',
          data: 'x',
          context: kernel,
        ),
      );
      expect(result.isErr, isTrue);
      return result.errorOrNull!;
    }

    test('403 InvalidAccessKeyId is unauthenticated', () async {
      expect(
        await s3Failure(status: 403, code: 'InvalidAccessKeyId'),
        isA<UnauthenticatedFailure>(),
      );
    });

    test('403 SignatureDoesNotMatch is unauthenticated', () async {
      expect(
        await s3Failure(status: 403, code: 'SignatureDoesNotMatch'),
        isA<UnauthenticatedFailure>(),
      );
    });

    test('a bare 401 is unauthenticated', () async {
      expect(await s3Failure(status: 401), isA<UnauthenticatedFailure>());
    });

    test('403 AccessDenied is policy denied', () async {
      expect(
        await s3Failure(status: 403, code: 'AccessDenied'),
        isA<PolicyDeniedFailure>(),
      );
    });

    test('AccessDenied off 403 is still policy denied', () async {
      expect(
        await s3Failure(status: 500, code: 'AccessDenied'),
        isA<PolicyDeniedFailure>(),
      );
    });

    test('403 with another code is still policy denied', () async {
      expect(
        await s3Failure(status: 403, code: 'XMinioInvalidObjectName'),
        isA<PolicyDeniedFailure>(),
      );
    });

    test('NoSuchKey off 404 is not found', () async {
      expect(
        await s3Failure(status: 500, code: 'NoSuchKey'),
        isA<NotFoundFailure>(),
      );
    });

    test('NoSuchBucket off 404 is not found', () async {
      expect(
        await s3Failure(status: 500, code: 'NoSuchBucket'),
        isA<NotFoundFailure>(),
      );
    });

    test('a bare 404 is not found', () async {
      expect(await s3Failure(status: 404), isA<NotFoundFailure>());
    });

    test('an unclassified S3 answer is a protocol network failure', () async {
      final failure = await s3Failure(
        status: 500,
        code: 'InternalError',
        message: 'boom',
      );
      expect(failure, isA<NetworkFailure>());
      final network = failure as NetworkFailure;
      expect(network.reason, NetworkFailureReason.protocol);
      expect(network.vendorCode, 'InternalError');
    });
  });

  group('request shapes', () {
    late _Loopback server;

    setUp(() async {
      server = _Loopback();
      await server.start();
    });

    tearDown(() => server.stop());

    _Request only() => server.requests.last;

    test('the default content type is sent when none is given', () async {
      await _onServer(
        server,
        () => _client().putObject(
          bucket: 'bucket',
          key: 'key',
          data: 'x',
          context: kernel,
        ),
      );
      expect(only().headers['content-type'], 'application/octet-stream');
    });

    test('the payload bytes are forwarded', () async {
      await _onServer(
        server,
        () => _client().putObject(
          bucket: 'bucket',
          key: 'key',
          data: 'payload',
          context: kernel,
        ),
      );
      expect(only().body, utf8.encode('payload'));
    });

    test(
      'an abrupt close is a network failure carrying the transport error',
      () async {
        server.abrupt = true;
        final result = await _onServer(
          server,
          () => _client().putObject(
            bucket: 'bucket',
            key: 'key',
            data: 'x',
            context: kernel,
          ),
        );
        final failure = result.errorOrNull!;
        expect(failure, isA<NetworkFailure>());
        // The delegate wraps the closed socket in a ClientException; the point
        // of the pin is that the abrupt path is exercised and its message is
        // kept, not swallowed into a generic failure.
        expect(failure.message, contains('Connection closed'));
      },
    );

    test('an explicit content type is sent', () async {
      await _onServer(
        server,
        () => _client().putObject(
          bucket: 'bucket',
          key: 'key',
          data: 'x',
          contentType: 'text/plain',
          context: kernel,
        ),
      );
      expect(only().headers['content-type'], 'text/plain');
    });

    test('the bytes default content type is sent', () async {
      await _onServer(
        server,
        () => _client().putObjectBytes(
          bucket: 'bucket',
          key: 'key',
          bytes: Uint8List(1),
          context: kernel,
        ),
      );
      expect(only().headers['content-type'], 'application/octet-stream');
    });

    test('metadata headers are forwarded', () async {
      await _onServer(
        server,
        () => _client().putObject(
          bucket: 'bucket',
          key: 'key',
          data: 'x',
          metadata: {'k': 'v'},
          context: kernel,
        ),
      );
      expect(only().headers['x-amz-meta-k'], 'v');
    });

    test('no metadata header is sent for a null map', () async {
      await _onServer(
        server,
        () => _client().putObject(
          bucket: 'bucket',
          key: 'key',
          data: 'x',
          context: kernel,
        ),
      );
      expect(
        only().headers.keys.where((name) => name.startsWith('x-amz-meta-')),
        isEmpty,
      );
    });

    group('header value sanitization', () {
      Future<String?> sentValue(String value) async {
        await _onServer(
          server,
          () => _client().putObject(
            bucket: 'bucket',
            key: 'key',
            data: 'x',
            metadata: {'k': value},
            context: kernel,
          ),
        );
        return only().headers['x-amz-meta-k'];
      }

      test('normalizes CR/LF/TAB to spaces', () async {
        expect(await sentValue('a\r\n\tb'), 'a b');
      });

      test('keeps dashes untouched', () async {
        expect(await sentValue('a-b'), 'a-b');
      });

      test('keeps 511 and 512 ASCII characters verbatim', () async {
        expect(await sentValue('a' * 511), 'a' * 511);
        expect(await sentValue('a' * 512), 'a' * 512);
      });

      test('compacts 513 ASCII characters', () async {
        final value = await sentValue('a' * 513);
        expect(value, '[sanitized len=513] ${'a' * 200}...');
      });

      test('keeps code 32 and 126', () async {
        expect(await sentValue('a~b c'), 'a~b c');
      });

      test('replaces code 31 and 127 with a preview', () async {
        expect(
          await sentValue('a${String.fromCharCode(31)}'),
          '[sanitized len=2] a?',
        );
        expect(
          await sentValue('a${String.fromCharCode(127)}'),
          '[sanitized len=2] a?',
        );
      });

      test('collapses runs of spaces in the preview', () async {
        expect(await sentValue('a  b é'), '[sanitized len=6] a b ?');
      });

      test('keeps a tilde inside a sanitized preview', () async {
        expect(await sentValue('a~é'), '[sanitized len=3] a~?');
      });

      test('resets the space run after a non-space character', () async {
        expect(await sentValue('a b c é'), '[sanitized len=7] a b c ?');
      });

      test('truncates the preview at 200 code units', () async {
        final value = await sentValue('é' * 201);
        expect(value, '[sanitized len=201] ${'?' * 200}...');
      });
    });

    test('a failure names the putObject operation', () async {
      server.status = 500;
      final result = await _onServer(
        server,
        () => _client().putObject(
          bucket: 'bucket',
          key: 'key',
          data: 'x',
          context: kernel,
        ),
      );
      expect(result.errorOrNull!.message, contains('putObject(bucket/key)'));
    });

    test('a failure names the putObjectBytes operation', () async {
      server.status = 500;
      final result = await _onServer(
        server,
        () => _client().putObjectBytes(
          bucket: 'bucket',
          key: 'key',
          bytes: Uint8List(1),
          context: kernel,
        ),
      );
      expect(
        result.errorOrNull!.message,
        contains('putObjectBytes(bucket/key)'),
      );
    });

    test('a failure names the getObject operation', () async {
      server.status = 500;
      final result = await _onServer(
        server,
        () => _client().getObject('bucket', 'key', context: kernel),
      );
      expect(result.errorOrNull!.message, contains('getObject(bucket/key)'));
    });

    test('a failure names the deleteObject operation', () async {
      server.status = 500;
      final result = await _onServer(
        server,
        () => _client().deleteObject('bucket', 'key', context: kernel),
      );
      expect(result.errorOrNull!.message, contains('deleteObject(bucket/key)'));
    });

    test('a failure names the fPutObject operation', () async {
      server.status = 500;
      final dir = await Directory.systemTemp.createTemp('mutation-fput');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/payload.txt')..writeAsStringSync('x');
      final result = await _onServer(
        server,
        () => _client().fPutObject(
          bucket: 'bucket',
          key: 'key',
          filePath: file.path,
          context: kernel,
        ),
      );
      expect(result.errorOrNull!.message, contains('fPutObject(bucket/key)'));
    });

    test('a failure names the fGetObject operation', () async {
      server.status = 500;
      final dir = await Directory.systemTemp.createTemp('mutation-fget');
      addTearDown(() => dir.delete(recursive: true));
      final result = await _onServer(
        server,
        () => _client().fGetObject(
          bucket: 'bucket',
          key: 'key',
          filePath: '${dir.path}/out.txt',
          context: kernel,
        ),
      );
      expect(result.errorOrNull!.message, contains('fGetObject(bucket/key)'));
    });

    test('a failure names the statObject operation', () async {
      server.status = 500;
      final result = await _onServer(
        server,
        () => _client().statObject('bucket', 'key', context: kernel),
      );
      expect(result.errorOrNull!.message, contains('statObject(bucket/key)'));
    });

    test('a failure names the copyObject operation and source', () async {
      server.status = 500;
      final result = await _onServer(
        server,
        () => _client().copyObject(
          srcBucket: 'src',
          srcKey: 'sk',
          destBucket: 'dst',
          destKey: 'dk',
          context: kernel,
        ),
      );
      expect(
        result.errorOrNull!.message,
        contains('copyObject(src/sk -> dst/dk)'),
      );
      expect(only().headers['x-amz-copy-source'], contains('src/sk'));
    });

    test('a failure names the presignedGetObject operation', () async {
      final result = await _onServer(
        server,
        () => _client().presignedGetObject('A', 'key', context: kernel),
      );
      expect(
        result.errorOrNull!.message,
        contains('presignedGetObject(A/key)'),
      );
    });

    test('a failure names the presignedPutObject operation', () async {
      final result = await _onServer(
        server,
        () => _client().presignedPutObject('A', 'key', context: kernel),
      );
      expect(
        result.errorOrNull!.message,
        contains('presignedPutObject(A/key)'),
      );
    });

    test('presigned URLs default to a seven-day expiry', () async {
      final get = await _onServer(
        server,
        () => _client().presignedGetObject('bucket', 'key', context: kernel),
      );
      expect(get.valueOrNull, contains('X-Amz-Expires=604800'));
      final put = await _onServer(
        server,
        () => _client().presignedPutObject('bucket', 'key', context: kernel),
      );
      expect(put.valueOrNull, contains('X-Amz-Expires=604800'));
    });

    test('a getObject 404 answers null', () async {
      server.status = 404;
      final result = await _onServer(
        server,
        () => _client().getObject('bucket', 'missing', context: kernel),
      );
      expect(result.valueOrNull, isNull);
    });

    test('a statObject 404 answers null', () async {
      server.status = 404;
      final result = await _onServer(
        server,
        () => _client().statObject('bucket', 'missing', context: kernel),
      );
      expect(result.valueOrNull, isNull);
    });
  });

  group('_guard logging', () {
    late _Loopback server;

    setUp(() async {
      server = _Loopback()..status = 500;
      await server.start();
    });

    tearDown(() => server.stop());

    test('a mapped failure is logged as a warning', () async {
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);

      await _onServer(
        server,
        () => _client().putObject(
          bucket: 'bucket',
          key: 'key',
          data: 'x',
          context: kernel,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(records, isNotEmpty);
      expect(records.first.level, Level.WARNING);
      expect(records.first.message, contains('putObject(bucket/key) failed'));
    });
  });
}
