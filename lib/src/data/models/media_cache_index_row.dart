import 'package:zorphy_annotation/zorphy_annotation.dart';

part 'media_cache_index_row.zorphy.dart';

/// The persisted wire row of one media-cache index entry.
///
/// The field names ARE the index file's keys, so the generated strict wire
/// codec reads and writes the format the index always had; the runtime entry
/// keeps its `DateTime` and only crosses the codec at the disk boundary.
///
/// This file is intentionally not exported from the package barrel: the row is
/// an implementation detail of the media cache index.
@ZorphyValue()
abstract class $MediaCacheIndexRow {
  String get uri;

  String get file;

  int get bytes;

  int get fetchedAt;

  int get lastUsed;

  String? get contentType;
}
