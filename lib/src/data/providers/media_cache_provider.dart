/// Disk-bounded LRU media cache backed by the local filesystem (issue #16).
///
/// [ZfaMediaCacheProvider] is this package's provider for the kernel's
/// [ZfaMediaCacheService] seam (zuraffa_core#349): a cache for media assets
/// (product images, audio, attachments) that owns two bounds at once —
/// [maxBytes] of content on disk and [maxEntries] rows — and evicts the least
/// recently used entry when a write would cross either one.
///
/// The disk layout is one directory the provider owns:
///
/// ```
/// <directory>/index.json     the LRU index (uri -> file, size, times)
/// <directory>/<id>.bin       one asset per entry, atomically committed
/// ```
///
/// - **Durability** — an entry is written to a sibling `.tmp` file and renamed
///   into place, and the index is rewritten the same way, so a crash never
///   leaves a half-written asset or index. The index is authoritative: a file
///   it does not name is an orphan and is reaped on the next load, and a row
///   whose file is missing or drifted is dropped.
/// - **Recovery** — a corrupt index is discarded and rebuilt from an empty
///   state (the cache is disposable by definition), never surfaced as an
///   error.
/// - **Off-main-isolate I/O** — every disk step (index read/write, asset
///   read/write, orphan sweep) runs through the injected [ZfaComputePool]
///   (`InlineComputePool` by default, a background isolate pool in
///   production), so a large media read never blocks the UI isolate.
/// - **Typed answers** — every operation answers a `Result`, never a raw
///   exception, and observes the `ZfaContext` it is given at the checkpoints
///   the contract names.
///
/// Operations are serialized: one cache instance processes one operation at a
/// time, which keeps the index, the bounds and the LRU order consistent under
/// concurrent callers. The directory is assumed to have a single owner.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';

import '../models/media_cache_index_row.dart';

part 'media_cache_provider/models.dart';
part 'media_cache_provider/disk_io.dart';

/// The index format version this provider reads and writes.
const int _indexVersion = 1;

/// The names the cache owns as asset files: `<id>.bin` and its write temp.
final RegExp _assetFilePattern = RegExp(r'^\d+\.bin(\.tmp)?$');

/// The names [ZfaMediaCacheProvider.clear] removes: the index and its temp
/// plus every asset file.
final RegExp _ownedFilePattern = RegExp(r'^(index\.json|\d+\.bin)(\.tmp)?$');

/// The input of one index load: the directory plus the bounds to apply.
typedef _LoadInput = ({String root, int maxBytes, int maxEntries});

/// The input of one disk write: the optional asset, the files to delete and
/// the index to commit.
typedef _WriteInput = ({
  String root,
  ({String file, List<int> bytes})? asset,
  List<String> deleteFiles,
  String indexJson,
});

/// A disk-bounded LRU [ZfaMediaCacheService] over one local directory.
final class ZfaMediaCacheProvider implements ZfaMediaCacheService {
  /// Creates the provider rooted at [directory].
  ///
  /// [maxBytes] and [maxEntries] are the two bounds; [ttl] is the freshness
  /// window applied to every entry (`null` = entries never expire by time).
  /// [computePool] executes every disk step, and [clock] is the injected time
  /// source (TTL and `fetchedAt` are evaluated against it, so tests advance
  /// time virtually).
  ZfaMediaCacheProvider({
    required String directory,
    required this.maxBytes,
    required this.maxEntries,
    this.ttl,
    ZfaComputePool computePool = const InlineComputePool(),
    DateTime Function()? clock,
  }) : _root = directory,
       _pool = computePool,
       _clock = clock ?? (() => DateTime.now().toUtc()) {
    if (maxBytes < 0 || maxEntries < 0) {
      throw ArgumentError('maxBytes and maxEntries must be non-negative');
    }
  }

  @override
  final int maxBytes;

  @override
  final int maxEntries;

  @override
  final Duration? ttl;

