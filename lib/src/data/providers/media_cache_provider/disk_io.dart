part of '../media_cache_provider.dart';

// On-disk primitives for the cache: the index load/heal/bound, the atomic
// asset+index commit, the owned-file wipe, and the index JSON parse/encode.
// Runs on the compute pool; shares the root library's imports and constants.

/// Loads, heals and bounds the on-disk index; runs in the compute pool.
_LoadedDisk _loadDisk(_LoadInput input) {
  final dir = Directory(input.root);
  if (!dir.existsSync()) {
    return const _LoadedDisk(
      entries: <_CacheEntry>[],
      usedBytes: 0,
      tick: 0,
      nextId: 0,
    );
  }

  final indexFile = File('${input.root}/index.json');
  String? source;
  if (indexFile.existsSync()) {
    try {
      source = indexFile.readAsStringSync();
    } on Object {
      // An unreadable index is a corrupt one: discarded below.
      source = null;
    }
  }
  final index = source == null ? null : _parseIndex(source);

  final entries = <_CacheEntry>[];
  var tick = 0;
  var nextId = 0;
  if (index != null) {
    tick = index.tick;
    nextId = index.nextId;
    for (final entry in index.entries) {
      final file = File('${input.root}/${entry.file}');
      if (!file.existsSync() || file.lengthSync() != entry.byteLength) continue;
      entries.add(entry);
    }
  }

  var used = entries.fold<int>(0, (sum, entry) => sum + entry.byteLength);
  while (entries.isNotEmpty &&
      (entries.length > input.maxEntries || used > input.maxBytes)) {
    var victim = 0;
    for (var index = 1; index < entries.length; index++) {
      if (entries[index].lastUsed < entries[victim].lastUsed) victim = index;
    }
    used -= entries.removeAt(victim).byteLength;
  }

  final kept = entries.map((entry) => entry.file).toSet();
  // A stale id must never name a live file: the next entry starts past every
  // kept one even when the index's own counter lagged behind.
  var maxFileId = -1;
  for (final file in kept) {
    final id = int.tryParse(file.split('.').first);
    if (id != null && id > maxFileId) maxFileId = id;
  }
  if (nextId <= maxFileId) nextId = maxFileId + 1;
  for (final entity in dir.listSync()) {
    if (entity is! File) continue;
    final name = entity.uri.pathSegments.last;
    if (!_assetFilePattern.hasMatch(name) || kept.contains(name)) continue;
    entity.deleteSync();
  }

  final tmp = File('${input.root}/index.json.tmp');
  tmp.writeAsStringSync(_encodeIndex(entries, tick, nextId), flush: true);
  tmp.renameSync('${input.root}/index.json');

  return _LoadedDisk(
    entries: entries,
    usedBytes: used,
    tick: tick,
    nextId: nextId,
  );
}

/// Writes one asset, deletes the evicted files and commits the index; runs in
/// the compute pool.
void _writeDisk(_WriteInput input) {
  final asset = input.asset;
  if (asset != null) {
    Directory(input.root).createSync(recursive: true);
    final target = File('${input.root}/${asset.file}');
    final tmp = File('${target.path}.tmp');
    tmp.writeAsBytesSync(asset.bytes, flush: true);
    tmp.renameSync(target.path);
  }
  for (final name in input.deleteFiles) {
    try {
      File('${input.root}/$name').deleteSync();
    } on FileSystemException {
      // Already gone (or undeletable): the index is authoritative and no
      // longer names it, so the next load reaps it as an orphan.
    }
  }
  final indexTmp = File('${input.root}/index.json.tmp');
  indexTmp.writeAsStringSync(input.indexJson, flush: true);
  indexTmp.renameSync('${input.root}/index.json');
}

/// Removes every file the cache owns under [root], keeping foreign files.
void _wipeDisk(String root) {
  final dir = Directory(root);
  if (!dir.existsSync()) return;
  for (final entity in dir.listSync()) {
    if (entity is! File) continue;
    if (_ownedFilePattern.hasMatch(entity.uri.pathSegments.last)) {
      entity.deleteSync();
    }
  }
}

/// Parses the index, answering `null` for anything malformed.
_IndexData? _parseIndex(String source) {
  try {
    final decoded = jsonDecode(source) as Map<String, Object?>;
    if (decoded['v'] != _indexVersion) return null;
    final entries = <_CacheEntry>[];
    final uris = <String>{};
    for (final raw in decoded['entries'] as List<Object?>) {
      final map = raw as Map<String, Object?>;
      // The file name is a path the cache later deletes: a row naming anything
      // but an owned asset file is corrupt, and a corrupt index is discarded.
      final file = map['file'] as String;
      if (!_assetFilePattern.hasMatch(file)) continue;
      // Tolerant mode still type-checks every known field; it only skips the
      // unknown-key check, so a forward-compatible key from a newer writer
      // does not discard the whole index (and reap every asset as an orphan).
      final row = MediaCacheIndexRow.fromWire(map).getOrThrow();
      final entry = _CacheEntry(
        uri: row.uri,
        file: file,
        byteLength: row.bytes,
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(
          row.fetchedAt,
          isUtc: true,
        ),
        lastUsed: row.lastUsed,
        contentType: row.contentType,
      );
      // One row per uri: a duplicate would double-count usedBytes and shadow
      // the entry the index actually means.
      if (!uris.add(entry.uri)) continue;
      entries.add(entry);
    }
    return _IndexData(
      entries: entries,
      tick: decoded['tick'] as int,
      nextId: decoded['nextId'] as int,
    );
  } on Object {
    return null;
  }
}

/// Encodes the index.
String _encodeIndex(List<_CacheEntry> entries, int tick, int nextId) =>
    jsonEncode(<String, Object?>{
      'v': _indexVersion,
      'tick': tick,
      'nextId': nextId,
      'entries': <Object?>[
        for (final entry in entries)
          MediaCacheIndexRow.fromTrusted(
            uri: entry.uri,
            file: entry.file,
            bytes: entry.byteLength,
            fetchedAt: entry.fetchedAt.millisecondsSinceEpoch,
            lastUsed: entry.lastUsed,
            contentType: entry.contentType,
          ).toWire(),
      ],
    });
