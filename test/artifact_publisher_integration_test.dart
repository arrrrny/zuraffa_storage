// Integration test for ArtifactPublisher + MinIOArtifactHook + MinioClient.
//
// This test hits a real MinIO instance — it requires:
//   1. A running MinIO server (e.g. storage.zuzu.dev)
//   2. Environment variables set:
//      - MINIO_ENDPOINT   (e.g. https://storage.zuzu.dev)
//      - MINIO_ACCESS_KEY
//      - MINIO_SECRET_KEY
//      - MINIO_BUCKET     (e.g. test-artifacts)
//
// Run with:
//   dart test test/artifact_publisher_integration_test.dart
//
// Or with env vars inline:
//   MINIO_ENDPOINT=https://storage.zuzu.dev \
//   MINIO_ACCESS_KEY=your-key \
//   MINIO_SECRET_KEY=your-secret \
//   MINIO_BUCKET=test-artifacts \
//   dart test test/artifact_publisher_integration_test.dart

@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

/// Reads required env var or skips the test.
String _env(String name) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) {
    throw StateError(
      'Missing required environment variable: $name\n'
      'Set it before running this test:\n'
      '  $name=value dart test ...',
    );
  }
  return value;
}

/// Checks if required env vars are present.
bool get _hasMinioConfig {
  return Platform.environment.containsKey('MINIO_ENDPOINT') &&
      Platform.environment.containsKey('MINIO_ACCESS_KEY') &&
      Platform.environment.containsKey('MINIO_SECRET_KEY') &&
      Platform.environment.containsKey('MINIO_BUCKET');
}

