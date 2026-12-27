import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

Future<void> main() async {
  final rootDir = Directory.systemTemp.createTempSync(
    'zuraffa_storage_example_',
  );
  try {
    await _runReq01();
    await _runReq02();
    await _runReq03(rootDir);
    await _runReq04(rootDir);
    _runReq05();
    await _runReq06(rootDir);
    await _runReq07(rootDir);
    stdout.writeln('ALL CHECKS PASSED');
  } finally {
    if (rootDir.existsSync()) {
      rootDir.deleteSync(recursive: true);
    }
  }
}

void _check(bool condition, String message) {
  if (!condition) {
    throw StateError('Assertion failed: $message');
  }
}

void _checkEq(Object? actual, Object? expected, String message) {
  if (actual != expected) {
    throw StateError(
      'Assertion failed: $message (expected: $expected, actual: $actual)',
    );
  }
}

void _checkBytesEq(List<int> actual, List<int> expected, String message) {
  if (actual.length != expected.length) {
    throw StateError(
      'Assertion failed: $message (length ${actual.length} != ${expected.length})',
    );
  }
  for (var i = 0; i < actual.length; i++) {
    if (actual[i] != expected[i]) {
      throw StateError(
        'Assertion failed: $message (byte mismatch at index $i: ${actual[i]} != ${expected[i]})',
      );
    }
  }
}

void _pass(String id, String title) {
  stdout.writeln('[PASS] $id: $title');
}

// ---------------------------------------------------------------------------
// REQ-01: StorageModule & classifyStorageFailure
// ---------------------------------------------------------------------------

Future<void> _runReq01() async {
  final ctx = ZfaContext.root();
  final store = InMemoryArtifactStore();
  final publisher = ArtifactPublisher();
  final docAdapter = DurableDocumentAdapter<Listing>(
    descriptor: Listing.descriptor,
    backend: InMemoryZfaPersistenceAdapter(),
  );

  final module = StorageModule(
    artifactStore: store,
    artifactPublisher: publisher,
    storeAdapters: [docAdapter],
    dependencies: const {'core'},
  );

  _checkEq(module.id, 'zuraffa_storage', 'StorageModule.id');
  _check(identical(module.artifactStore, store), 'artifactStore getter');
  _check(
    identical(module.artifactPublisher, publisher),
    'artifactPublisher getter',
  );
  _checkEq(module.dependsOn.contains('core'), true, 'dependsOn set');
  _checkEq(module.storeAdapters.length, 1, 'storeAdapters length');

  final registry = ZfaTypeRegistry();
  module.registerDescriptors(registry);
  final builder = ZfaBootstrapBuilder();
  module.configure(builder);
  _checkEq(builder.storeAdapters.length, 1, 'configured store adapter count');

  final started = await module.start(ctx);
  _check(started.isOk, 'StorageModule.start returns Ok');
  _check(module.isStarted, 'isStarted true after start');

  final restarted = await module.start(ctx);
  _check(restarted.isOk, 'StorageModule.start idempotent while started');

  await module.stop();
  _check(!module.isStarted, 'isStarted false after stop');
  await module.stop(); // idempotent

  final afterStop = await module.start(ctx);
  _check(afterStop.isErr, 'StorageModule.start after stop returns Err');
  _checkEq(
    afterStop.errorOrNull?.code,
    'storage.module_stopped',
    'start-after-stop error code',
  );

  // classifyStorageFailure checks.
  final existing = AppFailure.storage(message: 'already typed', code: 'x');
  _check(
    identical(classifyStorageFailure(existing, null), existing),
    'AppFailure passes through unchanged',
  );
  _check(
    classifyStorageFailure(TimeoutException('slow'), null) is TimeoutFailure,
    'TimeoutException maps to TimeoutFailure',
  );
  final fsFailure = classifyStorageFailure(
    const FileSystemException('disk full'),
    null,
  );
  _check(
    fsFailure is StorageFailure && fsFailure.code == 'storage.filesystem',
    'FileSystemException maps to StorageFailure(storage.filesystem)',
  );
  final socketFailure = classifyStorageFailure(
    const SocketException('refused'),
    null,
  );
  _check(
    socketFailure is NetworkFailure &&
        socketFailure.reason == NetworkFailureReason.connect &&
        socketFailure.vendorCode == 'socket',
    'SocketException maps to NetworkFailure(connect)',
  );
  final httpFailure = classifyStorageFailure(
    const HttpException('bad gateway'),
    null,
  );
  _check(
    httpFailure is NetworkFailure &&
        httpFailure.reason == NetworkFailureReason.protocol &&
        httpFailure.vendorCode == 'http',
    'HttpException maps to NetworkFailure(protocol)',
  );
  // Battle-test probe: unknown Object returns null cleanly without throwing.
  _checkEq(
    classifyStorageFailure(StateError('unknown'), null),
    null,
    'unknown error returns null for kernel fallback',
  );

  _pass('REQ-01', 'StorageModule lifecycle & failure classification');
}

// ---------------------------------------------------------------------------
// REQ-02: MinioClient, ObjectStoragePort & Upload Hooks (loopback S3 server)
// ---------------------------------------------------------------------------

final class _StoredS3Object {
  _StoredS3Object({
    required this.bytes,
    required this.contentType,
    required this.metadata,
    required this.etag,
    required this.lastModified,
  });

  final Uint8List bytes;
  final String contentType;
  final Map<String, String> metadata;
  final String etag;
  final DateTime lastModified;
}

final class _LoopbackS3Server {
  late HttpServer _server;
  final Map<String, Map<String, _StoredS3Object>> _buckets =
      <String, Map<String, _StoredS3Object>>{};
  int? forcedStatus;
  String forcedCode = 'InternalError';
  int _etagCounter = 0;

  String get endpoint => 'http://127.0.0.1:${_server.port}';
  int get port => _server.port;
  Map<String, Map<String, _StoredS3Object>> get buckets => _buckets;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final chunks = <int>[];
    await for (final chunk in req) {
      chunks.addAll(chunk);
    }
    final body = Uint8List.fromList(chunks);
    final res = req.response;

