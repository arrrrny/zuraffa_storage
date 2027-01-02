// Unit tests for the MinioClient wrapper: error mapping, operation names,
// header sanitization and the request shapes. A loopback HTTP server stands in
// for MinIO: an HttpOverrides connection factory redirects the delegate's
// sockets to it, so the wrapper runs end to end without a server or a port in
// the endpoint. One group covers the reported defect instead: a full endpoint
// with a port, with no HttpOverrides.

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

    // zuraffa_minio owns the S3 -> AppFailure classification now: it keys on
    // the HTTP status, so a 403 is unauthenticated whatever its code says and
    // a 5xx is a storage failure whatever the body says. The wrapper's job is
    // to propagate that typed failure, never to swallow it.
    test('403 AccessDenied is unauthenticated', () async {
      expect(
        await s3Failure(status: 403, code: 'AccessDenied'),
        isA<UnauthenticatedFailure>(),
      );
    });

    test('a 500 AccessDenied is a storage failure', () async {
      expect(
        await s3Failure(status: 500, code: 'AccessDenied'),
        isA<StorageFailure>(),
      );
    });

    test('403 with another code is unauthenticated', () async {
      expect(
        await s3Failure(status: 403, code: 'XMinioInvalidObjectName'),
        isA<UnauthenticatedFailure>(),
      );
    });

    test('NoSuchKey off 404 is a storage failure', () async {
      expect(
        await s3Failure(status: 500, code: 'NoSuchKey'),
        isA<StorageFailure>(),
      );
    });

    test('NoSuchBucket off 404 is a storage failure', () async {
      expect(
        await s3Failure(status: 500, code: 'NoSuchBucket'),
        isA<StorageFailure>(),
      );
    });

    test('a bare 404 is not found', () async {
      expect(await s3Failure(status: 404), isA<NotFoundFailure>());
    });

    test('an unclassified S3 answer is a storage failure', () async {
      final failure = await s3Failure(
        status: 500,
        code: 'InternalError',
        message: 'boom',
      );
      expect(failure, isA<StorageFailure>());
      expect((failure as StorageFailure).code, 's3.500');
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

    test('a putObject failure is propagated', () async {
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
      expect(result.errorOrNull, isA<StorageFailure>());
    });

    test('a putObjectBytes failure is propagated', () async {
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
      expect(result.errorOrNull, isA<StorageFailure>());
    });

    test('a getObject failure is propagated', () async {
      server.status = 500;
      server.body = _s3Xml('InternalError', 'boom');
      final result = await _onServer(
        server,
        () => _client().getObject('bucket', 'key', context: kernel),
      );
      expect(result.errorOrNull, isA<StorageFailure>());
    });

    test('a deleteObject failure is propagated', () async {
      server.status = 500;
      final result = await _onServer(
        server,
        () => _client().deleteObject('bucket', 'key', context: kernel),
      );
      expect(result.errorOrNull, isA<StorageFailure>());
    });

    test('an fPutObject failure is propagated', () async {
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
      expect(result.errorOrNull, isA<StorageFailure>());
    });

    test('an fGetObject failure is propagated', () async {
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
      expect(result.errorOrNull, isA<StorageFailure>());
    });

    test('a statObject failure is propagated', () async {
      server.status = 500;
      final result = await _onServer(
        server,
        () => _client().statObject('bucket', 'key', context: kernel),
      );
      expect(result.errorOrNull, isA<StorageFailure>());
    });

    test('a copyObject failure is propagated with its source', () async {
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
      expect(result.errorOrNull, isA<StorageFailure>());
      expect(only().headers['x-amz-copy-source'], contains('src/sk'));
    });

    test('a presignedGetObject failure is propagated', () async {
      final result = await _onServer(
        server,
        () => _client().presignedGetObject('A', 'key', context: kernel),
      );
      expect(result.errorOrNull, isA<StorageFailure>());
      expect(result.errorOrNull!.code, 'minio');
    });

    test('a presignedPutObject failure is propagated', () async {
      final result = await _onServer(
        server,
        () => _client().presignedPutObject('A', 'key', context: kernel),
      );
      expect(result.errorOrNull, isA<StorageFailure>());
      expect(result.errorOrNull!.code, 'minio');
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

  group('listObjects', () {
    late _Loopback server;

    setUp(() async {
      server = _Loopback();
      await server.start();
    });

    tearDown(() => server.stop());

    test('consumes the Result stream into ObjectInfo entries', () async {
      server.body =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<ListBucketResult>'
          '<IsTruncated>false</IsTruncated>'
          '<Contents><Key>a.txt</Key><Size>3</Size><ETag>"ea"</ETag>'
          '<LastModified>2026-01-02T03:04:05.000Z</LastModified></Contents>'
          '<Contents><Key>dir/b.txt</Key><Size>5</Size><ETag>"eb"</ETag>'
          '<LastModified>2026-01-02T03:04:06.000Z</LastModified></Contents>'
          '</ListBucketResult>';

      final result = await _onServer(
        server,
        () => _client().listObjects('bucket', context: kernel),
      );

      final objects = result.valueOrNull!;
      expect(objects.map((object) => object.key), ['a.txt', 'dir/b.txt']);
      expect(objects.map((object) => object.size), [3, 5]);
      expect(objects.map((object) => object.etag), ['"ea"', '"eb"']);
    });

    test('an error event is propagated as Err', () async {
      server.status = 500;

      final result = await _onServer(
        server,
        () => _client().listObjects('bucket', context: kernel),
      );

      expect(result.errorOrNull, isA<StorageFailure>());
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

  group('endpoint with a port (#56)', () {
    test(
      'constructs with a port and round-trips PUT/GET with no HttpOverrides',
      () async {
        final server = _Loopback()..body = 'payload';
        await server.start();
        addTearDown(server.stop);
        final ctx = ZfaContext.root();
        final client = MinioClient(
          endpoint: 'http://127.0.0.1:${server.port}',
          accessKey: 'test-access-key',
          secretKey: 'test-secret-key',
        );
        addTearDown(client.close);

        final put = await client.putObject(
          bucket: 'bucket',
          key: 'key',
          data: 'payload',
          context: ctx,
        );
        expect(put.isOk, isTrue, reason: 'putObject over the ported endpoint');
        expect(server.requests.last.path, '/bucket/key');

        final get = await client.getObject('bucket', 'key', context: ctx);
        expect(get.isOk, isTrue);
        expect(get.valueOrNull, 'payload');
      },
    );

    test('a no-port endpoint still constructs', () {
      expect(
        () => MinioClient(
          endpoint: 'http://127.0.0.1',
          accessKey: 'a',
          secretKey: 's',
        ),
        returnsNormally,
      );
    });

    test('rejects endpoints with no scheme, no host, or an invalid port', () {
      for (final malformed in [
        '127.0.0.1:9000', // no scheme
        'localhost:9000', // no scheme
        'http://', // no host
        'http://host:notaport', // non-numeric port
        'http://host:99999', // out-of-range port
        'http://host:9000/path', // path, not a base URL
      ]) {
        expect(
          () =>
              MinioClient(endpoint: malformed, accessKey: 'a', secretKey: 's'),
          throwsArgumentError,
          reason: 'malformed endpoint "$malformed" must be rejected',
        );
      }
    });
  });
}