void main() {
  final ZfaContext kernel = ZfaContext.root();

  // Skip entire suite if env vars not configured
  if (!_hasMinioConfig) {
    setUpAll(() {
      markTestSkipped(
        'MINIO_ENDPOINT, MINIO_ACCESS_KEY, MINIO_SECRET_KEY, or MINIO_BUCKET '
        'not set. To run integration tests:\n\n'
        '  MINIO_ENDPOINT=https://artifacts.zuzu.dev \\\n'
        '  MINIO_ACCESS_KEY=your-key \\\n'
        '  MINIO_SECRET_KEY=your-secret \\\n'
        '  MINIO_BUCKET=test-artifacts \\\n'
        '  dart test test/artifact_publisher_integration_test.dart',
      );
    });
    return;
  }

  late MinioClient client;
  late String bucket;
  late ArtifactPublisher publisher;

  setUpAll(() {
    final endpoint = _env('MINIO_ENDPOINT');
    final accessKey = _env('MINIO_ACCESS_KEY');
    final secretKey = _env('MINIO_SECRET_KEY');
    bucket = _env('MINIO_BUCKET');

    client = MinioClient(
      endpoint: endpoint,
      accessKey: accessKey,
      secretKey: secretKey,
    );

    publisher = ArtifactPublisher();
  });

  tearDownAll(() {
    publisher.clear();
    client.close();
  });

  // ---------------------------------------------------------------------------
  // MinioClient direct tests
  // ---------------------------------------------------------------------------

  group('MinioClient', () {
    test('bucketExists returns false for non-existent bucket', () async {
      final exists = await client.bucketExists(
        'zuraffa-test-nonexistent-${DateTime.now().millisecondsSinceEpoch}',
        context: kernel,
      );
      expect(exists.valueOrNull, isFalse);
    });

    test('ensureBucket creates bucket and bucketExists returns true', () async {
      expect((await client.ensureBucket(bucket, context: kernel)).isOk, isTrue);

      final exists = await client.bucketExists(bucket, context: kernel);
      expect(exists.valueOrNull, isTrue);
    });

    test('putObject + getObject round-trip with HTML content', () async {
      final testKey =
          'test/roundtrip_html_${DateTime.now().millisecondsSinceEpoch}.html';
      final html = '<html><body><h1>Hello MinIO!</h1></body></html>';

      final uploaded = await client.putObject(
        bucket: bucket,
        key: testKey,
        data: html,
        contentType: 'text/html; charset=utf-8',
        metadata: {'test': 'true', 'type': 'integration'},
        context: kernel,
      );
      expect(uploaded.isOk, isTrue);

      final fetched = await client.getObject(bucket, testKey, context: kernel);
      expect(fetched.valueOrNull, isNotNull);
      expect(fetched.valueOrNull, equals(html));
    });

    test('putObject + getObject round-trip with JSON content', () async {
      final testKey =
          'test/roundtrip_json_${DateTime.now().millisecondsSinceEpoch}.json';
      final json = jsonEncode({
        'productId': '12345',
        'name': 'Test Product',
        'price': 29.99,
      });

      final uploaded = await client.putObject(
        bucket: bucket,
        key: testKey,
        data: json,
        contentType: 'application/json; charset=utf-8',
        metadata: {'test': 'true'},
        context: kernel,
      );
      expect(uploaded.isOk, isTrue);

      final fetched = await client.getObject(bucket, testKey, context: kernel);
      expect(fetched.valueOrNull, equals(json));
    });

    test('putObjectBytes + getObject round-trip with binary', () async {
      final testKey =
          'test/roundtrip_bin_${DateTime.now().millisecondsSinceEpoch}.bin';
      final bytes = List<int>.generate(256, (i) => i);
      final data = Uint8List.fromList(bytes);

      final uploaded = await client.putObjectBytes(
        bucket: bucket,
        key: testKey,
        bytes: data,
        contentType: 'application/octet-stream',
        context: kernel,
      );
      expect(uploaded.isOk, isTrue);

      final fetched = await client.getObject(bucket, testKey, context: kernel);
      expect(fetched.valueOrNull, isNotNull);
      // getObject returns String, binary data comes back as string
      expect(fetched.valueOrNull!.length, greaterThan(0));
    });

    test('deleteObject removes the object', () async {
      final testKey =
          'test/to_delete_${DateTime.now().millisecondsSinceEpoch}.txt';
      await client.putObject(
        bucket: bucket,
        key: testKey,
        data: 'delete me',
        contentType: 'text/plain',
        context: kernel,
      );

      final deleted = await client.deleteObject(
        bucket,
        testKey,
        context: kernel,
      );
      expect(deleted.isOk, isTrue);

      final fetched = await client.getObject(bucket, testKey, context: kernel);
      // Assert the contract's Ok(null), not just a null value: an
      // Err(NotFoundFailure) also has a null valueOrNull.
      expect(fetched.isOk, isTrue);
      expect(fetched.valueOrNull, isNull);
    });
  });

  // ---------------------------------------------------------------------------
  // MinIOArtifactHook via ArtifactPublisher
  // ---------------------------------------------------------------------------

  group('MinIOArtifactHook via ArtifactPublisher', () {
    late MinIOArtifactHook hook;

    setUp(() {
      hook = MinIOArtifactHook(
        client: client,
        bucket: bucket,
        pathPrefix: 'test/',
        ensureBucketExists: false, // already created above
        includeReasonInKey: true,
        includeSourceInKey: true,
      );
      publisher.register(hook);
    });

    tearDown(() {
      publisher.clear();
    });

    test('publishes failure artifact (HTML) and can retrieve it', () async {
      final taskId = 'test-${DateTime.now().millisecondsSinceEpoch}';
      final html = '<html><body><h1>Product Not Found</h1></body></html>';

      final result = await publisher.publish(
        ArtifactContext(
          id: taskId,
          data: html,
          contentType: 'text/html; charset=utf-8',
          reason: 'failure',
          source: 'ParsingProvider',
          label: 'ParsingFailed',
          metadata: {
            'url': 'https://example.com/product/123',
            'statusCode': '200',
            'error': 'No matching selectors found',
          },
        ),
        context: kernel,
      );
      expect(result.isOk, isTrue);

      // Key should be: test/failure/parsing_provider/parsing_failed/{taskId}.html
      final key = 'test/failure/parsing_provider/parsing_failed/$taskId.html';
      final fetched = await client.getObject(bucket, key, context: kernel);

      expect(fetched.valueOrNull, equals(html));
    });

    test('publishes artifact with pathSegments in key hierarchy', () async {
      final taskId = 'test-segments-${DateTime.now().millisecondsSinceEpoch}';
      final html = '<html><body>Segmented artifact</body></html>';

      await publisher.publish(
        ArtifactContext(
          id: taskId,
          data: html,
          contentType: 'text/html; charset=utf-8',
          reason: 'failure',
          source: 'ParsingProvider',
          label: 'ParsingFailed',
          pathSegments: ['tr', 'gratis'],
          metadata: {
            'url': 'https://gratis.com.tr/product/123',
            'countryCode': 'tr',
            'channelSlug': 'gratis',
          },
        ),
        context: kernel,
      );

      // Key should include pathSegments between label and id:
      // test/failure/parsing_provider/parsing_failed/tr/gratis/{taskId}.html
      final key =
          'test/failure/parsing_provider/parsing_failed/tr/gratis/$taskId.html';
      final fetched = await client.getObject(bucket, key, context: kernel);

      expect(fetched.valueOrNull, equals(html));
    });

    test(
      'publishes failure artifact (JSON) with correct content type',
      () async {
        final taskId = 'test-json-${DateTime.now().millisecondsSinceEpoch}';
        final json = jsonEncode({
          'products': <Map<String, dynamic>>[],
          'pagination': {'page': 1, 'total': 0},
        });

        await publisher.publish(
          ArtifactContext(
            id: taskId,
            data: json,
            contentType: 'application/json; charset=utf-8',
            reason: 'failure',
            source: 'ParsingProvider',
            label: 'EmptyResults',
            metadata: {'url': 'https://example.com/search?q=xyz'},
          ),
          context: kernel,
        );

        final key = 'test/failure/parsing_provider/empty_results/$taskId.json';
        final fetched = await client.getObject(bucket, key, context: kernel);

        expect(fetched.valueOrNull, equals(json));
      },
    );

    test('publishes scan artifact (image)', () async {
      // Simulate a 1x1 red PNG pixel
      final pngBytes = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
        0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
        0x54, 0x08, 0xD7, 0x63, 0xD8, 0xCD, 0xC0, 0x00,
        0x00, 0x00, 0x14, 0x00, 0x01, 0x9E, 0x26, 0x50,
        0xA0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
        0x44, 0xAE, 0x42, 0x60, 0x82,
      ]);
      final barcode = '1234567890123';

      await publisher.publish(
        ArtifactContext(
          id: barcode,
          data: pngBytes,
          contentType: 'image/png',
          reason: 'scan',
          source: 'BarcodeScanner',
          label: 'product_photo',
          metadata: {'format': 'EAN-13', 'product': 'Test Product'},
        ),
        context: kernel,
      );

      final key = 'test/scan/barcode_scanner/product_photo/$barcode.png';
      final fetched = await client.getObject(bucket, key, context: kernel);

      expect(fetched.valueOrNull, isNotNull);
      expect(fetched.valueOrNull!.length, greaterThan(0));
    });

    test('fire-and-forget does not block', () async {
      final sw = Stopwatch()..start();
      final taskId = 'test-ff-${DateTime.now().millisecondsSinceEpoch}';

      final future = publisher.publishFireAndForget(
        ArtifactContext(
          id: taskId,
          data: 'fire and forget content',
          contentType: 'text/plain; charset=utf-8',
          reason: 'custom',
          source: 'SpeedTest',
          label: 'async_test',
        ),
        context: kernel,
      );

      sw.stop();

      // Fire-and-forget should return in under 100ms
      // (it just schedules the work, doesn't wait for upload)
      expect(sw.elapsedMilliseconds, lessThan(100));
      await future;

      final key = 'test/custom/speed_test/async_test/$taskId.txt';
      final fetched = await client.getObject(bucket, key, context: kernel);

      expect(fetched.valueOrNull, equals('fire and forget content'));
    });

    test('overwrites when publishing same id + label (idempotent)', () async {
      final taskId = 'test-idempotent-${DateTime.now().millisecondsSinceEpoch}';

      // First publish
      await publisher.publish(
        ArtifactContext(
          id: taskId,
          data: 'version 1',
          contentType: 'text/plain; charset=utf-8',
          reason: 'failure',
          source: 'ParsingProvider',
          label: 'ParsingFailed',
        ),
        context: kernel,
      );

      // Second publish with same id + label → overwrites
      await publisher.publish(
        ArtifactContext(
          id: taskId,
          data: 'version 2 — updated',
          contentType: 'text/plain; charset=utf-8',
          reason: 'failure',
          source: 'ParsingProvider',
          label: 'ParsingFailed',
        ),
        context: kernel,
      );

      final key = 'test/failure/parsing_provider/parsing_failed/$taskId.txt';
      final fetched = await client.getObject(bucket, key, context: kernel);

      expect(fetched.valueOrNull, equals('version 2 — updated'));
    });
  });
}