    if (forcedStatus != null) {
      final status = forcedStatus!;
      res.statusCode = status;
      if (req.method != 'HEAD') {
        res.headers.contentType = ContentType('application', 'xml');
        res.write(
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<Error><Code>$forcedCode</Code><Message>forced $status</Message>'
          '<Resource>${req.uri.path}</Resource></Error>',
        );
      }
      await res.close();
      return;
    }

    final segments = req.uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) {
      res.statusCode = 200;
      await res.close();
      return;
    }

    final bucket = segments.first;
    final key = segments.length > 1 ? segments.sublist(1).join('/') : null;

    if (key == null) {
      // Bucket-level operations.
      switch (req.method) {
        case 'HEAD':
          res.statusCode = _buckets.containsKey(bucket) ? 200 : 404;
          await res.close();
          return;
        case 'PUT':
          _buckets.putIfAbsent(bucket, () => <String, _StoredS3Object>{});
          res.statusCode = 200;
          await res.close();
          return;
        case 'DELETE':
          _buckets.remove(bucket);
          res.statusCode = 204;
          await res.close();
          return;
        case 'GET':
          final store = _buckets[bucket];
          if (store == null) {
            res.statusCode = 404;
            res.write(
              '<?xml version="1.0" encoding="UTF-8"?>'
              '<Error><Code>NoSuchBucket</Code><Message>no bucket</Message></Error>',
            );
            await res.close();
            return;
          }
          final prefix = req.uri.queryParameters['prefix'] ?? '';
          final matching =
              store.entries.where((e) => e.key.startsWith(prefix)).toList()
                ..sort((a, b) => a.key.compareTo(b.key));
          final xml = StringBuffer()
            ..write('<?xml version="1.0" encoding="UTF-8"?>')
            ..write('<ListBucketResult>')
            ..write('<Name>$bucket</Name>')
            ..write('<Prefix>$prefix</Prefix>')
            ..write('<KeyCount>${matching.length}</KeyCount>')
            ..write('<IsTruncated>false</IsTruncated>');
          for (final entry in matching) {
            final obj = entry.value;
            xml
              ..write('<Contents>')
              ..write('<Key>${_escapeXml(entry.key)}</Key>')
              ..write('<Size>${obj.bytes.length}</Size>')
              ..write('<ETag>"${obj.etag}"</ETag>')
              ..write(
                '<LastModified>${obj.lastModified.toUtc().toIso8601String()}</LastModified>',
              )
              ..write('</Contents>');
          }
          xml.write('</ListBucketResult>');
          res.statusCode = 200;
          res.headers.contentType = ContentType('application', 'xml');
          res.write(xml.toString());
          await res.close();
          return;
      }
    } else {
      // Object-level operations.
      final store = _buckets.putIfAbsent(
        bucket,
        () => <String, _StoredS3Object>{},
      );
      switch (req.method) {
        case 'PUT':
          final metadata = <String, String>{};
          req.headers.forEach((name, values) {
            final lower = name.toLowerCase();
            if (lower.startsWith('x-amz-meta-')) {
              metadata[lower.substring('x-amz-meta-'.length)] = values.join(
                ',',
              );
            }
          });
          final etag = 'etag-${++_etagCounter}';
          final contentType =
              req.headers.value('content-type') ?? 'application/octet-stream';
          store[key] = _StoredS3Object(
            bytes: body,
            contentType: contentType,
            metadata: metadata,
            etag: etag,
            lastModified: DateTime.utc(2026, 12, 27, 12, 0, 0),
          );
          res.statusCode = 200;
          res.headers.set('ETag', '"$etag"');
          await res.close();
          return;
        case 'HEAD':
          final obj = store[key];
          if (obj == null) {
            res.statusCode = 404;
            await res.close();
            return;
          }
          res.statusCode = 200;
          res.headers.set('Content-Length', '${obj.bytes.length}');
          res.headers.set('ETag', '"${obj.etag}"');
          res.headers.set('Content-Type', obj.contentType);
          res.headers.set(
            'Last-Modified',
            HttpDate.format(obj.lastModified.toUtc()),
          );
          obj.metadata.forEach((k, v) {
            res.headers.set('x-amz-meta-$k', v);
          });
          await res.close();
          return;
        case 'GET':
          final obj = store[key];
          if (obj == null) {
            res.statusCode = 404;
            res.headers.contentType = ContentType('application', 'xml');
            res.write(
              '<?xml version="1.0" encoding="UTF-8"?>'
              '<Error><Code>NoSuchKey</Code><Message>not found</Message></Error>',
            );
            await res.close();
            return;
          }
          if (req.uri.queryParameters.containsKey('acl')) {
            res.statusCode = 200;
            res.headers.contentType = ContentType('application', 'xml');
            res.write(
              '<?xml version="1.0" encoding="UTF-8"?>'
              '<AccessControlPolicy>'
              '<Owner><ID>owner-1</ID><DisplayName>owner</DisplayName></Owner>'
              '<AccessControlList/>'
              '</AccessControlPolicy>',
            );
            await res.close();
            return;
          }
          res.statusCode = 200;
          res.headers.set('Content-Length', '${obj.bytes.length}');
          res.headers.set('ETag', '"${obj.etag}"');
          res.headers.set('Content-Type', obj.contentType);
          res.add(obj.bytes);
          await res.close();
          return;
        case 'DELETE':
          store.remove(key);
          res.statusCode = 204;
          await res.close();
          return;
      }
    }

    res.statusCode = 405;
    await res.close();
  }

  static String _escapeXml(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}

