// Unit tests for MinIOArtifactHook: key building, extension mapping, S3
// metadata sanitization and the upload paths. No MinIO server is needed.

import 'dart:async';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

/// A fake [MinioClient] that captures every upload instead of connecting.
class _CapturingClient extends MinioClient {
  _CapturingClient()
    : super(
        endpoint: 'https://artifacts.zuzu.dev',
        accessKey: 'test-access-key',
        secretKey: 'test-secret-key',
      );

  int ensureCalls = 0;
  AppFailure? ensureFailure;
  int puts = 0;
  String? bucket;
  String? key;
  String? contentType;
  String? data;
  Uint8List? bytes;
  Map<String, String>? metadata;
  AppFailure? uploadFailure;

  @override
  Future<Result<void, AppFailure>> ensureBucket(
    String bucket, {
    required ZfaContext context,
  }) async {
    ensureCalls++;
    final failure = ensureFailure;
    if (failure != null) return Result<void, AppFailure>.err(failure);
    return const Ok<void, AppFailure>(null);
  }

  @override
  Future<Result<void, AppFailure>> putObject({
    required String bucket,
    required String key,
    required String data,
    String contentType = 'application/octet-stream',
    Map<String, String>? metadata,
    required ZfaContext context,
  }) async {
    puts++;
    this.bucket = bucket;
    this.key = key;
    this.contentType = contentType;
    this.data = data;
    this.metadata = metadata;
    final failure = uploadFailure;
    if (failure != null) return Result<void, AppFailure>.err(failure);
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
    puts++;
    this.bucket = bucket;
    this.key = key;
    this.contentType = contentType;
    this.bytes = bytes;
    this.metadata = metadata;
    final failure = uploadFailure;
    if (failure != null) return Result<void, AppFailure>.err(failure);
    return const Ok<void, AppFailure>(null);
  }
}

ArtifactContext artifact({
  String id = 'a1',
  Object data = 'hello',
  String contentType = 'text/plain',
  String reason = 'failure',
  String? source,
  String? label,
  Map<String, Object?> metadata = const {},
  List<String> pathSegments = const [],
  String? traceId,
  String? spanId,
}) => ArtifactContext(
  id: id,
  data: data,
  contentType: contentType,
  reason: reason,
  source: source,
  label: label,
  metadata: metadata,
  pathSegments: pathSegments,
  traceId: traceId,
  spanId: spanId,
);