  final String _root;
  final ZfaComputePool _pool;
  final DateTime Function() _clock;
  final Map<String, _CacheEntry> _entries = <String, _CacheEntry>{};
  int _usedBytes = 0;
  int _tick = 0;
  int _nextId = 0;
  bool _loaded = false;
  Future<void> _tail = Future<void>.value();

  @override
  int get usedBytes => _usedBytes;

  @override
  int get entryCount => _entries.length;

  /// Loads the on-disk index into memory (idempotent).
  ///
  /// Every operation loads lazily, so calling this is optional: it exists so an
  /// owner can make [usedBytes] / [entryCount] accurate before the first
  /// operation. Answers a typed failure when the index cannot be read or
  /// healed.
  Future<Result<void, AppFailure>> open() => _synchronized(_load);

  Future<Result<void, AppFailure>> _load() async {
    if (_loaded) return const Ok<void, AppFailure>(null);
    final loaded = await _offload<_LoadInput, _LoadedDisk>((
      root: _root,
      maxBytes: maxBytes,
      maxEntries: maxEntries,
    ), (input) => _guard(() => _loadDisk(input)));
    switch (loaded) {
      case Ok(:final value):
        _entries
          ..clear()
          ..addEntries(
            value.entries.map((entry) => MapEntry(entry.uri, entry)),
          );
        _usedBytes = value.usedBytes;
        _tick = value.tick;
        _nextId = value.nextId;
        _loaded = true;
        return const Ok<void, AppFailure>(null);
      case Err(:final failure):
        return Err<void, AppFailure>(failure);
    }
  }

  @override
  Future<Result<CachedAsset, AppFailure>> getOrFetch(
    Uri uri, {
    required Future<Result<List<int>, AppFailure>> Function() fetch,
    String? contentType,
    ZfaContext? context,
  }) {
    return _synchronized(() async {
      final loaded = await _load();
      if (loaded case Err(:final failure)) {
        return Err<CachedAsset, AppFailure>(failure);
      }

      final key = uri.toString();
      final entry = _entries[key];
      if (entry != null && !_isExpired(entry)) {
        final read = await _offload<String, List<int>?>(
          '$_root/${entry.file}',
          (path) => _guard(() {
            final file = File(path);
            return file.existsSync() ? file.readAsBytesSync() : null;
          }),
        );
        switch (read) {
          case Err(:final failure):
            return Err<CachedAsset, AppFailure>(failure);
          case Ok(:final value):
            if (value != null) {
              entry.lastUsed = ++_tick;
              return Ok<CachedAsset, AppFailure>(
                _assetOf(entry, value, fromCache: true),
              );
            }
            // The file vanished under the index: forget the row and refetch.
            _entries.remove(key);
            _usedBytes -= entry.byteLength;
        }
      }

      final beforeFetch = context?.abortFailure;
      if (beforeFetch != null) {
        return Err<CachedAsset, AppFailure>(beforeFetch);
      }

      final fetched = await _callFetch(fetch);
      switch (fetched) {
        case Err(:final failure):
          return Err<CachedAsset, AppFailure>(failure);
        case Ok(:final value):
          final afterFetch = context?.abortFailure;
          if (afterFetch != null) {
            return Err<CachedAsset, AppFailure>(afterFetch);
          }
          return _store(uri, value, contentType);
      }
    });
  }

  @override
  Future<Result<int, AppFailure>> prefetch(
    Iterable<Uri> uris, {
    required Future<Result<List<int>, AppFailure>> Function(Uri uri) fetch,
    ZfaContext? context,
  }) {
    return _synchronized(() async {
      final loaded = await _load();
      if (loaded case Err(:final failure)) {
        return Err<int, AppFailure>(failure);
      }
      var stored = 0;
      for (final uri in uris) {
        final entry = _entries[uri.toString()];
        if (entry != null && !_isExpired(entry)) continue;
        final abort = context?.abortFailure;
        if (abort != null) return Err<int, AppFailure>(abort);
        final fetched = await _callFetch(() => fetch(uri));
        switch (fetched) {
          case Err(:final failure):
            return Err<int, AppFailure>(failure);
          case Ok(:final value):
            final written = await _store(uri, value, null);
            if (written case Err(:final failure)) {
              return Err<int, AppFailure>(failure);
            }
            // _store also answers Ok without storing (an asset over maxBytes,
            // or one evicted at once): only a landed entry counts.
            if (_entries.containsKey(uri.toString())) stored++;
        }
      }
      return Ok<int, AppFailure>(stored);
    });
  }

