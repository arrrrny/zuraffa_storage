// Tests for the v8 composition unit: StorageModule implements ZfaModule.

import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

void main() {
  group('StorageModule', () {
    test('declares its identity and dependencies', () {
      final module = StorageModule(dependencies: {'zk_module'});
      expect(module.id, 'zuraffa_storage');
      expect(module.dependsOn, {'zk_module'});
      expect(StorageModule().dependsOn, isEmpty);
    });

    test('registers the package descriptors in phase 1', () {
      final registry = ZfaTypeRegistry();
      StorageModule().registerDescriptors(registry);
      expect(registry.contains('Listing'), isTrue);
      expect(registry.contains('PriceSnapshot'), isTrue);
    });

    test('configures store adapters and the failure classifier', () {
      final adapter = DurableDocumentAdapter<Listing>(
        descriptor: Listing.descriptor,
        backend: InMemoryZfaPersistenceAdapter(),
      );
      final module = StorageModule(storeAdapters: [adapter]);
      final builder = ZfaBootstrapBuilder();
      module.configure(builder);

      expect(builder.storeAdapters, hasLength(1));
      expect(builder.failureClassifiers, hasLength(1));
    });

    test('stop releases the injected resources exactly once', () async {
      final client = _RecordingMinioClient();
      final adapter = DurableDocumentAdapter<Listing>(
        descriptor: Listing.descriptor,
        backend: InMemoryZfaPersistenceAdapter(),
      );
      final module = StorageModule(
        objectStorage: client,
        storeAdapters: [adapter],
      );

      await module.stop();
      await module.stop();

      expect(client.closeCalls, 1);
      // A disposed adapter's mirror refuses further writes.
      expect(
        () => adapter.store.upsert<Listing>(
          Listing.descriptor,
          Listing.fromTrusted(
            id: 'a/1',
            sellerId: 'a',
            title: 'x',
            updatedAt: 0,
          ),
        ),
        throwsStateError,
      );
    });

    test('start after stop is refused like the SQLite module', () async {
      final module = StorageModule();
      final context = ZfaContext.root();
      expect((await module.start(context)).isOk, isTrue);
      await module.stop();

      final restarted = await module.start(context);
      expect(restarted.isErr, isTrue);
      expect(restarted.errorOrNull?.code, 'storage.module_stopped');
      expect(module.isStarted, isFalse);
    });

    test(
      'stop releases every adapter and the storage when one throws',
      () async {
        final client = _RecordingMinioClient();
        final throwing = _ThrowingAdapter();
        final adapter = DurableDocumentAdapter<Listing>(
          descriptor: Listing.descriptor,
          backend: InMemoryZfaPersistenceAdapter(),
        );
        final module = StorageModule(
          objectStorage: client,
          storeAdapters: [throwing, adapter],
        );

        await expectLater(module.stop(), completes);

        expect(throwing.disposeCalls, 1);
        expect(client.closeCalls, 1);
        // The adapter after the throwing one was still disposed.
        expect(
          () => adapter.store.upsert<Listing>(
            Listing.descriptor,
            Listing.fromTrusted(
              id: 'a/1',
              sellerId: 'a',
              title: 'x',
              updatedAt: 0,
            ),
          ),
          throwsStateError,
        );
      },
    );

    test('start is idempotent and stop is safe twice', () async {
      final module = StorageModule();
      final context = ZfaContext.root();

      expect((await module.start(context)).isOk, isTrue);
      expect(module.isStarted, isTrue);
      expect((await module.start(context)).isOk, isTrue);

      await module.stop();
      expect(module.isStarted, isFalse);
      await module.stop();
      expect(module.isStarted, isFalse);
    });

    test('start refuses a done context with its typed abort', () async {
      final cancellation = CancellationToken()..cancel('operator');
      final module = StorageModule();
      final result = await module.start(
        ZfaContext.root(cancellation: cancellation),
      );
      expect(result.isErr, isTrue);
      expect(result.errorOrNull, isA<CancelledFailure>());
      expect(module.isStarted, isFalse);
    });

    test('exposes its injected ports', () {
      final store = InMemoryArtifactStore();
      final publisher = ArtifactPublisher();
      final module = StorageModule(
        artifactStore: store,
        artifactPublisher: publisher,
      );
      expect(module.artifactStore, same(store));
      expect(module.artifactPublisher, same(publisher));
      expect(module.objectStorage, isNull);
    });
  });

  group('classifyStorageFailure', () {
    test('maps filesystem errors to a storage failure', () {
      final failure = classifyStorageFailure(
        const FileSystemException('disk full', '/tmp/x'),
        StackTrace.empty,
      );
      expect(failure, isA<StorageFailure>());
    });

    test('maps a timeout to a timeout failure', () {
      final failure = classifyStorageFailure(
        TimeoutException('slow'),
        StackTrace.empty,
      );
      expect(failure, isA<TimeoutFailure>());
    });

    test('passes an AppFailure through unchanged', () {
      const original = NotFoundFailure(message: 'gone');
      expect(
        classifyStorageFailure(original, StackTrace.empty),
        same(original),
      );
    });

    test('returns null for an unknown error', () {
      expect(
        classifyStorageFailure(StateError('nope'), StackTrace.empty),
        isNull,
      );
    });
  });
}

/// A store adapter whose release always fails, to pin `stop()`'s contract.
class _ThrowingAdapter implements ZfaStoreAdapter<ZorphyEntityBase<Object>> {
  int disposeCalls = 0;

  @override
  Future<void> dispose() async {
    disposeCalls++;
    throw StateError('dispose failed');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingMinioClient extends MinioClient {
  _RecordingMinioClient()
    : super(
        endpoint: 'https://artifacts.zuzu.dev',
        accessKey: 'test-access-key',
        secretKey: 'test-secret-key',
      );

  int closeCalls = 0;

  @override
  void close() {
    closeCalls++;
  }
}
