/// Local-filesystem [ZfaPersistenceAdapter] with atomic commits, injected
/// clock, per-type TTL and retention, schema migrations and deterministic
/// fault injection (v8, STO-V8-000).
///
/// Each record is one JSON envelope under `<directory>/<TypeName>/<id>.json`:
///
/// ```json
/// {"v": 2, "storedAt": 1767225600000, "doc": {"id": "seller-a/42", ...}}
/// ```
///
/// - **Atomic commits** — a write lands in a sibling `.tmp` file that is then
///   renamed over the target, so a crash before the rename leaves the previous
///   file (or no file) intact and never a half-written one. A
///   [WriteFaultInjector] armed at [CommitPhase.beforeCommit] throws before the
///   temp file is created; one armed at [CommitPhase.afterCommit] throws after
///   the rename, so the committed value stands.
/// - **Schema migrations** — the envelope records the [schemaVersion] it was
///   written under; a read of an older envelope runs the registered
///   [SchemaMigration]s in ascending order up to [schemaVersion] before the
///   document is returned.
/// - **Freshness / retention** — `load` / `loadAll` read as a miss past the
///   per-type TTL and purge past the per-type retention; [readRaw] /
///   [readAllRaw] surface the retained-but-stale record a stale serve needs.
library;

import 'dart:convert';
import 'dart:io';

import 'fault_injection.dart';
import 'schema_migration.dart';
import 'stored_document.dart';
import 'zfa_freshness_adapter.dart';
import 'zfa_persistence_policy.dart';

/// A local-file persistence backend.
class LocalFileZfaPersistenceAdapter implements ZfaFreshnessAdapter {
  /// Creates a backend rooted at [directory].
  ///
  /// [policy] carries the injected clock, per-type TTL/retention and any armed
  /// [WriteFaultInjector]. [schemaVersion] is the version new records are
  /// stamped with; [migrations] upgrade older envelopes on read. [idField]
  /// names the wire field the principal id is read from (default `'id'`).
  LocalFileZfaPersistenceAdapter({
    required String directory,
    ZfaPersistencePolicy? policy,
    this.schemaVersion = 1,
    List<SchemaMigration> migrations = const <SchemaMigration>[],
    this.idField = 'id',
  }) : _root = Directory(directory),
       _policy = policy ?? ZfaPersistencePolicy(),
       _migrations = _sortedMigrations(migrations);

  final Directory _root;
  final ZfaPersistencePolicy _policy;

  /// The wire field the principal id is read from.
  final String idField;

  /// The schema version new records are stamped with.
  final int schemaVersion;

  final List<SchemaMigration> _migrations;

  File _fileFor(Type entityType, String id) => File(
    '${_root.path}/${entityType.toString()}/'
    '${Uri.encodeComponent(id)}.json',
  );

  @override
  Future<void> persist(Type entityType, Map<String, Object?> document) async {
    final fault = _policy.fault;
    fault?.beforeWrite(entityType);
    final id = _idOf(document);
    final file = _fileFor(entityType, id);
    await file.parent.create(recursive: true);
    final envelope = <String, Object?>{
      'v': schemaVersion,
      'storedAt': _policy.now().millisecondsSinceEpoch,
      'doc': document,
    };
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(const JsonEncoder().convert(envelope), flush: true);
    // Atomic commit: the rename is the single step that makes the write live.
    await tmp.rename(file.path);
    fault?.afterCommit(entityType);
  }

  @override
  Future<Map<String, Object?>?> load(Type entityType, String id) async {
    final doc = await _readRawAsync(entityType, id);
    if (doc == null) return null;
    if (_isPastTtl(entityType, doc.storedAt)) return null;
    return doc.wire;
  }

  @override
  Future<List<Map<String, Object?>>> loadAll(Type entityType) async {
    final result = <Map<String, Object?>>[];
    await for (final doc in _readAllRawAsync(entityType)) {
      if (_isPastTtl(entityType, doc.storedAt)) continue;
      result.add(doc.wire);
    }
    return result;
  }

  @override
  Future<void> remove(Type entityType, String id) async {
    final file = _fileFor(entityType, id);
    if (await file.exists()) await file.delete();
  }