final class _RedirectingOverrides extends HttpOverrides {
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

Future<void> _runReq02() async {
  final ctx = ZfaContext.root();
  final server = _LoopbackS3Server();
  await server.start();
  // WORKAROUND(minio-client-endpoint-port): https://github.com/arrrrny/zuraffa_storage/issues/56 — .workarounds/minio-client-endpoint-port/workaround.md
  // MinioClient rejects endpoints containing a port (`http://127.0.0.1:<port>`).
  // Omit the port in `endpoint` and redirect sockets to `server.port`.
  final client = MinioClient(
    endpoint: 'http://127.0.0.1',
    accessKey: 'minioadmin',
    secretKey: 'minioadmin',
  );
  final ObjectStoragePort port = client;
  try {
    await HttpOverrides.runZoned(
      () => _exerciseReq02(server, client, port, ctx),
      createHttpClient: (_) =>
          _RedirectingOverrides(server.port).createHttpClient(null),
    );
  } finally {
    client.close();
    await server.stop();
  }

  stdout.writeln(
    '[WORKAROUND arrrrny/zuraffa_storage#56] REQ-02: '
    'MinioClient, ObjectStoragePort & MinIO upload hooks '
    '(used HttpOverrides socket redirect because endpoint port is rejected)',
  );
}

Future<void> _exerciseReq02(
  _LoopbackS3Server server,
  MinioClient client,
  ObjectStoragePort port,
  ZfaContext ctx,
) async {
  const bucket = 'artifacts';
  final existsBefore = await port.bucketExists(bucket, context: ctx);
  _check(
    existsBefore.isOk,
    'bucketExists before create succeeded (error: ${existsBefore.errorOrNull})',
  );
  _checkEq(existsBefore.valueOrNull, false, 'bucket absent initially');

  final ensured = await port.ensureBucket(bucket, context: ctx);
  _check(ensured.isOk, 'ensureBucket succeeded');

  final existsAfter = await port.bucketExists(bucket, context: ctx);
  _checkEq(existsAfter.valueOrNull, true, 'bucket exists after ensureBucket');

  // Text put + get.
  final putText = await port.putObject(
    bucket: bucket,
    key: 'docs/hello.txt',
    data: 'hello-s3',
    contentType: 'text/plain',
    metadata: const {'origin': 'example'},
    context: ctx,
  );
  _check(putText.isOk, 'putObject succeeded');

  final gotText = await port.getObject(bucket, 'docs/hello.txt', context: ctx);
  _checkEq(gotText.valueOrNull, 'hello-s3', 'getObject text parity');

  // Binary put + stat.
  final payloadBytes = Uint8List.fromList([0, 1, 2, 3, 254, 255]);
  final putBytes = await port.putObjectBytes(
    bucket: bucket,
    key: 'bin/data.bin',
    bytes: payloadBytes,
    contentType: 'application/octet-stream',
    metadata: const {'kind': 'binary'},
    context: ctx,
  );
  _check(putBytes.isOk, 'putObjectBytes succeeded');

  final statResult = await client.statObject(
    bucket,
    'bin/data.bin',
    context: ctx,
  );
  _check(statResult.isOk, 'statObject ok (error: ${statResult.errorOrNull})');
  final ObjectStat? stat = statResult.valueOrNull;
  _check(stat != null, 'statObject non-null');
  _checkEq(stat!.size, payloadBytes.length, 'ObjectStat.size');
  _check(stat.etag.isNotEmpty, 'ObjectStat.etag non-empty');

  // Wait: also check Content-Type / ETag / request logging if any error.
  final listed = await port.listObjects(
    bucket,
    prefix: 'bin/',
    recursive: true,
    context: ctx,
  );
  _check(listed.isOk, 'listObjects ok (error: ${listed.errorOrNull})');
  final List<ObjectInfo> infos = listed.valueOrNull ?? const <ObjectInfo>[];
  _checkEq(infos.length, 1, 'listObjects prefix match count');
  _checkEq(infos.first.key, 'bin/data.bin', 'ObjectInfo.key');
  _checkEq(infos.first.size, payloadBytes.length, 'ObjectInfo.size');
  _check(infos.first.etag.isNotEmpty, 'ObjectInfo.etag non-empty');

  // Presigned URLs.
  final getUrl = await port.presignedGetObject(
    bucket,
    'docs/hello.txt',
    expires: 300,
    context: ctx,
  );
  _check(
    (getUrl.valueOrNull ?? '').contains('X-Amz-Expires=300'),
    'presignedGetObject contains expiry',
  );
  final putUrl = await port.presignedPutObject(
    bucket,
    'docs/upload.txt',
    expires: 600,
    context: ctx,
  );
  _check(
    (putUrl.valueOrNull ?? '').contains('X-Amz-Expires=600'),
    'presignedPutObject contains expiry',
  );

  // Delete + missing object contract (Ok(null)).
  final deleted = await port.deleteObject(
    bucket,
    'docs/hello.txt',
    context: ctx,
  );
  _check(deleted.isOk, 'deleteObject succeeded');
  final missingGet = await port.getObject(
    bucket,
    'docs/hello.txt',
    context: ctx,
  );
  _check(
    missingGet.isOk && missingGet.valueOrNull == null,
    'missing getObject answers Ok(null)',
  );
  final missingStat = await client.statObject(
    bucket,
    'docs/hello.txt',
    context: ctx,
  );
  _check(
    missingStat.isOk && missingStat.valueOrNull == null,
    'missing statObject answers Ok(null)',
  );

  // MinIOArtifactHook publishing text + binary artifacts.
  final artifactHook = MinIOArtifactHook(
    client: client,
    bucket: bucket,
    ensureBucketExists: true,
    pathPrefix: 'ci/',
  );
  final failureHtml = ArtifactContext(
    id: 'run-1',
    data: '<html>boom</html>',
    contentType: 'text/html; charset=utf-8',
    reason: 'failure',
    source: 'HttpClient',
    label: 'BadResponse',
  );
  final hookResult = await artifactHook.onPublish(failureHtml, context: ctx);
  _check(
    hookResult.isOk,
    'MinIOArtifactHook.onPublish succeeded (error: ${hookResult.errorOrNull})',
  );
  const expectedKey = 'ci/failure/http_client/bad_response/run-1.html';
  _check(
    server.buckets[bucket]?.containsKey(expectedKey) ?? false,
    'MinIOArtifactHook uploaded expected reason-first key',
  );

  // MinIOUploadHook (capital IO — verifies exported symbol vs stale README).
  final uploadHook = MinIOUploadHook(
    client: client,
    bucket: bucket,
    pathPrefix: 'legacy/',
  );
  final binaryCtx = ArtifactContext(
    id: 'shot-1',
    data: Uint8List.fromList([9, 8, 7, 6]),
    contentType: 'image/png',
    reason: 'debug',
    source: 'ScreenGrab',
    label: 'Step',
  );
  final uploadResult = await uploadHook.onPublish(binaryCtx, context: ctx);
  _check(
    uploadResult.isOk,
    'MinIOUploadHook.onPublish succeeded (error: ${uploadResult.errorOrNull})',
  );
  const expectedLegacyKey = 'legacy/debug/screen_grab/step/shot-1.png';
  _checkBytesEq(
    server.buckets[bucket]?[expectedLegacyKey]?.bytes ?? const <int>[],
    const <int>[9, 8, 7, 6],
    'MinIOUploadHook uploaded exact binary payload',
  );

  // Battle-test probe: 500 server error maps to typed StorageFailure.
  server.forcedStatus = 500;
  final errResult = await port.putObject(
    bucket: bucket,
    key: 'docs/fail.txt',
    data: 'nope',
    context: ctx,
  );
  _check(
    errResult.isErr && errResult.errorOrNull is StorageFailure,
    '500 server error yields StorageFailure',
  );
  final getErr = await port.getObject(bucket, 'docs/fail.txt', context: ctx);
  _check(
    getErr.isErr && getErr.errorOrNull is StorageFailure,
    '500 getObject error yields StorageFailure',
  );
  server.forcedStatus = null;

  // Pure error-mapper probe.
  final mapped = MinioClient.mapFailure(
    const SocketException('refused'),
    StackTrace.current,
    'probe',
  );
  _check(mapped is NetworkFailure, 'mapFailure maps SocketException');
}

// ---------------------------------------------------------------------------
// REQ-03: ArtifactContext, ArtifactHook, ArtifactPublisher & ArtifactStore
// ---------------------------------------------------------------------------

final class _RecordingHook extends ArtifactHook {
  _RecordingHook({
    required this.id,
    required this.priority,
    required this.log,
    this.accept = true,
    this.failWith,
    this.throwError,
  });

