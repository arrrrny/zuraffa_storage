import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';

import 'sqlite_durable_storage.dart';

/// The SQLite persistence module of a Zuraffa application.
///
/// It owns the [SqliteDurableStorage] (the WAL journal, sync outbox,
/// idempotency and durable task store over one database) and registers the
/// SQLite store adapters a host hands it on the [ZfaBootstrapBuilder].
///
/// [stop] is idempotent and never throws: it closes the durable storage (and,
/// with it, the database handle the module owns) at most once, and tolerates
/// a partial start.
final class ZuraffaSqliteModule extends ZfaModule {
  ZuraffaSqliteModule({
    required this.storage,
    List<ZfaStoreAdapter<ZorphyEntityBase>> storeAdapters = const [],
  }) : _storeAdapters = List<ZfaStoreAdapter<ZorphyEntityBase>>.unmodifiable(
         storeAdapters,
       );

  /// The durable SQLite storage this module owns.
  final SqliteDurableStorage storage;

  final List<ZfaStoreAdapter<ZorphyEntityBase>> _storeAdapters;

  bool _stopped = false;

  @override
  String get id => 'zuraffa_sqlite';

  /// The store adapters registered on the bootstrap builder.
  List<ZfaStoreAdapter<ZorphyEntityBase>> get storeAdapters => _storeAdapters;

  /// Whether [stop] has already run.
  bool get isStopped => _stopped;

  @override
  void configure(ZfaBootstrapBuilder builder) {
    for (final adapter in _storeAdapters) {
      builder.registerStoreAdapter(adapter);
    }
  }

  @override
  Future<Result<void, AppFailure>> start(ZfaContext context) async {
    if (_stopped) {
      return Result<void, AppFailure>.err(
        AppFailure.storage(
          message:
              'ZuraffaSqliteModule.start after stop '
              '--> fix: build a new module instead of restarting a stopped one.',
          code: 'storage.module_stopped',
        ),
      );
    }
    return const Ok<void, AppFailure>(null);
  }

  @override
  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    try {
      // The adapters own broadcast controllers; closing the storage alone
      // would leave every watcher stream open.
      for (final adapter in _storeAdapters) {
        await adapter.dispose();
      }
    } finally {
      await storage.close();
    }
  }
}
