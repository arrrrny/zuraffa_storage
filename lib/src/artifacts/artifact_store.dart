/// The artifact-storage port and its in-memory / local-file backends
/// (v8, STO-V8-000).
///
/// [ArtifactStore] is the **separate** port for large raw payloads (HTML
/// dumps, screenshots, PDFs) that do not belong in the descriptor-wire
/// document store: it stores opaque bytes under a string key with an optional
/// content type, and lists / deletes by key prefix. The document store
/// ([ZfaStoreAdapter]) and the artifact store are deliberately distinct
/// boundaries.
///
/// Every fallible method takes the caller's [ZfaContext] as its trailing
/// `context` argument and answers a typed [Result] instead of throwing.
///
/// Two deterministic backends ship:
/// - [InMemoryArtifactStore] — a `Map`-backed test double;
/// - [LocalFileArtifactStore] — a disk backend whose writes commit atomically
///   (temp file + rename) and which honours a [WriteFaultInjector], so a crash
///   before the rename leaves no partial artifact.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:zuraffa_core/zuraffa_core.dart';

import '../persistence/fault_injection.dart';

/// A port for large raw payloads, keyed by a string key.
abstract interface class ArtifactStore {
  /// Stable port identifier.
  String get id;

  /// Stores [bytes] under [key], with an optional [contentType].
  Future<Result<void, AppFailure>> put(
    String key,
    Uint8List bytes, {
    String? contentType,
    required ZfaContext context,
  });

  /// The bytes stored under [key]; `Ok(null)` when absent.
  Future<Result<Uint8List?, AppFailure>> get(
    String key, {
    required ZfaContext context,
  });

  /// The content type stored under [key], or `null` when absent or unset.
  Future<Result<String?, AppFailure>> contentType(
    String key, {
    required ZfaContext context,
  });

  /// Whether an artifact is stored under [key].
  Future<Result<bool, AppFailure>> exists(
    String key, {
    required ZfaContext context,
  });

  /// Deletes the artifact under [key]. A missing key is a no-op.
  Future<Result<void, AppFailure>> delete(
    String key, {
    required ZfaContext context,
  });

  /// Every key whose name starts with [prefix], sorted.
  Future<Result<List<String>, AppFailure>> list({
    String? prefix,
    required ZfaContext context,
  });
}

/// An in-memory [ArtifactStore] — the deterministic test double.
class InMemoryArtifactStore implements ArtifactStore {
  /// Creates an empty in-memory artifact store.
  InMemoryArtifactStore();

  final Map<String, _Artifact> _data = <String, _Artifact>{};

  @override
  String get id => 'in-memory-artifact-store';

