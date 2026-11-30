/// The artifact-storage port and its in-memory / local-file backends
/// (v8, STO-V8-000).
///
/// [ArtifactStore] is the **separate** port for large raw payloads (HTML
/// dumps, screenshots, PDFs) that do not belong in the descriptor-wire
/// document store: it stores opaque bytes under a string key with an optional
/// content type, and lists / deletes by key prefix. The document store
/// ([ZfaPersistenceAdapter]) and the artifact store are deliberately distinct
/// boundaries — the issue requires "a separate ArtifactStore port for large
/// raw payloads".
///
/// Two deterministic backends ship:
/// - [InMemoryArtifactStore] — a `Map`-backed test double;
/// - [LocalFileArtifactStore] — a disk backend whose writes commit atomically
///   (temp file + rename) and which honours a [WriteFaultInjector], so a crash
///   before the rename leaves no partial artifact.
library;

import 'dart:io';
import 'dart:typed_data';

import '../persistence/fault_injection.dart';

/// A port for large raw payloads, keyed by a string key.
abstract class ArtifactStore {
  /// Stores [bytes] under [key], with an optional [contentType].
  Future<void> put(String key, Uint8List bytes, {String? contentType});

  /// The bytes stored under [key], or `null` when absent.
  Future<Uint8List?> get(String key);

  /// The content type stored under [key], or `null` when absent or when the
  /// artifact was stored without one.
  Future<String?> contentType(String key);

  /// Whether an artifact is stored under [key].
  Future<bool> exists(String key);

  /// Deletes the artifact under [key]. A missing key is a no-op.
  Future<void> delete(String key);

  /// Every key whose name starts with [prefix], sorted.
  Future<List<String>> list({String? prefix});
}

/// An in-memory [ArtifactStore] — the deterministic test double.
class InMemoryArtifactStore implements ArtifactStore {
  /// Creates an empty in-memory artifact store.
  InMemoryArtifactStore();

  final Map<String, _Artifact> _data = <String, _Artifact>{};

  @override
  Future<void> put(String key, Uint8List bytes, {String? contentType}) async {
    _data[key] = _Artifact(
      bytes: Uint8List.fromList(bytes),
      contentType: contentType,
    );
  }

  @override
  Future<Uint8List?> get(String key) async {
    final artifact = _data[key];
    return artifact == null ? null : Uint8List.fromList(artifact.bytes);
  }

  @override
  Future<String?> contentType(String key) async => _data[key]?.contentType;

  @override
  Future<bool> exists(String key) async => _data.containsKey(key);

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
  }

  @override
  Future<List<String>> list({String? prefix}) async {
    final keys =
        _data.keys.where((k) => prefix == null || k.startsWith(prefix)).toList()
          ..sort();
    return keys;
  }
}

/// A local-file [ArtifactStore] with atomic, fault-injectable writes.
class LocalFileArtifactStore implements ArtifactStore {
  /// Creates a disk-backed store rooted at [directory].
  ///
  /// [fault] arms deterministic crash injection: a [CommitPhase.beforeCommit]
  /// crash throws before the temp file is created; a [CommitPhase.afterCommit]
  /// crash throws after the atomic rename, so the committed bytes stand.
  LocalFileArtifactStore({required String directory, WriteFaultInjector? fault})
    : _root = Directory(directory),
      _fault = fault;

  final Directory _root;
  final WriteFaultInjector? _fault;

  File _fileFor(String key) =>
      File('${_root.path}/${Uri.encodeComponent(key)}.artifact');

  File _contentTypeFileFor(String key) =>
      File('${_fileFor(key).path}.content-type');

  @override
  Future<void> put(String key, Uint8List bytes, {String? contentType}) async {
    _fault?.beforeWrite(ArtifactStore);
    final file = _fileFor(key);
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    // Atomic commit: the rename is the single step that makes the bytes live.
    await tmp.rename(file.path);
    // Persist the content type alongside the bytes in a sibling sidecar so the
    // stored value is retrievable (the port's contract implies it).
    final contentTypeFile = _contentTypeFileFor(key);
    if (contentType == null) {
      if (contentTypeFile.existsSync()) contentTypeFile.deleteSync();
    } else {
      final contentTypeTmp = File('${contentTypeFile.path}.tmp');
      await contentTypeTmp.writeAsString(contentType, flush: true);
      await contentTypeTmp.rename(contentTypeFile.path);
    }
    _fault?.afterCommit(ArtifactStore);
  }

  @override
  Future<Uint8List?> get(String key) async {
    final file = _fileFor(key);
    if (!file.existsSync()) return null;
    return file.readAsBytesSync();
  }

  @override
  Future<String?> contentType(String key) async {
    final file = _contentTypeFileFor(key);
    if (!file.existsSync()) return null;
    return file.readAsStringSync();
  }

  @override
  Future<bool> exists(String key) async => _fileFor(key).existsSync();

  @override
  Future<void> delete(String key) async {
    final file = _fileFor(key);
    if (file.existsSync()) file.deleteSync();
    final contentTypeFile = _contentTypeFileFor(key);
    if (contentTypeFile.existsSync()) contentTypeFile.deleteSync();
  }

  @override
  Future<List<String>> list({String? prefix}) async {
    if (!_root.existsSync()) return const <String>[];
    final keys = <String>[];
    for (final entity in _root.listSync()) {
      if (entity is! File || !entity.path.endsWith('.artifact')) continue;
      final name = entity.uri.pathSegments.last;
      // Strip only the trailing `.artifact` suffix — a key that itself contains
      // `.artifact` (e.g. `foo.artifactbar`) must survive the round-trip.
      final key = Uri.decodeComponent(
        name.substring(0, name.length - '.artifact'.length),
      );
      if (prefix == null || key.startsWith(prefix)) keys.add(key);
    }
    keys.sort();
    return keys;
  }
}

/// One stored artifact: its bytes plus an optional content type.
final class _Artifact {
  _Artifact({required this.bytes, this.contentType});

  final Uint8List bytes;
  final String? contentType;
}
