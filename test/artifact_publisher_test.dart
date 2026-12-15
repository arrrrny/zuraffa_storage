// Unit tests for the artifact-publishing capability: ArtifactContext,
// ArtifactHook dispatch and MinIOArtifactHook key building.
//
// These tests run without any external dependencies (no MinIO needed).

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

// ---------------------------------------------------------------------------
// Test hooks that capture the ArtifactContext for inspection
// ---------------------------------------------------------------------------

class CapturingHook extends ArtifactHook {
  ArtifactContext? lastArtifact;
  int callCount = 0;

  @override
  String get id => 'test-capturing';

  @override
  Future<Result<void, AppFailure>> onPublish(
    ArtifactContext artifact, {
    required ZfaContext context,
  }) async {
    lastArtifact = artifact;
    callCount++;
    return const Ok<void, AppFailure>(null);
  }
}

class RejectingHook extends ArtifactHook {
  int checkCount = 0;

  @override
  String get id => 'test-rejecting';

  @override
  bool shouldPublish(ArtifactContext artifact) {
    checkCount++;
    return false;
  }

  @override
  Future<Result<void, AppFailure>> onPublish(
    ArtifactContext artifact, {
    required ZfaContext context,
  }) async {
    fail('Should not be called');
  }
}

class ThrowingHook extends ArtifactHook {
  @override
  String get id => 'test-throwing';

  @override
  Future<Result<void, AppFailure>> onPublish(
    ArtifactContext artifact, {
    required ZfaContext context,
  }) async {
    throw Exception('Hook exploded');
  }
}

class ThrowingShouldPublishHook extends ArtifactHook {
  @override
  String get id => 'test-throwing-should-publish';

  @override
  bool shouldPublish(ArtifactContext artifact) {
    throw Exception('shouldPublish exploded');
  }

  @override
  Future<Result<void, AppFailure>> onPublish(
    ArtifactContext artifact, {
    required ZfaContext context,
  }) async {
    fail('Should not be called');
  }
}

/// A fake [MinioClient] that captures calls without connecting to any server.
///
/// Extends [MinioClient] using a dummy endpoint that satisfies the parent
/// constructor validation.
class CapturingMinioClient extends MinioClient {
  CapturingMinioClient()
    : super(
        endpoint: 'https://artifacts.zuzu.dev',
        accessKey: 'test-access-key',
        secretKey: 'test-secret-key',
      );

  Map<String, String>? lastMetadata;
  String? lastBucket;
  String? lastKey;
  String? lastContentType;
  String? lastData;
  Uint8List? lastBytes;

  @override
  Future<Result<void, AppFailure>> putObject({
    required String bucket,
    required String key,
    required String data,
    String contentType = 'application/octet-stream',
    Map<String, String>? metadata,
    required ZfaContext context,
  }) async {
    lastBucket = bucket;
    lastKey = key;
    lastContentType = contentType;
    lastMetadata = metadata;
    lastData = data;
    return const Ok<void, AppFailure>(null);
  }

  @override
  Future<Result<void, AppFailure>> putObjectBytes({
    required String bucket,
    required String key,
    required Uint8List bytes,
    String contentType = 'application/octet-stream',
    Map<String, String>? metadata,
    required ZfaContext context,
  }) async {
    lastBucket = bucket;
    lastKey = key;
    lastContentType = contentType;
    lastMetadata = metadata;
    lastBytes = bytes;
    return const Ok<void, AppFailure>(null);
  }
}