  @override
  Future<Result<int, AppFailure>> evictExpired({ZfaContext? context}) {
    return _synchronized(() async {
      final loaded = await _load();
      if (loaded case Err(:final failure)) {
        return Err<int, AppFailure>(failure);
      }
      final abort = context?.abortFailure;
      if (abort != null) return Err<int, AppFailure>(abort);
      final window = ttl;
      if (window == null) return const Ok<int, AppFailure>(0);

      final now = _clock();
      final kept = <String, _CacheEntry>{};
      final expired = <_CacheEntry>[];
      for (final entry in _entries.values) {
        if (now.difference(entry.fetchedAt) > window) {
          expired.add(entry);
        } else {
          kept[entry.uri] = entry;
        }
      }
      if (expired.isEmpty) return const Ok<int, AppFailure>(0);

      final write = await _writeIndex(
        deleteFiles: <String>[for (final entry in expired) entry.file],
        indexJson: _encodeIndex(kept.values.toList(), _tick, _nextId),
      );
      if (write case Err(:final failure)) {
        return Err<int, AppFailure>(failure);
      }
      _entries
        ..clear()
        ..addEntries(kept.entries);
      _usedBytes = kept.values.fold<int>(
        0,
        (sum, entry) => sum + entry.byteLength,
      );
      return Ok<int, AppFailure>(expired.length);
    });
  }

  @override
  Future<Result<void, AppFailure>> clear({ZfaContext? context}) {
    return _synchronized(() async {
      final loaded = await _load();
      if (loaded case Err(:final failure)) {
        return Err<void, AppFailure>(failure);
      }
      final abort = context?.abortFailure;
      if (abort != null) return Err<void, AppFailure>(abort);
      final wiped = await _offload<String, void>(
        _root,
        (root) => _guard(() => _wipeDisk(root)),
      );
      if (wiped case Err(:final failure)) {
        return Err<void, AppFailure>(failure);
      }
      _entries.clear();
      _usedBytes = 0;
      _tick = 0;
      _nextId = 0;
      return const Ok<void, AppFailure>(null);
    });
  }

  /// Stores [bytes] for [uri] within the bounds, evicting the LRU entries the
  /// write pushes out, and answers the asset.
  ///
  /// An asset larger than [maxBytes] can never fit, so it is answered but not
  /// stored. The in-memory index is committed only after the disk write
  /// succeeded, so memory never names an entry disk refused.
  Future<Result<CachedAsset, AppFailure>> _store(
    Uri uri,
    List<int> bytes,
    String? contentType,
  ) async {
    final key = uri.toString();
    final now = _clock();
    if (bytes.length > maxBytes) {
      return Ok<CachedAsset, AppFailure>(
        CachedAsset(
          uri: uri,
          bytes: bytes,
          fetchedAt: now,
          contentType: contentType,
          fromCache: false,
        ),
      );
    }

    final existing = _entries[key];
    final tick = _tick + 1;
    final entry = _CacheEntry(
      uri: key,
      file: existing?.file ?? '$_nextId.bin',
      byteLength: bytes.length,
      fetchedAt: now,
      lastUsed: tick,
      contentType: contentType,
    );

    final planned = <String, _CacheEntry>{..._entries, key: entry};
    var plannedUsed = _usedBytes - (existing?.byteLength ?? 0) + bytes.length;
    final deleted = <String>[];
    while (planned.isNotEmpty &&
        (planned.length > maxEntries || plannedUsed > maxBytes)) {
      var victimKey = planned.keys.first;
      for (final candidate in planned.entries) {
        if (candidate.value.lastUsed < planned[victimKey]!.lastUsed) {
          victimKey = candidate.key;
        }
      }
      final victim = planned.remove(victimKey)!;
      plannedUsed -= victim.byteLength;
      deleted.add(victim.file);
    }
    // A fresh id is spent only when the new entry survived the eviction.
    final nextId = existing == null && planned.containsKey(key)
        ? _nextId + 1
        : _nextId;

    final write = await _offload<_WriteInput, void>((
      root: _root,
      asset: (file: entry.file, bytes: bytes),
      deleteFiles: deleted,
      indexJson: _encodeIndex(planned.values.toList(), tick, nextId),
    ), (input) => _guard(() => _writeDisk(input)));
    if (write case Err(:final failure)) {
      return Err<CachedAsset, AppFailure>(failure);
    }

    _entries
      ..clear()
      ..addEntries(
        planned.entries.map((entry) => MapEntry(entry.key, entry.value)),
      );
    _usedBytes = plannedUsed;
    _tick = tick;
    _nextId = nextId;
    return Ok<CachedAsset, AppFailure>(
      _assetOf(entry, bytes, fromCache: false),
    );
  }