void main() {
  final kernel = ZfaContext.root();
  late _CapturingClient client;

  setUp(() => client = _CapturingClient());

  Future<_CapturingClient> publish(
    MinIOArtifactHook hook,
    ArtifactContext value,
  ) async {
    final result = await hook.onPublish(value, context: kernel);
    expect(result.isOk, isTrue, reason: 'upload should succeed');
    return client;
  }

  group('object key', () {
    test('is reason-first: reason/source/label/id', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(
        hook,
        artifact(
          id: 'abc',
          reason: 'failure',
          source: 'NetworkClient',
          label: 'RequestFailed',
          contentType: 'text/html',
        ),
      );
      expect(client.key, 'failure/network_client/request_failed/abc.html');
    });

    test('defaults the label to artifact', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact(id: 'x'));
      expect(client.key, 'failure/artifact/x.txt');
    });

    test('adds a trailing slash to a path prefix without one', () async {
      final hook = MinIOArtifactHook(
        client: client,
        bucket: 'b',
        pathPrefix: 'prod',
      );
      await publish(hook, artifact(id: 'x'));
      expect(client.key, 'prod/failure/artifact/x.txt');
    });

    test('does not double a path prefix slash', () async {
      final hook = MinIOArtifactHook(
        client: client,
        bucket: 'b',
        pathPrefix: 'prod/',
      );
      await publish(hook, artifact(id: 'x'));
      expect(client.key, 'prod/failure/artifact/x.txt');
    });

    test('omits the reason segment when asked', () async {
      final hook = MinIOArtifactHook(
        client: client,
        bucket: 'b',
        includeReasonInKey: false,
      );
      await publish(hook, artifact(id: 'x', source: 'S', label: 'L'));
      expect(client.key, 's/l/x.txt');
    });

    test('omits the source segment when asked', () async {
      final hook = MinIOArtifactHook(
        client: client,
        bucket: 'b',
        includeSourceInKey: false,
      );
      await publish(hook, artifact(id: 'x', source: 'S', label: 'L'));
      expect(client.key, 'failure/l/x.txt');
    });

    test('omits the source segment when the source is absent', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact(id: 'x', label: 'L'));
      expect(client.key, 'failure/l/x.txt');
    });

    test('lowercases and appends path segments, skipping empty ones', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(
        hook,
        artifact(id: 'x', pathSegments: ['TR', '', 'Gratis']),
      );
      expect(client.key, 'failure/artifact/tr/gratis/x.txt');
    });
  });

  group('content-type extension', () {
    Future<String?> keyFor(
      String contentType, {
      Map<String, String> overrides = const {},
    }) async {
      final hook = MinIOArtifactHook(
        client: client,
        bucket: 'b',
        extensionOverrides: overrides,
      );
      await publish(hook, artifact(id: 'x', contentType: contentType));
      return client.key;
    }

    test('maps every built-in default', () async {
      const expected = {
        'text/html': 'x.html',
        'application/json': 'x.json',
        'text/plain': 'x.txt',
        'text/xml': 'x.xml',
        'application/xml': 'x.xml',
        'image/jpeg': 'x.jpg',
        'image/png': 'x.png',
        'image/gif': 'x.gif',
        'image/webp': 'x.webp',
        'image/svg+xml': 'x.svg',
        'application/pdf': 'x.pdf',
        'application/octet-stream': 'x.bin',
      };
      for (final entry in expected.entries) {
        final key = await keyFor(entry.key);
        expect(key, endsWith(entry.value), reason: entry.key);
      }
    });

    test('normalizes case, parameters and whitespace', () async {
      expect(await keyFor('TEXT/HTML; charset=utf-8'), endsWith('x.html'));
      expect(await keyFor('  image/png  '), endsWith('x.png'));
    });

    group('fallbacks', () {
      Future<String?> fallbackKey(String contentType) async {
        final hook = MinIOArtifactHook(client: client, bucket: 'b');
        await publish(hook, artifact(id: 'x', contentType: contentType));
        return client.key;
      }

      test('unknown image subtypes map to img', () async {
        expect(await fallbackKey('image/avif'), endsWith('x.img'));
      });

      test('unknown text subtypes map to txt', () async {
        expect(await fallbackKey('text/csv'), endsWith('x.txt'));
      });

      test('anything else maps to bin', () async {
        expect(await fallbackKey('application/wasm'), endsWith('x.bin'));
      });
    });

    test('an exact override wins over a prefix override', () async {
      final key = await keyFor(
        'image/png',
        overrides: {'image/': 'pic', 'image/png': 'pngx'},
      );
      expect(key, endsWith('x.pngx'));
    });

    test('a prefix override applies to its family', () async {
      final key = await keyFor('image/webp', overrides: {'image/': 'pic'});
      expect(key, endsWith('x.pic'));
    });
  });

  group('S3 metadata', () {
    test('carries the classification fields', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(
        hook,
        artifact(
          reason: 'success',
          source: 'ScrapeProvider',
          label: 'ScrapeSuccess',
          traceId: 'trace-1',
          spanId: 'span-1',
        ),
      );
      expect(client.metadata, {
        'artifact-reason': 'success',
        'artifact-source': 'ScrapeProvider',
        'artifact-label': 'ScrapeSuccess',
        'trace-id': 'trace-1',
        'span-id': 'span-1',
      });
    });

    test('omits absent optional fields', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact());
      expect(client.metadata, {'artifact-reason': 'failure'});
    });

    test('prefixes and sanitizes metadata keys', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(
        hook,
        artifact(
          metadata: {
            'URL Value': 'plain',
            'Mixed__Case': 'plain',
            'a   b': 'plain',
            '--x--': 'plain',
          },
        ),
      );
      expect(
        client.metadata!.keys,
        containsAll(['ctx-url-value', 'ctx-mixed-case', 'ctx-a-b', 'ctx---x']),
      );
    });

    test('keeps lowercase letters and digits at their boundaries', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact(metadata: {'09z': 'v'}));
      expect(client.metadata!.keys, contains('ctx-09z'));
    });

    test('strips leading and trailing dashes from a metadata key', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact(metadata: {'---': 'v', 'ok': 'v'}));
      expect(client.metadata!.keys, ['artifact-reason', 'ctx', 'ctx-ok']);
    });

    test('normalizes whitespace in a metadata value', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact(metadata: {'k': '  a\r\n\tb  '}));
      expect(client.metadata!['ctx-k'], 'a b');
    });

    test('keeps a short ASCII-safe value verbatim', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact(metadata: {'k': 'a-b_C 1'}));
      expect(client.metadata!['ctx-k'], 'a-b_C 1');
    });

    test('replaces non-ASCII with a sanitized preview', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact(metadata: {'k': 'finish 😅 kapsül'}));
      final value = client.metadata!['ctx-k']!;
      expect(
        value,
        startsWith('[sanitized len=${'finish 😅 kapsül'.length}] '),
      );
      expect(value.codeUnits.every((c) => c >= 32 && c <= 126), isTrue);
    });

    test('accepts exactly the 512-character limit verbatim', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      final value = 'a' * 512;
      await publish(hook, artifact(metadata: {'k': value}));
      expect(client.metadata!['ctx-k'], value);
    });

    test('compacts a value over the 512-character limit', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      final value = 'a' * 513;
      await publish(hook, artifact(metadata: {'k': value}));
      expect(client.metadata!['ctx-k'], startsWith('[sanitized len=513] '));
    });

    test(
      'truncates the preview past 160 characters with an ellipsis',
      () async {
        final hook = MinIOArtifactHook(client: client, bucket: 'b');
        final value = 'é' * 200;
        await publish(hook, artifact(metadata: {'k': value}));
        final preview = client.metadata!['ctx-k']!;
        expect(preview, '[sanitized len=200] ${'?' * 160}...');
      },
    );

    test('does not add an ellipsis to a short preview', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact(metadata: {'k': 'é'}));
      expect(client.metadata!['ctx-k'], '[sanitized len=1] ?');
    });

    test('keeps a tilde inside the preview', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact(metadata: {'k': 'a~é'}));
      expect(client.metadata!['ctx-k'], '[sanitized len=3] a~?');
    });

    test(
      'collapses repeated spaces and maps control codes in the preview',
      () async {
        final hook = MinIOArtifactHook(client: client, bucket: 'b');
        await publish(
          hook,
          artifact(metadata: {'k': 'a  b${String.fromCharCode(1)}c'}),
        );
        expect(client.metadata!['ctx-k'], '[sanitized len=6] a b?c');
      },
    );

    test('treats code 31 as unsafe and 32 as safe', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(
        hook,
        artifact(
          metadata: {'low': 'a${String.fromCharCode(31)}b', 'ok': 'a b'},
        ),
      );
      expect(client.metadata!['ctx-low'], startsWith('[sanitized'));
      expect(client.metadata!['ctx-ok'], 'a b');
    });

    test('treats code 126 as safe and 127 as unsafe', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(
        hook,
        artifact(
          metadata: {'high': 'a${String.fromCharCode(127)}b', 'ok': 'a~b'},
        ),
      );
      expect(client.metadata!['ctx-high'], startsWith('[sanitized'));
      expect(client.metadata!['ctx-ok'], 'a~b');
    });
  });

  group('upload', () {
    test('uploads text through putObject', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'artifacts');
      await publish(hook, artifact(data: 'body', contentType: 'text/html'));
      expect(client.puts, 1);
      expect(client.bucket, 'artifacts');
      expect(client.data, 'body');
      expect(client.bytes, isNull);
      expect(client.contentType, 'text/html');
    });

    test('uploads binary through putObjectBytes', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'artifacts');
      final payload = Uint8List.fromList([1, 2, 3]);
      await publish(hook, artifact(data: payload, contentType: 'image/png'));
      expect(client.puts, 1);
      expect(client.bytes, payload);
      expect(client.data, isNull);
    });

    test('answers the typed failure when the upload fails', () async {
      final failure = AppFailure.network(
        message: 'connection reset',
        reason: NetworkFailureReason.reset,
      );
      client.uploadFailure = failure;
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      final result = await hook.onPublish(artifact(), context: kernel);
      expect(result.isErr, isTrue);
      expect(result.errorOrNull, same(failure));
    });

    test('never ensures the bucket by default', () async {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      await publish(hook, artifact());
      expect(client.ensureCalls, 0);
    });

    test('ensures the bucket once when asked', () async {
      final hook = MinIOArtifactHook(
        client: client,
        bucket: 'b',
        ensureBucketExists: true,
      );
      await publish(hook, artifact());
      await publish(hook, artifact());
      expect(client.ensureCalls, 1);
      expect(client.puts, 2);
    });

    test('a failed bucket ensure skips the upload', () async {
      client.ensureFailure = AppFailure.network(message: 'no bucket');
      final hook = MinIOArtifactHook(
        client: client,
        bucket: 'b',
        ensureBucketExists: true,
      );
      final result = await hook.onPublish(artifact(), context: kernel);
      expect(result.isErr, isTrue);
      expect(result.errorOrNull, same(client.ensureFailure));
      expect(client.puts, 0);
    });

    test('a failed ensure is retried on the next publish', () async {
      client.ensureFailure = AppFailure.network(message: 'no bucket');
      final hook = MinIOArtifactHook(
        client: client,
        bucket: 'b',
        ensureBucketExists: true,
      );
      await hook.onPublish(artifact(), context: kernel);
      client.ensureFailure = null;
      await publish(hook, artifact());
      expect(client.ensureCalls, 2);
    });

    test('the default priority is 100 and the id is minio-artifact', () {
      final hook = MinIOArtifactHook(client: client, bucket: 'b');
      expect(hook.priority, 100);
      expect(hook.id, 'minio-artifact');
    });

    test('fromParams defaults the client region to us-east-1', () {
      final hook = MinIOArtifactHook.fromParams(
        endpoint: 'https://artifacts.zuzu.dev',
        accessKey: 'test-access-key',
        secretKey: 'test-secret-key',
        bucket: 'artifacts',
      );
      expect(hook.client.region, 'us-east-1');
    });

    group('logging', () {
      late List<LogRecord> records;
      late StreamSubscription<LogRecord> subscription;

      setUp(() {
        records = <LogRecord>[];
        subscription = Logger.root.onRecord.listen(records.add);
      });

      tearDown(() => subscription.cancel());

      Future<void> settle() => Future<void>.delayed(Duration.zero);

      test('a successful upload logs the target and the success', () async {
        final hook = MinIOArtifactHook(client: client, bucket: 'b');
        await publish(hook, artifact(id: 'x'));
        await settle();
        final messages = records.map((record) => record.message).toList();
        expect(
          messages.any(
            (message) => message.contains(
              'Uploading artifact to MinIO: bucket=b, '
              'key=failure/artifact/x.txt',
            ),
          ),
          isTrue,
        );
        expect(
          messages.any(
            (message) =>
                message.contains('Upload succeeded: b/failure/artifact/x.txt'),
          ),
          isTrue,
        );
      });

      test('a failed bucket ensure logs a severe skip', () async {
        client.ensureFailure = AppFailure.network(message: 'no bucket');
        final hook = MinIOArtifactHook(
          client: client,
          bucket: 'b',
          ensureBucketExists: true,
        );
        await hook.onPublish(artifact(), context: kernel);
        await settle();
        final severe = records.where((r) => r.level == Level.SEVERE).toList();
        expect(severe, hasLength(1));
        expect(
          severe.single.message,
          contains('Could not create/access bucket "b"'),
        );
        expect(severe.single.message, contains('skipping upload: no bucket'));
      });

      test('a failed upload logs a warning', () async {
        client.uploadFailure = AppFailure.network(message: 'reset');
        final hook = MinIOArtifactHook(client: client, bucket: 'b');
        await hook.onPublish(artifact(id: 'x'), context: kernel);
        await settle();
        final warning = records.where((r) => r.level == Level.WARNING).toList();
        expect(warning, hasLength(1));
        expect(
          warning.single.message,
          contains('Upload failed: b/failure/artifact/x.txt: reset'),
        );
      });
    });
  });
}
