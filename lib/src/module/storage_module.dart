/// The storage composition unit (v8): `StorageModule implements ZfaModule`.
///
/// The module is a DESCRIPTOR, not a service locator (zuraffa_core#291): it
/// exposes no `get<T>()` / `register<T>(Object)` and keys nothing by [Type].
/// Every capability it drives arrives through the constructor as a typed port,
/// and the kernel's three-phase lifecycle drives it:
///
/// 1. [registerDescriptors] — registers this package's Zorphy entity
///    descriptors (`Listing`, `PriceSnapshot`) before the store is built.
/// 2. [configure] — registers the constructor-injected store adapters on the
///    bootstrap builder and contributes the storage failure classifier.
/// 3. [start] / [stop] — marks the capability started and tears it down in
///    reverse order, idempotently.
library;

import 'dart:async';
import 'dart:io';

import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

import '../artifacts/artifact_hook.dart';
import '../artifacts/artifact_store.dart';
import '../documents/listing_document.dart';
import '../documents/price_snapshot_document.dart';
import '../minio_client.dart';

/// Maps a raw storage error onto the v8 [AppFailure] vocabulary.
///
/// Registered as a host-level [FailureClassifier] by
/// [StorageModule.configure]: it answers only for the errors it owns (filesystem
/// and transport) and `null` for the rest, so the kernel's default
/// classification still applies to everything else. It never throws.
AppFailure? classifyStorageFailure(Object error, StackTrace? stackTrace) {
  if (error is AppFailure) return error;
  return switch (error) {
    TimeoutException() => AppFailure.timeout(message: '$error'),
    FileSystemException() => AppFailure.storage(
      message: '$error',
      code: 'storage.filesystem',
    ),
    SocketException() => AppFailure.network(
      message: '$error',
      reason: NetworkFailureReason.connect,
      vendorCode: 'socket',
    ),
    HttpException() => AppFailure.network(
      message: '$error',
      reason: NetworkFailureReason.protocol,
      vendorCode: 'http',
    ),
    _ => null,
  };
}

/// The storage module: the v8 composition unit of this capability.
final class StorageModule extends ZfaModule {
  /// Creates the module from its injected capability ports.
  ///
  /// [storeAdapters] are the durable adapters registered on the bootstrap
  /// builder (typically a `DurableDocumentAdapter` per entity type);
  /// [dependencies] declares the module ids that must start before this one.
  StorageModule({
    ArtifactStore? artifactStore,
    ArtifactPublisher? artifactPublisher,
    ObjectStoragePort? objectStorage,
    List<ZfaStoreAdapter<ZorphyEntityBase>> storeAdapters = const [],
    Set<String> dependencies = const <String>{},
  }) : _artifactStore = artifactStore, // ignore: prefer_initializing_formals
       // ignore: prefer_initializing_formals -- a named parameter cannot be private.
       _artifactPublisher = artifactPublisher,
       // ignore: prefer_initializing_formals -- a named parameter cannot be private.
       _objectStorage = objectStorage,
       _storeAdapters = List<ZfaStoreAdapter<ZorphyEntityBase>>.unmodifiable(
         storeAdapters,
       ),
       dependsOn = Set<String>.unmodifiable(dependencies);

  final ArtifactStore? _artifactStore;
  final ArtifactPublisher? _artifactPublisher;
  final ObjectStoragePort? _objectStorage;
  final List<ZfaStoreAdapter<ZorphyEntityBase>> _storeAdapters;

  @override
  final Set<String> dependsOn;

  @override
  String get id => 'zuraffa_storage';

  /// The injected artifact-store port, when one was supplied.
  ArtifactStore? get artifactStore => _artifactStore;

  /// The injected artifact-publisher port, when one was supplied.
  ArtifactPublisher? get artifactPublisher => _artifactPublisher;

  /// The injected object-storage port, when one was supplied.
  ObjectStoragePort? get objectStorage => _objectStorage;

  /// The durable adapters this module registers on the builder.
  List<ZfaStoreAdapter<ZorphyEntityBase>> get storeAdapters => _storeAdapters;

  bool _started = false;
  bool _stopped = false;

  /// Whether [start] has completed.
  bool get isStarted => _started;

  @override
  void registerDescriptors(ZfaTypeRegistry registry) {
    registry
      ..register(Listing.descriptor)
      ..register(PriceSnapshot.descriptor);
  }

  @override
  void configure(ZfaBootstrapBuilder builder) {
    for (final adapter in _storeAdapters) {
      builder.registerStoreAdapter(adapter);
    }
    builder.registerFailureClassifier(classifyStorageFailure);
  }

  @override
  Future<Result<void, AppFailure>> start(ZfaContext context) async {
    if (_stopped) {
      // The adapters are disposed and the injected storage is closed: a
      // "restart" would answer Ok over dead resources. Mirror the SQLite
      // module's guard instead of pretending to start.
      return Result<void, AppFailure>.err(
        AppFailure.storage(
          message:
              'StorageModule.start after stop '
              '--> fix: build a new module instead of restarting a stopped one.',
          code: 'storage.module_stopped',
        ),
      );
    }
    if (_started) return const Ok<void, AppFailure>(null);
    final abort = context.abortFailure;
    if (abort != null) return Result<void, AppFailure>.err(abort);
    _started = true;
    return const Ok<void, AppFailure>(null);
  }

  @override
  Future<void> stop() async {
    // Idempotent and safe after a partial start: every resource is released
    // at most once and nothing here throws.
    _started = false;
    if (_stopped) return;
    _stopped = true;
    for (final adapter in _storeAdapters) {
      try {
        await adapter.dispose();
      } on Object {
        // ZfaModule.stop must not throw, and one adapter's failure must not
        // skip the remaining releases.
      }
    }
    try {
      _objectStorage?.close();
    } on Object {
      // Same contract: the teardown never throws.
    }
  }
}