  /// Deletes [deleteFiles] and commits [indexJson], without writing an asset.
  Future<Result<void, AppFailure>> _writeIndex({
    required List<String> deleteFiles,
    required String indexJson,
  }) {
    return _offload<_WriteInput, void>((
      root: _root,
      asset: null,
      deleteFiles: deleteFiles,
      indexJson: indexJson,
    ), (input) => _guard(() => _writeDisk(input)));
  }

  bool _isExpired(_CacheEntry entry) {
    final window = ttl;
    if (window == null) return false;
    return _clock().difference(entry.fetchedAt) > window;
  }

  CachedAsset _assetOf(
    _CacheEntry entry,
    List<int> bytes, {
    required bool fromCache,
  }) {
    final window = ttl;
    return CachedAsset(
      uri: Uri.parse(entry.uri),
      bytes: bytes,
      fetchedAt: entry.fetchedAt,
      contentType: entry.contentType,
      expiresAt: window == null ? null : entry.fetchedAt.add(window),
      fromCache: fromCache,
    );
  }

  /// Calls [fetch], normalizing a thrown error into a typed failure.
  Future<Result<List<int>, AppFailure>> _callFetch(
    Future<Result<List<int>, AppFailure>> Function() fetch,
  ) async {
    try {
      return await fetch();
    } on Object catch (error, stackTrace) {
      return Err<List<int>, AppFailure>(_failure(error, stackTrace));
    }
  }

  /// Runs [work] on the compute pool and flattens the two failure layers it
  /// returns: the pool can fail before the work runs, and the work answers its
  /// own typed failure.
  Future<Result<O, AppFailure>> _offload<I, O>(
    I input,
    Result<O, AppFailure> Function(I input) work,
  ) async {
    final outer = await _pool.run<I, Result<O, AppFailure>>(input, work);
    return outer.fold(
      (inner) => inner,
      (failure) => Err<O, AppFailure>(failure),
    );
  }

  /// Runs [action] after every earlier operation settled (serialized access).
  Future<T> _synchronized<T>(Future<T> Function() action) {
    final previous = _tail;
    final next = previous.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }
}

/// Normalizes a thrown error into a typed failure.
AppFailure _failure(Object error, StackTrace stackTrace) {
  if (error is AppFailure) return error;
  if (error is FileSystemException) {
    return AppFailure.storage(message: '$error', code: 'storage.media_cache');
  }
  return AppFailure.from(error, stackTrace);
}

/// Runs [body] and folds a thrown error into a typed failure.
Result<O, AppFailure> _guard<O>(O Function() body) {
  try {
    return Ok<O, AppFailure>(body());
  } on Object catch (error, stackTrace) {
    return Err<O, AppFailure>(_failure(error, stackTrace));
  }
}