  @override
  Future<void> clear(Type entityType) async {
    final dir = Directory('${_root.path}/${entityType.toString()}');
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  @override
  StoredDocument? readRaw(Type entityType, String id) {
    final file = _fileFor(entityType, id);
    if (!file.existsSync()) return null;
    final doc = _decodeEnvelope(file.readAsStringSync(), id);
    if (!_withinRetention(entityType, doc.storedAt)) {
      // Past retention: purge and read as absent.
      if (file.existsSync()) file.deleteSync();
      return null;
    }
    return doc;
  }

  /// The asynchronous face of [readRaw]: the same envelope decode and
  /// retention purge over non-blocking file I/O.
  Future<StoredDocument?> _readRawAsync(Type entityType, String id) async {
    final file = _fileFor(entityType, id);
    if (!await file.exists()) return null;
    final doc = _decodeEnvelope(await file.readAsString(), id);
    if (!_withinRetention(entityType, doc.storedAt)) {
      if (await file.exists()) await file.delete();
      return null;
    }
    return doc;
  }

  Stream<StoredDocument> _readAllRawAsync(Type entityType) async* {
    final dir = Directory('${_root.path}/${entityType.toString()}');
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      final name = entity.uri.pathSegments.last;
      final id = Uri.decodeComponent(
        name.substring(0, name.length - '.json'.length),
      );
      final doc = await _readRawAsync(entityType, id);
      if (doc != null) yield doc;
    }
  }

  StoredDocument _decodeEnvelope(String source, String id) {
    final decoded = jsonDecode(source) as Map;
    final version = (decoded['v'] as num?)?.toInt() ?? schemaVersion;
    final storedAt = DateTime.fromMillisecondsSinceEpoch(
      (decoded['storedAt'] as num?)?.toInt() ?? 0,
    );
    final rawDoc = Map<String, Object?>.from(decoded['doc'] as Map);
    return StoredDocument(
      id: id,
      wire: _migrate(rawDoc, version),
      storedAt: storedAt,
    );
  }

  @override
  Iterable<StoredDocument> readAllRaw(Type entityType) {
    final dir = Directory('${_root.path}/${entityType.toString()}');
    if (!dir.existsSync()) return const <StoredDocument>[];
    final result = <StoredDocument>[];
    for (final entity in dir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      final name = entity.uri.pathSegments.last;
      // Strip only the trailing `.json` suffix — an id that itself contains
      // `.json` (e.g. `foo.jsonbar`) must survive the round-trip.
      final id = Uri.decodeComponent(
        name.substring(0, name.length - '.json'.length),
      );
      final doc = readRaw(entityType, id);
      if (doc != null) result.add(doc);
    }
    return result;
  }

  /// Runs the registered migrations against [doc] from [version] up to
  /// [schemaVersion], returning the upgraded map.
  Map<String, Object?> _migrate(Map<String, Object?> doc, int version) {
    var current = version;
    var upgraded = doc;
    while (current < schemaVersion) {
      final step = _migrations
          .where((m) => m.fromVersion == current)
          .firstOrNull;
      if (step == null) {
        throw StateError(
          'No SchemaMigration from v$current to v${current + 1} '
          '(schemaVersion $schemaVersion).',
        );
      }
      upgraded = step.migrate(upgraded);
      current = step.toVersion;
    }
    return upgraded;
  }

  String _idOf(Map<String, Object?> document) {
    final id = document[idField];
    if (id is! String) {
      throw ArgumentError.value(
        idField,
        'idField',
        'stored document has no String principal id under "$idField"',
      );
    }
    return id;
  }

  bool _isPastTtl(Type type, DateTime storedAt) {
    final ttl = _policy.ttl(type);
    if (ttl == null) return false;
    return _policy.now().difference(storedAt) > ttl;
  }

  bool _withinRetention(Type type, DateTime storedAt) {
    final retention = _policy.retention(type);
    if (retention == null) return true;
    return _policy.now().difference(storedAt) <= retention;
  }

  static List<SchemaMigration> _sortedMigrations(
    List<SchemaMigration> migrations,
  ) {
    final sorted = List<SchemaMigration>.of(migrations)
      ..sort((a, b) => a.fromVersion.compareTo(b.fromVersion));
    return List<SchemaMigration>.unmodifiable(sorted);
  }
}