  @override
  final String id;

  @override
  final int priority;

  final List<String> log;
  final bool accept;
  final AppFailure? failWith;
  final Object? throwError;

  @override
  bool shouldPublish(ArtifactContext artifact) => accept;

  @override
  Future<Result<void, AppFailure>> onPublish(
    ArtifactContext artifact, {
    required ZfaContext context,
  }) async {
    log.add('$id:${artifact.id}:${artifact.get<String>('env') ?? '-'}');
    if (throwError != null) throw throwError!;
    if (failWith != null) return Result<void, AppFailure>.err(failWith!);
    return const Ok<void, AppFailure>(null);
  }
}

Future<void> _exerciseArtifactStore(
  ArtifactStore store,
  ZfaContext ctx,
  String label,
) async {
  const key = 'reports/run-1.json';
  final bytes = Uint8List.fromList(utf8.encode('{"ok":true}'));

  _checkEq(
    (await store.exists(key, context: ctx)).valueOrNull,
    false,
    '$label missing exists=false',
  );
  _checkEq(
    (await store.get(key, context: ctx)).valueOrNull,
    null,
    '$label missing get=null',
  );

  _check(
    (await store.put(
      key,
      bytes,
      contentType: 'application/json',
      context: ctx,
    )).isOk,
    '$label put ok',
  );
  _checkEq(
    (await store.exists(key, context: ctx)).valueOrNull,
    true,
    '$label exists=true after put',
  );
  _checkBytesEq(
    (await store.get(key, context: ctx)).valueOrNull ?? const <int>[],
    bytes,
    '$label byte parity',
  );
  _checkEq(
    (await store.contentType(key, context: ctx)).valueOrNull,
    'application/json',
    '$label contentType parity',
  );

  await store.put('other/a.txt', Uint8List.fromList([1]), context: ctx);
  final listed = (await store.list(
    prefix: 'reports/',
    context: ctx,
  )).valueOrNull;
  _checkEq(listed?.length, 1, '$label prefix list count');
  _checkEq(listed?.first, key, '$label prefix list key');

  _check((await store.delete(key, context: ctx)).isOk, '$label delete ok');
  _checkEq(
    (await store.exists(key, context: ctx)).valueOrNull,
    false,
    '$label exists=false after delete',
  );
}

Future<void> _runReq03(Directory rootDir) async {
  final ctx = ZfaContext.root();
  final memoryStore = InMemoryArtifactStore();
  final fileDir = Directory('${rootDir.path}/artifacts')..createSync();
  final fileStore = LocalFileArtifactStore(directory: fileDir.path);

  await _exerciseArtifactStore(memoryStore, ctx, 'InMemoryArtifactStore');
  await _exerciseArtifactStore(fileStore, ctx, 'LocalFileArtifactStore');

  // Battle-test probe: path traversal key stays contained inside fileDir.
  const traversalKey = '../escape/payload.txt';
  final putTraversal = await fileStore.put(
    traversalKey,
    Uint8List.fromList(utf8.encode('safe')),
    context: ctx,
  );
  _check(putTraversal.isOk, 'traversal key put contained safely');
  _check(
    !File('${rootDir.path}/escape/payload.txt').existsSync(),
    'traversal key did not escape store root directory',
  );
  _checkEq(
    utf8.decode(
      (await fileStore.get(traversalKey, context: ctx)).valueOrNull ??
          const <int>[],
    ),
    'safe',
    'traversal key round-trips cleanly',
  );

  // ArtifactPublisher priority ordering, filtering, and failure isolation.
  final log = <String>[];
  final publisher = ArtifactPublisher();
  final firstErr = AppFailure.storage(message: 'hook-b failed', code: 'b');
  publisher
    ..register(_RecordingHook(id: 'c', priority: 30, log: log))
    ..register(_RecordingHook(id: 'skip', priority: 5, log: log, accept: false))
    ..register(
      _RecordingHook(id: 'b', priority: 20, log: log, failWith: firstErr),
    )
    ..register(
      _RecordingHook(
        id: 'a',
        priority: 10,
        log: log,
        throwError: StateError('boom'),
      ),
    );

  final artifact = ArtifactContext(
    id: 'art-1',
    data: '<html>report</html>',
    contentType: 'text/html',
    reason: 'debug',
    metadata: const {'env': 'local'},
  );
  _check(artifact.isText && artifact.isHtml, 'ArtifactContext text/html flags');
  _check(!artifact.isBinary && !artifact.isImage, 'not binary/image');

  final result = await publisher.publish(artifact, context: ctx);
  _check(result.isErr, 'publisher surfaces first failure');
  _checkEq(
    log.join(','),
    'a:art-1:local,b:art-1:local,c:art-1:local',
    'hooks executed in ascending priority order with failure isolation',
  );
  _check(publisher.unregister('a'), 'unregister removed hook a');
  publisher.clear();
  _check(publisher.hooks.isEmpty, 'clear empties hooks');

  _pass('REQ-03', 'ArtifactContext, hooks, publisher & local/memory stores');
}

// ---------------------------------------------------------------------------
// REQ-04: Disk-bounded LRU ZfaMediaCacheProvider
// ---------------------------------------------------------------------------

final class _CountingComputePool implements ZfaComputePool {
  int runs = 0;