  @override
  Future<Result<void, AppFailure>> put(
    String key,
    Uint8List bytes, {
    String? contentType,
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<void, AppFailure>.err(abort);
    _data[key] = _Artifact(
      bytes: Uint8List.fromList(bytes),
      contentType: contentType,
    );
    return const Ok<void, AppFailure>(null);
  }

  @override
  Future<Result<Uint8List?, AppFailure>> get(
    String key, {
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<Uint8List?, AppFailure>.err(abort);
    final artifact = _data[key];
    return Ok<Uint8List?, AppFailure>(
      artifact == null ? null : Uint8List.fromList(artifact.bytes),
    );
  }

  @override
  Future<Result<String?, AppFailure>> contentType(
    String key, {
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<String?, AppFailure>.err(abort);
    return Ok<String?, AppFailure>(_data[key]?.contentType);
  }

  @override
  Future<Result<bool, AppFailure>> exists(
    String key, {
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<bool, AppFailure>.err(abort);
    return Ok<bool, AppFailure>(_data.containsKey(key));
  }

  @override
  Future<Result<void, AppFailure>> delete(
    String key, {
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<void, AppFailure>.err(abort);
    _data.remove(key);
    return const Ok<void, AppFailure>(null);
  }

  @override
  Future<Result<List<String>, AppFailure>> list({
    String? prefix,
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<List<String>, AppFailure>.err(abort);
    final keys =
        _data.keys.where((k) => prefix == null || k.startsWith(prefix)).toList()
          ..sort();
    return Ok<List<String>, AppFailure>(keys);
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
      // ignore: prefer_initializing_formals -- a named parameter cannot be private.
      _fault = fault;

  final Directory _root;
  final WriteFaultInjector? _fault;

  @override
  String get id => 'local-file-artifact-store';

  File _fileFor(String key) =>
      File('${_root.path}/${Uri.encodeComponent(key)}.artifact');

  File _contentTypeFileFor(String key) =>
      File('${_fileFor(key).path}.content-type');

  @override
  Future<Result<void, AppFailure>> put(
    String key,
    Uint8List bytes, {
    String? contentType,
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<void, AppFailure>.err(abort);
    try {
      _fault?.beforeWrite(ArtifactStore);
      final file = _fileFor(key);
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      // Atomic commit: the rename is the single step that makes the bytes live.
      await tmp.rename(file.path);
      // Persist the content type alongside the bytes in a sibling sidecar so
      // the stored value is retrievable (the port's contract implies it).
      final contentTypeFile = _contentTypeFileFor(key);
      if (contentType == null) {
        if (await contentTypeFile.exists()) await contentTypeFile.delete();
      } else {
        final contentTypeTmp = File('${contentTypeFile.path}.tmp');
        await contentTypeTmp.writeAsString(contentType, flush: true);
        await contentTypeTmp.rename(contentTypeFile.path);
      }
      _fault?.afterCommit(ArtifactStore);
      return const Ok<void, AppFailure>(null);
    } on SimulatedCrash {
      rethrow;
    } on Object catch (error, stackTrace) {
      return Result<void, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
  }

  @override
  Future<Result<Uint8List?, AppFailure>> get(
    String key, {
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<Uint8List?, AppFailure>.err(abort);
    try {
      final file = _fileFor(key);
      if (!await file.exists()) return const Ok<Uint8List?, AppFailure>(null);
      return Ok<Uint8List?, AppFailure>(await file.readAsBytes());
    } on Object catch (error, stackTrace) {
      return Result<Uint8List?, AppFailure>.err(
        AppFailure.from(error, stackTrace),
      );
    }
  }

  @override
  Future<Result<String?, AppFailure>> contentType(
    String key, {
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<String?, AppFailure>.err(abort);
    try {
      final file = _contentTypeFileFor(key);
      if (!await file.exists()) return const Ok<String?, AppFailure>(null);
      return Ok<String?, AppFailure>(await file.readAsString());
    } on Object catch (error, stackTrace) {
      return Result<String?, AppFailure>.err(
        AppFailure.from(error, stackTrace),
      );
    }
  }

  @override
  Future<Result<bool, AppFailure>> exists(
    String key, {
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<bool, AppFailure>.err(abort);
    return Ok<bool, AppFailure>(await _fileFor(key).exists());
  }

  @override
  Future<Result<void, AppFailure>> delete(
    String key, {
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<void, AppFailure>.err(abort);
    try {
      final file = _fileFor(key);
      if (await file.exists()) await file.delete();
      final contentTypeFile = _contentTypeFileFor(key);
      if (await contentTypeFile.exists()) await contentTypeFile.delete();
      return const Ok<void, AppFailure>(null);
    } on Object catch (error, stackTrace) {
      return Result<void, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
  }

  @override
  Future<Result<List<String>, AppFailure>> list({
    String? prefix,
    required ZfaContext context,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<List<String>, AppFailure>.err(abort);
    try {
      if (!await _root.exists()) {
        return const Ok<List<String>, AppFailure>(<String>[]);
      }
      final keys = <String>[];
      await for (final entity in _root.list()) {
        if (entity is! File || !entity.path.endsWith('.artifact')) continue;
        final name = entity.uri.pathSegments.last;
        // Strip only the trailing `.artifact` suffix — a key that itself
        // contains `.artifact` (e.g. `foo.artifactbar`) must survive the
        // round-trip.
        final key = Uri.decodeComponent(
          name.substring(0, name.length - '.artifact'.length),
        );
        if (prefix == null || key.startsWith(prefix)) keys.add(key);
      }
      keys.sort();
      return Ok<List<String>, AppFailure>(keys);
    } on Object catch (error, stackTrace) {
      return Result<List<String>, AppFailure>.err(
        AppFailure.from(error, stackTrace),
      );
    }
  }
}

/// One stored artifact: its bytes plus an optional content type.
final class _Artifact {
  _Artifact({required this.bytes, this.contentType});

  final Uint8List bytes;
  final String? contentType;
}
