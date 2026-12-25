part of '../media_cache_provider.dart';

// The cache index model: one asset row, the decoded index, and the outcome of
// one disk load already healed and bounded.

/// One asset row of the index.
final class _CacheEntry {
  _CacheEntry({
    required this.uri,
    required this.file,
    required this.byteLength,
    required this.fetchedAt,
    required this.lastUsed,
    this.contentType,
  });

  /// The asset address, as `Uri.toString()`.
  final String uri;

  /// The asset file name under the cache directory.
  final String file;

  /// The content size, in bytes.
  final int byteLength;

  /// When the asset was fetched.
  final DateTime fetchedAt;

  /// The LRU stamp: higher is more recently used. Persisted with the index, so
  /// a restart resumes the same order.
  int lastUsed;

  /// The media type the source reported, when it did.
  final String? contentType;
}

/// The decoded index file.
final class _IndexData {
  const _IndexData({
    required this.entries,
    required this.tick,
    required this.nextId,
  });

  final List<_CacheEntry> entries;
  final int tick;
  final int nextId;
}

/// The outcome of one load, already healed and bounded.
final class _LoadedDisk {
  const _LoadedDisk({
    required this.entries,
    required this.usedBytes,
    required this.tick,
    required this.nextId,
  });

  final List<_CacheEntry> entries;
  final int usedBytes;
  final int tick;
  final int nextId;
}