void main() {
  final ZfaContext kernel = ZfaContext.root();

  group('ArtifactContext', () {
    test('creates with required fields and defaults', () {
      final artifact = ArtifactContext(
        id: 'test-123',
        data: 'hello',
        contentType: 'text/plain',
        reason: 'failure',
      );

      expect(artifact.id, 'test-123');
      expect(artifact.data, 'hello');
      expect(artifact.contentType, 'text/plain');
      expect(artifact.reason, 'failure');
      expect(artifact.source, isNull);
      expect(artifact.label, isNull);
      expect(artifact.metadata, isEmpty);
      expect(artifact.stackTrace, isNull);
      expect(artifact.pathSegments, isEmpty);
      expect(artifact.timestamp, isNotNull);
    });

    test('pathSegments defaults to empty list', () {
      final artifact = ArtifactContext(
        id: 'test',
        data: 'x',
        contentType: 'text/plain',
        reason: 'debug',
      );

      expect(artifact.pathSegments, equals(const <String>[]));
    });

    test('pathSegments is passed through', () {
      final artifact = ArtifactContext(
        id: 'test',
        data: 'x',
        contentType: 'text/plain',
        reason: 'failure',
        pathSegments: ['tr', 'gratis'],
      );

      expect(artifact.pathSegments, equals(['tr', 'gratis']));
    });

    test('convenience getters work correctly', () {
      final failArtifact = ArtifactContext(
        id: 'f',
        data: '<html></html>',
        contentType: 'text/html',
        reason: 'failure',
      );
      expect(failArtifact.reason, 'failure');
      expect(failArtifact.reason == 'scan', isFalse);
      expect(failArtifact.isText, isTrue);
      expect(failArtifact.isBinary, isFalse);
      expect(failArtifact.isHtml, isTrue);
      expect(failArtifact.isImage, isFalse);
      expect(failArtifact.dataAsString, '<html></html>');
      expect(failArtifact.dataAsBytes, isNull);

      final scanArtifact = ArtifactContext(
        id: 's',
        data: Uint8List(10),
        contentType: 'image/jpeg',
        reason: 'scan',
      );
      expect(scanArtifact.reason == 'failure', isFalse);
      expect(scanArtifact.reason, 'scan');
      expect(scanArtifact.isText, isFalse);
      expect(scanArtifact.isBinary, isTrue);
      expect(scanArtifact.isImage, isTrue);
      expect(scanArtifact.dataAsString, isNull);
      expect(scanArtifact.dataAsBytes, isNotNull);
    });

    test('typed metadata access', () {
      final artifact = ArtifactContext(
        id: 'test',
        data: '',
        contentType: 'text/plain',
        reason: 'debug',
        metadata: {'count': 42, 'name': 'test'},
      );

      expect(artifact.get<int>('count'), 42);
      expect(artifact.get<String>('name'), 'test');
      expect(artifact.get<String>('missing'), isNull);
    });
  });

  group('ArtifactPublisher', () {
    late ArtifactPublisher publisher;
    late CapturingHook hook;

    setUp(() {
      publisher = ArtifactPublisher();
      hook = CapturingHook();
      publisher.register(hook);
    });

    test('publish() passes all fields to hook', () async {
      await publisher.publish(
        ArtifactContext(
          id: 'abc-123',
          data: 'test data',
          contentType: 'text/html; charset=utf-8',
          reason: 'failure',
          source: 'TestSource',
          label: 'TestLabel',
          metadata: {'key': 'value'},
          pathSegments: ['seg1', 'seg2'],
        ),
        context: kernel,
      );

      expect(hook.callCount, 1);
      final artifact = hook.lastArtifact!;
      expect(artifact.id, 'abc-123');
      expect(artifact.data, 'test data');
      expect(artifact.contentType, 'text/html; charset=utf-8');
      expect(artifact.reason, 'failure');
      expect(artifact.source, 'TestSource');
      expect(artifact.label, 'TestLabel');
      expect(artifact.metadata, {'key': 'value'});
      expect(artifact.pathSegments, ['seg1', 'seg2']);
    });

    test(
      'publish() answers a pre-cancelled context without running hooks',
      () async {
        final cancellation = CancellationToken()..cancel('operator');
        final result = await publisher.publish(
          ArtifactContext(
            id: 'x',
            data: 'data',
            contentType: 'text/plain',
            reason: 'debug',
          ),
          context: ZfaContext.root(cancellation: cancellation),
        );

        expect(result.isErr, isTrue);
        expect(result.errorOrNull, isA<CancelledFailure>());
        expect(hook.callCount, 0);
      },
    );

    test('publish() with empty pathSegments by default', () async {
      await publisher.publish(
        ArtifactContext(
          id: 'x',
          data: 'data',
          contentType: 'text/plain',
          reason: 'debug',
        ),
        context: kernel,
      );

      expect(hook.lastArtifact!.pathSegments, isEmpty);
    });

    test('hooks are called in priority order', () async {
      final order = <String>[];

      publisher.clear();
      publisher.register(_OrderTrackingHook('low', 0, order));
      publisher.register(_OrderTrackingHook('high', 100, order));
      publisher.register(_OrderTrackingHook('mid', 50, order));

      await publisher.publish(
        ArtifactContext(
          id: 'test',
          data: 'x',
          contentType: 'text/plain',
          reason: 'debug',
        ),
        context: kernel,
      );

      expect(order, ['low', 'mid', 'high']);
    });

    test('shouldPublish filters hooks', () async {
      final rejecting = RejectingHook();
      publisher.register(rejecting);

      await publisher.publish(
        ArtifactContext(
          id: 'test',
          data: 'x',
          contentType: 'text/plain',
          reason: 'debug',
        ),
        context: kernel,
      );

      expect(rejecting.checkCount, greaterThanOrEqualTo(1));
      expect(hook.callCount, 1); // CapturingHook still runs
    });

    test('hook exception does not block other hooks', () async {
      publisher.register(ThrowingHook());

      final result = await publisher.publish(
        ArtifactContext(
          id: 'test',
          data: 'x',
          contentType: 'text/plain',
          reason: 'debug',
        ),
        context: kernel,
      );

      expect(hook.callCount, 1);
      expect(result.isErr, isTrue);
    });

    test('a throwing shouldPublish does not abort dispatch', () async {
      publisher.register(ThrowingShouldPublishHook());

      final result = await publisher.publish(
        ArtifactContext(
          id: 'test',
          data: 'x',
          contentType: 'text/plain',
          reason: 'debug',
        ),
        context: kernel,
      );

      // The other hook still ran and the throw became a typed failure.
      expect(hook.callCount, 1);
      expect(result.isErr, isTrue);
    });

    test('register replaces hook with same id', () async {
      final hook2 = CapturingHook();
      publisher.register(hook2); // Same id as hook

      await publisher.publish(
        ArtifactContext(
          id: 'test',
          data: 'x',
          contentType: 'text/plain',
          reason: 'debug',
        ),
        context: kernel,
      );

      expect(hook.callCount, 0); // replaced
      expect(hook2.callCount, 1);
    });

    test('unregister removes a hook by id', () {
      expect(publisher.unregister('test-capturing'), isTrue);
      expect(publisher.hooks, isEmpty);
      expect(publisher.unregister('test-capturing'), isFalse);
    });
  });

  group('MinIOArtifactHook metadata sanitization', () {
    late CapturingMinioClient client;
    late MinIOArtifactHook hook;

    setUp(() {
      client = CapturingMinioClient();
      hook = MinIOArtifactHook(client: client, bucket: 'artifacts');
    });

    test('sanitizes unsafe metadata keys and values before upload', () async {
      const url =
          'https://www.google.com.tr/async/oapv?udm=28&q=Amazon’un%20Secimi%20Finish%20Quantum%20100%20Kapsul%20Bulasik%20Makinesi%20Deterjani%20Tableti%20Kokusuz&async=very-long-value';

      final result = await hook.onPublish(
        ArtifactContext(
          id: 'artifact-123',
          data: '<html>hello</html>',
          contentType: 'text/html; charset=utf-8',
          reason: 'success',
          source: 'ScrapeProvider',
          label: 'ScrapeSuccess',
          metadata: {
            'URL Value': '$url\nline-two',
            'emoji': 'finish 😅 kapsül',
            'statusCode': 200,
          },
        ),
        context: kernel,
      );

      expect(result.isOk, isTrue);
      final metadata = client.lastMetadata;
      expect(metadata, isNotNull);
      expect(metadata!['artifact-reason'], 'success');
      expect(metadata['artifact-source'], 'ScrapeProvider');
      expect(metadata['artifact-label'], 'ScrapeSuccess');
      expect(metadata.keys, contains('ctx-url-value'));
      expect(metadata.keys, contains('ctx-emoji'));
      expect(metadata.keys, contains('ctx-statuscode'));
      expect(metadata.keys, isNot(contains('ctx-URL Value')));

      for (final value in metadata.values) {
        expect(value.contains('\n'), isFalse);
        expect(value.contains('\r'), isFalse);
        expect(
          value.codeUnits.every((code) => code >= 32 && code <= 126),
          isTrue,
        );
      }

      // The sanitized value may be longer than the original when the
      // "[sanitized len=N] preview" wrapper is added.
      expect(metadata['ctx-url-value'], contains('[sanitized len='));
      expect(
        metadata['ctx-url-value']!.codeUnits.every((c) => c >= 32 && c <= 126),
        isTrue,
      );
      expect(metadata['ctx-emoji'], contains('[sanitized len='));
      expect(
        client.lastKey,
        'success/scrape_provider/scrape_success/artifact-123.html',
      );
    });

    test('a failed upload answers the typed failure', () async {
      final failing = _FailingMinioClient();
      final failingHook = MinIOArtifactHook(client: failing, bucket: 'b');
      final result = await failingHook.onPublish(
        ArtifactContext(
          id: 'x',
          data: 'x',
          contentType: 'text/plain',
          reason: 'debug',
        ),
        context: kernel,
      );
      expect(result.isErr, isTrue);
      expect(result.errorOrNull, isA<NetworkFailure>());
    });
  });
}

class _OrderTrackingHook extends ArtifactHook {
  _OrderTrackingHook(this._id, this._priority, this._order);

  final String _id;
  final int _priority;
  final List<String> _order;

  @override
  String get id => _id;

  @override
  int get priority => _priority;

  @override
  Future<Result<void, AppFailure>> onPublish(
    ArtifactContext artifact, {
    required ZfaContext context,
  }) async {
    _order.add(_id);
    return const Ok<void, AppFailure>(null);
  }
}

class _FailingMinioClient extends MinioClient {
  _FailingMinioClient()
    : super(
        endpoint: 'https://artifacts.zuzu.dev',
        accessKey: 'test-access-key',
        secretKey: 'test-secret-key',
      );

  @override
  Future<Result<void, AppFailure>> putObject({
    required String bucket,
    required String key,
    required String data,
    String contentType = 'application/octet-stream',
    Map<String, String>? metadata,
    required ZfaContext context,
  }) async {
    return Result<void, AppFailure>.err(
      AppFailure.network(
        message: 'connection reset',
        reason: NetworkFailureReason.reset,
        vendorCode: 'ECONNRESET',
      ),
    );
  }
}