  @override
  Future<Result<O, AppFailure>> run<I, O>(
    I input,
    O Function(I input) work, {
    ZfaContext? context,
  }) async {
    runs++;
    try {
      return Ok<O, AppFailure>(work(input));
    } on Object catch (error, stackTrace) {
      return Err<O, AppFailure>(AppFailure.from(error, stackTrace));
    }
  }
}

Future<void> _runReq04(Directory rootDir) async {
  var now = DateTime.utc(2026, 12, 27, 12, 0, 0);
  final pool = _CountingComputePool();
  final cacheDir = Directory('${rootDir.path}/media_cache')..createSync();
  final cache = ZfaMediaCacheProvider(
    directory: cacheDir.path,
    maxBytes: 10,
    maxEntries: 2,
    ttl: const Duration(minutes: 5),
    computePool: pool,
    clock: () => now,
  );

  final opened = await cache.open();
  _check(opened.isOk, 'cache.open ok');

  final u1 = Uri.parse('https://example.invalid/1.bin');
  final u2 = Uri.parse('https://example.invalid/2.bin');
  final u3 = Uri.parse('https://example.invalid/3.bin');
  final u4 = Uri.parse('https://example.invalid/4.bin');
  final uBig = Uri.parse('https://example.invalid/big.bin');

  var fetches = 0;
  Future<Result<List<int>, AppFailure>> fetcher(List<int> bytes) async {
    fetches++;
    return Ok<List<int>, AppFailure>(bytes);
  }

  // Insert u1 (4 bytes) and u2 (4 bytes).
  final r1 = await cache.getOrFetch(u1, fetch: () => fetcher([1, 2, 3, 4]));
  final r2 = await cache.getOrFetch(u2, fetch: () => fetcher([5, 6, 7, 8]));
  _check(r1.isOk && !r1.valueOrNull!.fromCache, 'u1 fetched miss');
  _check(r2.isOk && !r2.valueOrNull!.fromCache, 'u2 fetched miss');
  _checkEq(cache.entryCount, 2, 'entryCount at maxEntries=2');
  _checkEq(cache.usedBytes, 8, 'usedBytes=8');

  // Touch u1 to make u2 the LRU entry.
  final r1Hit = await cache.getOrFetch(u1, fetch: () => fetcher([9]));
  _check(r1Hit.valueOrNull!.fromCache, 'u1 hit from cache');
  _checkEq(fetches, 2, 'cache hit did not invoke fetch');

  // Insert u3 (4 bytes): crosses maxEntries & maxBytes -> evicts u2, keeps u1.
  await cache.getOrFetch(u3, fetch: () => fetcher([10, 11, 12, 13]));
  _checkEq(cache.entryCount, 2, 'entryCount bounded by maxEntries');
  _checkEq(cache.usedBytes, 8, 'usedBytes bounded by maxBytes');
  final u1StillHit = await cache.getOrFetch(u1, fetch: () => fetcher([1]));
  _check(u1StillHit.valueOrNull!.fromCache, 'LRU preserved touched u1');

  // Advance clock past TTL -> evictExpired removes both.
  now = now.add(const Duration(minutes: 6));
  final evicted = await cache.evictExpired();
  _checkEq(evicted.valueOrNull, 2, 'evictExpired removed 2 stale entries');
  _checkEq(cache.entryCount, 0, 'entryCount 0 after evictExpired');
  _checkEq(cache.usedBytes, 0, 'usedBytes 0 after evictExpired');

  // Offline prefetch populates u4.
  final prefetched = await cache.prefetch([
    u4,
  ], fetch: (_) => fetcher([20, 21, 22]));
  _checkEq(prefetched.valueOrNull, 1, 'prefetch stored 1 entry');
  final beforeOfflineFetch = fetches;
  final u4Hit = await cache.getOrFetch(u4, fetch: () => fetcher([99]));
  _check(u4Hit.valueOrNull!.fromCache, 'prefetched u4 served offline');
  _checkEq(fetches, beforeOfflineFetch, 'no fetch after prefetch');

  // Battle-test probe: asset larger than maxBytes is returned without storing.
  final big = await cache.getOrFetch(
    uBig,
    fetch: () => fetcher(List<int>.filled(25, 7)),
  );
  _check(big.isOk && !big.valueOrNull!.fromCache, 'oversized asset returned');
  _checkEq(big.valueOrNull!.bytes.length, 25, 'oversized asset bytes intact');
  _checkEq(cache.usedBytes, 3, 'oversized asset did not corrupt usedBytes');
  _check(pool.runs > 0, 'all disk steps routed through injected computePool');

  final cleared = await cache.clear();
  _check(cleared.isOk, 'cache.clear ok');
  _checkEq(cache.entryCount, 0, 'entryCount 0 after clear');
  _checkEq(cache.usedBytes, 0, 'usedBytes 0 after clear');

  _pass('REQ-04', 'Disk-bounded LRU ZfaMediaCacheProvider');
}

// ---------------------------------------------------------------------------
// REQ-05: Zorphy Document Archetypes & sellerKey
// ---------------------------------------------------------------------------

void _runReq05() {
  final keyA = sellerKey('seller-a', 'item-42');
  final keyB = sellerKey('seller-b', 'item-42');
  _checkEq(keyA, 'seller-a/item-42', 'sellerKey format');
  _check(keyA != keyB, 'sellerKey isolates identical local IDs per seller');
  _checkEq(sellerKey('', '42'), '/42', 'empty sellerId stays distinct');

  final listing = Listing.fromTrusted(
    id: keyA,
    sellerId: 'seller-a',
    title: 'Mechanical Keyboard',
    updatedAt: 1767225600000,
  );
  final listingWire = listing.toWire();
  final decodedListing = Listing.fromWire(
    listingWire,
    mode: ZorphyWireMode.strict,
  );
  _check(
    decodedListing is BoundaryOk<Listing> && decodedListing.value == listing,
    'Listing wire round-trip equality',
  );
  final decodedJson = Listing.fromJson(listing.toJson());
  _check(
    decodedJson is BoundaryOk<Listing> && decodedJson.value == listing,
    'Listing JSON round-trip equality',
  );

  // Note: neither Listing nor PriceSnapshot declares nullable fields; verify
  // copyWith and Patch companions (diff/apply/toWire/fromWire/compose/invert).
  final renamed = listing.copyWith(title: 'Split Keyboard');
  _checkEq(renamed.title, 'Split Keyboard', 'Listing.copyWith updated title');
  _checkEq(renamed.id, listing.id, 'Listing.copyWith preserved id');
  final patch = ListingPatch.diff(listing, renamed);
  _check(patch.isNotEmpty, 'ListingPatch.diff non-empty');
  _checkEq(patch.apply(listing), renamed, 'ListingPatch.apply reproduces copy');
  final patchWire = ListingPatch.fromWire(patch.toWire());
  _check(patchWire is BoundaryOk<ListingPatch>, 'ListingPatch wire round-trip');
  _checkEq(
    Listing.resolvePath(Listing.titlePointer)?.get(listing),
    'Mechanical Keyboard',
    'Listing.resolvePath lens read',
  );

  // Corrupt wire inputs fail cleanly without throwing.
  for (final bad in ListingWireFixtures.corruptMaps()) {
    final res = Listing.fromWire(bad, mode: ZorphyWireMode.strict);
    _check(res is! BoundaryOk<Listing>, 'Listing rejects corrupt wire map');
  }

  final snapshot = PriceSnapshot.fromTrusted(
    id: keyA,
    sellerId: 'seller-a',
    priceCents: 12999,
    capturedAt: 1767225600000,
  );
  final decodedSnapshot = PriceSnapshot.fromWire(
    snapshot.toWire(),
    mode: ZorphyWireMode.strict,
  );
  _check(
    decodedSnapshot is BoundaryOk<PriceSnapshot> &&
        decodedSnapshot.value == snapshot,
    'PriceSnapshot wire round-trip equality',
  );
  final repriced = snapshot.copyWith(priceCents: 10999);
  final pricePatch = PriceSnapshotPatch.diff(snapshot, repriced);
  _checkEq(pricePatch.apply(snapshot), repriced, 'PriceSnapshotPatch.apply');
  for (final bad in PriceSnapshotWireFixtures.corruptMaps()) {
    final res = PriceSnapshot.fromWire(bad, mode: ZorphyWireMode.strict);
    _check(
      res is! BoundaryOk<PriceSnapshot>,
      'PriceSnapshot rejects corrupt wire map',
    );
  }

  // Battle-test probe: delimiter collision check under assertions.
  var assertsEnabled = false;
  assert(() {
    assertsEnabled = true;
    return true;
  }());
  if (assertsEnabled) {
    var threw = false;
    try {
      sellerKey('a/b', 'c');
    } on AssertionError {
      threw = true;
    }
    _check(threw, 'sellerKey rejects "/" in sellerId when asserts enabled');
  }

  _pass('REQ-05', 'Zorphy document archetypes & sellerKey scoping');
}

// ---------------------------------------------------------------------------
// REQ-06: Persistence Adapters, StoredDocument & Schema Migrations
// ---------------------------------------------------------------------------

Future<void> _exerciseAdapterParity(
  ZfaFreshnessAdapter backend,
  void Function(Duration) advanceClock,
  String label,
) async {
  final adapter = DurableDocumentAdapter<Listing>(
    descriptor: Listing.descriptor,
    backend: backend,
    policy: ZfaPersistencePolicy(
      clock: () => _req06Clock,
      ttls: const {Listing: Duration(minutes: 10)},
      retentions: const {Listing: Duration(minutes: 30)},
    ),
  );
  try {
    final a = Listing.fromTrusted(
      id: sellerKey('seller-a', '1'),
      sellerId: 'seller-a',
      title: 'Item A',
      updatedAt: 1,
    );
    final b = Listing.fromTrusted(
      id: sellerKey('seller-b', '1'),
      sellerId: 'seller-b',
      title: 'Item B',
      updatedAt: 2,
    );
    _check((await adapter.upsert(a)).isOk, '$label upsert a');
    _check((await adapter.upsert(b)).isOk, '$label upsert b');

    final readA = await adapter.read(a.id);
    _checkEq(readA.valueOrNull, a, '$label read a');

    final sellerA = adapter
        .query(where: ListingFields.sellerId.equals('seller-a'))
        .all();
    _checkEq(sellerA.length, 1, '$label seller-scoped query count');
    _checkEq(sellerA.first.id, a.id, '$label seller-scoped query id');

    final patched = await adapter.patch(
      a.id,
      ListingPatch(title: PatchValue.set('Item A+')),
    );
    _checkEq(patched.valueOrNull?.title, 'Item A+', '$label patch updated');

    final cas = await adapter.compareAndSet(
      a.id,
      (current) => current?.title == 'Item A+',
      (current) => current!.copyWith(title: 'Item A++'),
    );
    _checkEq(cas.valueOrNull?.title, 'Item A++', '$label compareAndSet');

    // Past TTL: read returns null, readRetained still sees document.
    advanceClock(const Duration(minutes: 15));
    _checkEq((await adapter.read(a.id)).valueOrNull, null, '$label past TTL');
    _check(
      adapter.readRetained(a.id) != null,
      '$label retained inside retention window',
    );

    // Past retention: purged completely.
    advanceClock(const Duration(minutes: 20));
    _checkEq(
      adapter.readRetained(a.id),
      null,
      '$label purged past retention window',
    );
  } finally {
    await adapter.dispose();
  }
}

DateTime _req06Clock = DateTime.utc(2026, 12, 27, 12, 0, 0);

Future<void> _runReq06(Directory rootDir) async {
  // Parity: InMemory vs LocalFile.
  _req06Clock = DateTime.utc(2026, 12, 27, 12, 0, 0);
  await _exerciseAdapterParity(
    InMemoryZfaPersistenceAdapter(
      policy: ZfaPersistencePolicy(
        clock: () => _req06Clock,
        ttls: const {Listing: Duration(minutes: 10)},
        retentions: const {Listing: Duration(minutes: 30)},
      ),
    ),
    (d) => _req06Clock = _req06Clock.add(d),
    'InMemory',
  );

  final fileDir = Directory('${rootDir.path}/persist_parity')..createSync();
  _req06Clock = DateTime.utc(2026, 12, 27, 12, 0, 0);
  await _exerciseAdapterParity(
    LocalFileZfaPersistenceAdapter(
      directory: fileDir.path,
      policy: ZfaPersistencePolicy(
        clock: () => _req06Clock,
        ttls: const {Listing: Duration(minutes: 10)},
        retentions: const {Listing: Duration(minutes: 30)},
      ),
    ),
    (d) => _req06Clock = _req06Clock.add(d),
    'LocalFile',
  );

  // Durability across restart + reopen.
  final durableDir = Directory('${rootDir.path}/persist_durable')..createSync();
  final doc = Listing.fromTrusted(
    id: sellerKey('seller-a', '99'),
    sellerId: 'seller-a',
    title: 'Survived Restart',
    updatedAt: 100,
  );
  final first = DurableDocumentAdapter<Listing>(
    descriptor: Listing.descriptor,
    backend: LocalFileZfaPersistenceAdapter(directory: durableDir.path),
  );
  await first.upsert(doc);
  await first.dispose();

  final reopened = DurableDocumentAdapter<Listing>(
    descriptor: Listing.descriptor,
    backend: LocalFileZfaPersistenceAdapter(directory: durableDir.path),
  );
  final loaded = await reopened.load();
  _checkEq(loaded.valueOrNull?.length, 1, 'reopened load count');
  _checkEq(loaded.valueOrNull?.first, doc, 'reopened load equality');
  await reopened.dispose();

  // Schema migration chain v1 -> v2 -> v3 using DocumentMigration typedef.
  final migDir = Directory('${rootDir.path}/persist_migrations')..createSync();
  final typeDir = Directory('${migDir.path}/Listing')..createSync();
  final encodedId = Uri.encodeComponent('seller-a/1');
  File('${typeDir.path}/$encodedId.json').writeAsStringSync(
    jsonEncode({
      'v': 1,
      'storedAt': DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch,
      'doc': {'id': 'seller-a/1', 'sellerId': 'seller-a', 'name': 'Old Title'},
    }),
  );

  Map<String, Object?> v1ToV2(Map<String, Object?> d) => <String, Object?>{
    'id': d['id'],
    'sellerId': d['sellerId'],
    'title': d['name'],
  };
  Map<String, Object?> v2ToV3(Map<String, Object?> d) => <String, Object?>{
    ...d,
    'updatedAt': 999,
  };
  final DocumentMigration m1 = v1ToV2;
  final DocumentMigration m2 = v2ToV3;
  final migratedAdapter = LocalFileZfaPersistenceAdapter(
    directory: migDir.path,
    schemaVersion: 3,
    migrations: [
      SchemaMigration(fromVersion: 1, toVersion: 2, migrate: m1),
      SchemaMigration(fromVersion: 2, toVersion: 3, migrate: m2),
    ],
  );
  final migratedDoc = await migratedAdapter.load(Listing, 'seller-a/1');
  _checkEq(
    migratedDoc?['title'],
    'Old Title',
    'migration v1->v2 renamed field',
  );
  _checkEq(migratedDoc?['updatedAt'], 999, 'migration v2->v3 added updatedAt');

  // Battle-test probe: missing migration step (version gap 1 -> 3).
  final gapAdapter = LocalFileZfaPersistenceAdapter(
    directory: migDir.path,
    schemaVersion: 3,
    migrations: [
      SchemaMigration(fromVersion: 2, toVersion: 3, migrate: v2ToV3),
    ],
  );
  var gapThrew = false;
  try {
    await gapAdapter.load(Listing, 'seller-a/1');
  } on StateError {
    gapThrew = true;
  }
  _check(gapThrew, 'missing migration step fails loudly with StateError');

  _pass('REQ-06', 'Persistence adapters, StoredDocument & schema migrations');
}

// ---------------------------------------------------------------------------
// REQ-07: Freshness Reader & Deterministic Fault Injection
// ---------------------------------------------------------------------------

Future<void> _runReq07(Directory rootDir) async {
  var now = DateTime.utc(2026, 12, 27, 12, 0, 0);
  const ttl = Duration(minutes: 15);
  final doc = StoredDocument(
    id: 'seller-a/p1',
    wire: const {'id': 'seller-a/p1'},
    storedAt: now,
  );

  // classifyFreshness boundary matrix.
  _checkEq(
    classifyFreshness(doc: null, ttl: ttl, now: now),
    Freshness.missing,
    'classifyFreshness null -> missing',
  );
  _checkEq(
    classifyFreshness(doc: doc, ttl: null, now: now),
    Freshness.fresh,
    'classifyFreshness null ttl -> fresh',
  );
  _checkEq(
    classifyFreshness(
      doc: doc,
      ttl: ttl,
      now: now.subtract(const Duration(seconds: 10)),
    ),
    Freshness.fresh,
    'classifyFreshness clock-backwards -> fresh',
  );
  _checkEq(
    classifyFreshness(doc: doc, ttl: ttl, now: now.add(ttl)),
    Freshness.fresh,
    'classifyFreshness exact ttl -> fresh',
  );
  _checkEq(
    classifyFreshness(
      doc: doc,
      ttl: ttl,
      now: now.add(ttl + const Duration(seconds: 1)),
    ),
    Freshness.stale,
    'classifyFreshness past ttl -> stale',
  );

  // ZfaCacheReader + RetainedReader across missing/fresh/stale/offline/SWR.
  final policy = ZfaPersistencePolicy(
    clock: () => now,
    ttls: const {PriceSnapshot: ttl},
    retentions: const {PriceSnapshot: Duration(hours: 2)},
  );
  final durableAdapter = DurableDocumentAdapter<PriceSnapshot>(
    descriptor: PriceSnapshot.descriptor,
    backend: InMemoryZfaPersistenceAdapter(policy: policy),
    policy: policy,
  );
  final RetainedReader<PriceSnapshot> retainedReader = durableAdapter;
  final reader = ZfaCacheReader<PriceSnapshot>(
    adapter: retainedReader,
    policy: policy,
  );

  final snapId = sellerKey('seller-a', 'sku-1');
  final snapV1 = PriceSnapshot.fromTrusted(
    id: snapId,
    sellerId: 'seller-a',
    priceCents: 1000,
    capturedAt: now.millisecondsSinceEpoch,
  );
  final snapV2 = PriceSnapshot.fromTrusted(
    id: snapId,
    sellerId: 'seller-a',
    priceCents: 1200,
    capturedAt: now.add(const Duration(minutes: 20)).millisecondsSinceEpoch,
  );

  final missing = await reader.read(snapId);
  _checkEq(missing.freshness, Freshness.missing, 'initial read missing');
  _checkEq(missing.value, null, 'initial read null');

  final swrMiss = await reader.staleWhileRevalidate(
    snapId,
    revalidate: () async => snapV1,
  );
  _checkEq(swrMiss.freshness, Freshness.missing, 'SWR miss reports missing');
  _checkEq(swrMiss.value, snapV1, 'SWR miss fetches synchronously');

  final freshHit = await reader.read(snapId);
  _checkEq(freshHit.freshness, Freshness.fresh, 'fresh read reports fresh');
  _checkEq(freshHit.value, snapV1, 'fresh read returns snapV1');

  // Advance past TTL -> stale read is null, offline returns snapV1, SWR refreshes.
  now = now.add(const Duration(minutes: 20));
  final staleRead = await reader.read(snapId);
  _checkEq(staleRead.freshness, Freshness.stale, 'stale read reports stale');
  _checkEq(staleRead.value, null, 'stale TTL read returns null');
  _checkEq(
    await reader.readOffline(snapId),
    snapV1,
    'readOffline serves stale',
  );

  final ServedRead<PriceSnapshot?> swrStale = await reader.staleWhileRevalidate(
    snapId,
    revalidate: () async => snapV2,
  );
  _checkEq(swrStale.freshness, Freshness.stale, 'SWR stale reports stale');
  _checkEq(swrStale.value, snapV1, 'SWR stale serves old value immediately');
  await reader.pending;

  final refreshed = await reader.read(snapId);
  _checkEq(refreshed.freshness, Freshness.fresh, 'post-SWR read is fresh');
  _checkEq(refreshed.value, snapV2, 'post-SWR read serves snapV2');

  await durableAdapter.dispose();

  // Fault injection at CommitPhase.beforeCommit and CommitPhase.afterCommit.
  for (final phase in CommitPhase.values) {
    final faultDir = Directory('${rootDir.path}/fault_${phase.name}')
      ..createSync();
    final injector = WriteFaultInjector.crashAt(
      writeNumber: 2,
      phase: phase,
      entityType: Listing,
    );
    final backend = LocalFileZfaPersistenceAdapter(
      directory: faultDir.path,
      policy: ZfaPersistencePolicy(fault: injector),
    );
    final v1 = {
      'id': 'seller-a/1',
      'sellerId': 'seller-a',
      'title': 'v1',
      'updatedAt': 1,
    };
    final v2 = {
      'id': 'seller-a/1',
      'sellerId': 'seller-a',
      'title': 'v2',
      'updatedAt': 2,
    };
    final v3 = {
      'id': 'seller-a/1',
      'sellerId': 'seller-a',
      'title': 'v3',
      'updatedAt': 3,
    };

    await backend.persist(Listing, v1);
    var crashed = false;
    try {
      await backend.persist(Listing, v2);
    } on SimulatedCrash {
      crashed = true;
    }
    _check(crashed, 'SimulatedCrash fired for ${phase.name}');

    final reopened = LocalFileZfaPersistenceAdapter(directory: faultDir.path);
    final afterCrash = await reopened.load(Listing, 'seller-a/1');
    final expectedTitle = phase == CommitPhase.beforeCommit ? 'v1' : 'v2';
    _checkEq(
      afterCrash?['title'],
      expectedTitle,
      'atomicity preserved on ${phase.name}',
    );

    // Battle-test probe: subsequent write #3 succeeds without stalling.
    await backend.persist(Listing, v3);
    final afterRetry = await reopened.load(Listing, 'seller-a/1');
    _checkEq(
      afterRetry?['title'],
      'v3',
      'retry write #3 succeeded on ${phase.name}',
    );
  }

  _pass('REQ-07', 'Freshness reader & deterministic fault injection');
}
