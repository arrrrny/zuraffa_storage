// Tests for the disk-bounded LRU media cache provider (issue #16,
// arrrrny/zuraffa_core#349).
//
// These pin the ZfaMediaCacheService contract on the local-filesystem
// provider:
//  - getOrFetch serves a fresh hit without fetching, fetches on a miss
//    (absent or expired) and answers fromCache: false, propagating a typed
//    fetch failure and storing nothing;
//  - maxBytes / maxEntries are both enforced by evicting the least recently
//    used entry, and a hit refreshes recency;
//  - prefetch warms only the uncached uris, stops on the first failure and
//    keeps what it already stored;
//  - evictExpired reclaims exactly the entries past their TTL (none without
//    a TTL), and clear wipes the cache idempotently;
//  - the index survives a restart, and a corrupt / drifted one is healed;
//  - every disk step runs through the injected ZfaComputePool.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

/// A controllable clock for TTL assertions.
final class _Clock {
  _Clock([DateTime? start]) : _now = start ?? DateTime.utc(2026, 1, 1);
  DateTime _now;
  DateTime now() => _now;
  void advance(Duration d) => _now = _now.add(d);
}

/// A compute pool that records every input it is asked to run and then
/// delegates to the synchronous in-process provider.
final class _RecordingPool implements ZfaComputePool {
  final List<Object?> inputs = <Object?>[];
  final ZfaComputePool _delegate = const InlineComputePool();

  @override
  Future<Result<O, AppFailure>> run<I, O>(
    I input,
    O Function(I) work, {
    ZfaContext? context,
  }) {
    inputs.add(input);
    return _delegate.run<I, O>(input, work, context: context);
  }
}

/// A compute pool that cannot run anything: every offload answers a typed
/// timeout, which the cache must propagate.
final class _FailingPool implements ZfaComputePool {
  const _FailingPool();

  @override
  Future<Result<O, AppFailure>> run<I, O>(
    I input,
    O Function(I) work, {
    ZfaContext? context,
  }) async {
    return Err<O, AppFailure>(
      AppFailure.timeout(message: 'compute pool unavailable'),
    );
  }
}

/// The `*.bin` file names in [dir], sorted.
List<String> _binFiles(Directory dir) {
  if (!dir.existsSync()) return <String>[];
  return dir
      .listSync()
      .whereType<File>()
      .map((file) => file.uri.pathSegments.last)
      .where((name) => name.endsWith('.bin'))
      .toList()
    ..sort();
}

File _indexFile(Directory dir) => File('${dir.path}/index.json');

Future<ZfaMediaCacheProvider> _openProvider(
  Directory dir, {
  int maxBytes = 1024,
  int maxEntries = 8,
  Duration? ttl,
  ZfaComputePool computePool = const InlineComputePool(),
  DateTime Function()? clock,
}) async {
  final provider = ZfaMediaCacheProvider(
    directory: dir.path,
    maxBytes: maxBytes,
    maxEntries: maxEntries,
    ttl: ttl,
    computePool: computePool,
    clock: clock,
  );
  final opened = await provider.open();
  expect(opened.isOk, isTrue, reason: 'open failed: ${opened.errorOrNull}');
  return provider;
}

Future<Result<List<int>, AppFailure>> _bytes(List<int> value) async =>
    Ok<List<int>, AppFailure>(value);

/// A fetch that fails the test when it is called at all.
Future<Result<List<int>, AppFailure>> _mustNotFetch() async =>
    fail('fetch must not be called');

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zfa_media_cache_');
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  final uri = Uri.parse('https://cdn.example.com/products/a.png');
  final other = Uri.parse('https://cdn.example.com/products/b.png');

  group('configuration', () {
    test('exposes the configured bounds and starts empty', () async {
      final provider = await _openProvider(
        dir,
        maxBytes: 2048,
        maxEntries: 4,
        ttl: const Duration(minutes: 5),
      );
      expect(provider.maxBytes, 2048);
      expect(provider.maxEntries, 4);
      expect(provider.ttl, const Duration(minutes: 5));
      expect(provider.usedBytes, 0);
      expect(provider.entryCount, 0);
    });

    test('rejects a negative maxBytes', () {
      expect(
        () => ZfaMediaCacheProvider(
          directory: dir.path,
          maxBytes: -1,
          maxEntries: 1,
        ),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            'message',
            'maxBytes and maxEntries must be non-negative',
          ),
        ),
      );
    });

    test('rejects a negative maxEntries', () {
      expect(
        () => ZfaMediaCacheProvider(
          directory: dir.path,
          maxBytes: 1,
          maxEntries: -1,
        ),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            'message',
            'maxBytes and maxEntries must be non-negative',
          ),
        ),
      );
    });
  });

  group('getOrFetch', () {
    test('a miss fetches, stores and answers fromCache: false', () async {
      final clock = _Clock();
      final provider = await _openProvider(dir, clock: clock.now);
      var calls = 0;

      final result = await provider.getOrFetch(
        uri,
        fetch: () async {
          calls++;
          return Ok<List<int>, AppFailure>(<int>[1, 2, 3]);
        },
        contentType: 'image/png',
      );

      expect(calls, 1);
      expect(result.isOk, isTrue);
      final asset = result.valueOrNull!;
      expect(asset.uri, uri);
      expect(asset.bytes, <int>[1, 2, 3]);
      expect(asset.byteLength, 3);
      expect(asset.contentType, 'image/png');
      expect(asset.fromCache, isFalse);
      expect(asset.fetchedAt, clock.now());
      expect(asset.expiresAt, isNull);
      expect(provider.entryCount, 1);
      expect(provider.usedBytes, 3);
      expect(_binFiles(dir), <String>['0.bin']);
      expect(File('${dir.path}/0.bin').readAsBytesSync(), <int>[1, 2, 3]);
    });

    test('a fresh hit answers fromCache: true without fetching', () async {
      final clock = _Clock();
      final provider = await _openProvider(
        dir,
        ttl: const Duration(minutes: 1),
        clock: clock.now,
      );
      await provider.getOrFetch(
        uri,
        fetch: () => _bytes(<int>[7, 8]),
        contentType: 'image/png',
      );
      clock.advance(const Duration(seconds: 30));

      final result = await provider.getOrFetch(uri, fetch: _mustNotFetch);

      expect(result.isOk, isTrue);
      final asset = result.valueOrNull!;
      expect(asset.bytes, <int>[7, 8]);
      expect(asset.fromCache, isTrue);
      expect(asset.contentType, 'image/png');
      expect(asset.fetchedAt, DateTime.utc(2026, 1, 1));
      expect(asset.expiresAt, DateTime.utc(2026, 1, 1, 0, 1));
    });

    test('an entry exactly at its TTL is a hit, past it is a miss', () async {
      final clock = _Clock();
      final provider = await _openProvider(
        dir,
        ttl: const Duration(seconds: 10),
        clock: clock.now,
      );
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1]));

      // Exactly at the TTL: still fresh.
      clock.advance(const Duration(seconds: 10));
      var calls = 0;
      await provider.getOrFetch(
        uri,
        fetch: () async {
          calls++;
          return Ok<List<int>, AppFailure>(<int>[2]);
        },
      );
      expect(calls, 0, reason: 'age == ttl is still fresh');

      // One millisecond past it: a miss that refetches and replaces.
      clock.advance(const Duration(milliseconds: 1));
      final refreshed = await provider.getOrFetch(
        uri,
        fetch: () async {
          calls++;
          return Ok<List<int>, AppFailure>(<int>[2]);
        },
      );
      expect(calls, 1);
      expect(refreshed.valueOrNull!.fromCache, isFalse);
      expect(refreshed.valueOrNull!.bytes, <int>[2]);
      expect(provider.entryCount, 1);
    });

    test('a failing fetch propagates and stores nothing', () async {
      final provider = await _openProvider(dir);
      final failure = AppFailure.notFound(message: 'asset missing');

      final result = await provider.getOrFetch(
        uri,
        fetch: () async => Err<List<int>, AppFailure>(failure),
      );

      expect(result.isErr, isTrue);
      expect(result.errorOrNull, same(failure));
      expect(provider.entryCount, 0);
      expect(provider.usedBytes, 0);
      expect(_binFiles(dir), isEmpty);
    });

    test('a fetch throwing an AppFailure answers that failure', () async {
      final provider = await _openProvider(dir);
      final failure = AppFailure.timeout(message: 'upstream slow');

      final result = await provider.getOrFetch(
        uri,
        fetch: () async => throw failure,
      );

      expect(result.errorOrNull?.message, 'upstream slow');
    });

    test('a fetch throwing a raw error is normalized', () async {
      final provider = await _openProvider(dir);

      final result = await provider.getOrFetch(
        uri,
        fetch: () async => throw StateError('bad payload'),
      );

      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.message, contains('bad payload'));
      expect(provider.entryCount, 0);
    });

    test('a fetch throwing a filesystem error is a storage failure', () async {
      final provider = await _openProvider(dir);

      final result = await provider.getOrFetch(
        uri,
        fetch: () async =>
            throw const FileSystemException('disk on fire', '/media/a.png'),
      );

      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.code, 'storage.media_cache');
      expect(result.errorOrNull!.message, contains('disk on fire'));
    });

    test(
      'a cancelled context before the fetch aborts without fetching',
      () async {
        final provider = await _openProvider(dir);
        final token = CancellationToken()..cancel('stop-now');
        final context = ZfaContext.root(cancellation: token);

        final result = await provider.getOrFetch(
          uri,
          fetch: _mustNotFetch,
          context: context,
        );

        expect(result.isErr, isTrue);
        expect(result.errorOrNull!.message, 'stop-now');
        expect(provider.entryCount, 0);
      },
    );

    test('a context cancelled during the fetch aborts after it', () async {
      final provider = await _openProvider(dir);
      final token = CancellationToken();
      final context = ZfaContext.root(cancellation: token);

      final result = await provider.getOrFetch(
        uri,
        fetch: () async {
          token.cancel('mid-fetch');
          return Ok<List<int>, AppFailure>(<int>[1, 2]);
        },
        context: context,
      );

      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.message, 'mid-fetch');
      expect(provider.entryCount, 0);
      expect(_binFiles(dir), isEmpty);
    });

    test('concurrent reads of one uri fetch exactly once', () async {
      final provider = await _openProvider(dir);
      final gate = Completer<void>();
      var calls = 0;
      Future<Result<List<int>, AppFailure>> fetch() async {
        calls++;
        await gate.future;
        return Ok<List<int>, AppFailure>(<int>[4, 5]);
      }

      final first = provider.getOrFetch(uri, fetch: fetch);
      final second = provider.getOrFetch(uri, fetch: fetch);
      gate.complete();
      final results = await Future.wait(
        <Future<Result<CachedAsset, AppFailure>>>[first, second],
      );

      expect(calls, 1);
      expect(results.every((r) => r.isOk), isTrue);
      expect(results.map((r) => r.valueOrNull!.fromCache), <bool>[false, true]);
    });

    test('an asset larger than maxBytes is served but not stored', () async {
      final provider = await _openProvider(dir, maxBytes: 4);

      final result = await provider.getOrFetch(
        uri,
        fetch: () => _bytes(<int>[1, 2, 3, 4, 5]),
      );

      expect(result.isOk, isTrue);
      expect(result.valueOrNull!.bytes, hasLength(5));
      expect(result.valueOrNull!.fromCache, isFalse);
      expect(provider.entryCount, 0);
      expect(provider.usedBytes, 0);
      expect(_binFiles(dir), isEmpty);
    });

    test('an entry whose file vanished is refetched', () async {
      final provider = await _openProvider(dir);
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1, 2]));
      File('${dir.path}/0.bin').deleteSync();

      var calls = 0;
      final result = await provider.getOrFetch(
        uri,
        fetch: () async {
          calls++;
          return Ok<List<int>, AppFailure>(<int>[3]);
        },
      );

      expect(calls, 1);
      expect(result.valueOrNull!.bytes, <int>[3]);
      expect(provider.entryCount, 1);
      expect(provider.usedBytes, 1);
    });

    test('a disk write failure answers a storage failure', () async {
      // The cache directory is an existing FILE: every write under it fails.
      final notADir = File('${dir.path}/not-a-dir');
      await notADir.writeAsString('x');
      final provider = ZfaMediaCacheProvider(
        directory: notADir.path,
        maxBytes: 16,
        maxEntries: 1,
      );

      final result = await provider.getOrFetch(
        uri,
        fetch: () => _bytes(<int>[1]),
      );

      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.code, 'storage.media_cache');
    });
  });

  group('bounds and LRU', () {
    test(
      'maxEntries evicts the least recently used entry and its file',
      () async {
        final provider = await _openProvider(dir, maxEntries: 2);
        await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1]));
        await provider.getOrFetch(other, fetch: () => _bytes(<int>[2]));
        final third = Uri.parse('https://cdn.example.com/products/c.png');
        await provider.getOrFetch(third, fetch: () => _bytes(<int>[3]));

        expect(provider.entryCount, 2);
        expect(provider.usedBytes, 2);
        expect(_binFiles(dir), <String>['1.bin', '2.bin']);
      },
    );

    test(
      'a hit refreshes recency, so the idle entry is the next victim',
      () async {
        final provider = await _openProvider(dir, maxEntries: 2);
        await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1]));
        await provider.getOrFetch(other, fetch: () => _bytes(<int>[2]));
        // Touch the oldest entry: it is now the most recently used.
        await provider.getOrFetch(uri, fetch: _mustNotFetch);
        final third = Uri.parse('https://cdn.example.com/products/c.png');
        await provider.getOrFetch(third, fetch: () => _bytes(<int>[3]));

        expect(_binFiles(dir), <String>['0.bin', '2.bin']);
      },
    );

    test('maxBytes evicts until the content fits', () async {
      final provider = await _openProvider(dir, maxBytes: 10);
      await provider.getOrFetch(
        uri,
        fetch: () => _bytes(List<int>.filled(6, 1)),
      );
      expect(provider.usedBytes, 6);
      await provider.getOrFetch(
        other,
        fetch: () => _bytes(List<int>.filled(6, 2)),
      );
      expect(provider.entryCount, 1);
      expect(provider.usedBytes, 6);
      expect(_binFiles(dir), <String>['1.bin']);

      final third = Uri.parse('https://cdn.example.com/products/c.png');
      await provider.getOrFetch(
        third,
        fetch: () => _bytes(List<int>.filled(5, 3)),
      );
      expect(provider.entryCount, 1);
      expect(provider.usedBytes, 5);
      expect(_binFiles(dir), <String>['2.bin']);
    });

    test('rewriting one uri keeps one entry and one file', () async {
      final clock = _Clock();
      final provider = await _openProvider(
        dir,
        ttl: const Duration(seconds: 1),
        clock: clock.now,
      );
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1, 2, 3]));
      clock.advance(const Duration(seconds: 2));
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[9]));

      expect(provider.entryCount, 1);
      expect(provider.usedBytes, 1);
      expect(_binFiles(dir), <String>['0.bin']);
      expect(File('${dir.path}/0.bin').readAsBytesSync(), <int>[9]);
    });

    test('maxEntries 0 stores nothing', () async {
      final provider = await _openProvider(dir, maxEntries: 0);

      final result = await provider.getOrFetch(
        uri,
        fetch: () => _bytes(<int>[1]),
      );

      expect(result.isOk, isTrue);
      expect(result.valueOrNull!.fromCache, isFalse);
      expect(provider.entryCount, 0);
      expect(provider.usedBytes, 0);
      expect(_binFiles(dir), isEmpty);
    });

    test('rewriting an entry does not spend a new file id', () async {
      final clock = _Clock();
      final provider = await _openProvider(
        dir,
        ttl: const Duration(seconds: 1),
        clock: clock.now,
      );
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1]));
      clock.advance(const Duration(seconds: 2));
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[2]));

      await provider.getOrFetch(other, fetch: () => _bytes(<int>[3]));

      expect(_binFiles(dir), <String>['0.bin', '1.bin']);
    });

    test('stores into a directory that does not exist yet', () async {
      final nested = Directory('${dir.path}/nested/cache');
      final provider = ZfaMediaCacheProvider(
        directory: nested.path,
        maxBytes: 16,
        maxEntries: 1,
      );

      final result = await provider.getOrFetch(
        uri,
        fetch: () => _bytes(<int>[1]),
      );

      expect(result.isOk, isTrue);
      expect(File('${nested.path}/0.bin').existsSync(), isTrue);
    });
  });

  group('prefetch', () {
    test('fetches only the uncached uris and answers the count', () async {
      final provider = await _openProvider(dir);
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1]));
      final fetched = <Uri>[];

      final result = await provider.prefetch(
        <Uri>[uri, other],
        fetch: (target) async {
          fetched.add(target);
          return Ok<List<int>, AppFailure>(<int>[2, 2]);
        },
      );

      expect(fetched, <Uri>[other]);
      expect(result.valueOrNull, 1);
      expect(provider.entryCount, 2);
      expect(provider.usedBytes, 3);
    });

    test('an expired entry is refetched', () async {
      final clock = _Clock();
      final provider = await _openProvider(
        dir,
        ttl: const Duration(seconds: 1),
        clock: clock.now,
      );
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1]));
      clock.advance(const Duration(seconds: 2));

      final result = await provider.prefetch(<Uri>[
        uri,
      ], fetch: (_) => _bytes(<int>[2, 3]));

      expect(result.valueOrNull, 1);
      expect(provider.usedBytes, 2);
    });

    test('counts only the assets it actually stored', () async {
      final provider = await _openProvider(dir, maxBytes: 4);

      final result = await provider.prefetch(<Uri>[
        uri,
        other,
      ], fetch: (_) => _bytes(<int>[1, 2, 3, 4, 5]));

      expect(result.valueOrNull, 0);
      expect(provider.entryCount, 0);
    });

    test('the first failure stops the pass and keeps earlier assets', () async {
      final provider = await _openProvider(dir);
      final third = Uri.parse('https://cdn.example.com/products/c.png');
      final fetched = <Uri>[];
      final failure = AppFailure.network(message: 'offline');

      final result = await provider.prefetch(
        <Uri>[uri, other, third],
        fetch: (target) async {
          fetched.add(target);
          if (target == other) return Err<List<int>, AppFailure>(failure);
          return Ok<List<int>, AppFailure>(<int>[1]);
        },
      );

      expect(result.errorOrNull, same(failure));
      expect(fetched, <Uri>[uri, other]);
      expect(provider.entryCount, 1);
    });

    test('a cancelled context stops before the next fetch', () async {
      final provider = await _openProvider(dir);
      final token = CancellationToken();
      final context = ZfaContext.root(cancellation: token);
      final fetched = <Uri>[];

      final result = await provider.prefetch(
        <Uri>[uri, other],
        fetch: (target) async {
          fetched.add(target);
          token.cancel('stop-prefetch');
          return Ok<List<int>, AppFailure>(<int>[1]);
        },
        context: context,
      );

      expect(result.errorOrNull!.message, 'stop-prefetch');
      expect(fetched, <Uri>[uri]);
      expect(provider.entryCount, 1);
    });
  });

  group('evictExpired', () {
    test('without a TTL evicts nothing', () async {
      final provider = await _openProvider(dir);
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1]));

      final result = await provider.evictExpired();

      expect(result.valueOrNull, 0);
      expect(provider.entryCount, 1);
    });

    test('evicts exactly the expired entries at the TTL boundary', () async {
      final clock = _Clock();
      final provider = await _openProvider(
        dir,
        ttl: const Duration(seconds: 10),
        clock: clock.now,
      );
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1, 2]));
      clock.advance(const Duration(seconds: 10));

      // Exactly at the TTL: still fresh.
      expect((await provider.evictExpired()).valueOrNull, 0);
      expect(provider.entryCount, 1);

      clock.advance(const Duration(milliseconds: 1));
      final result = await provider.evictExpired();

      expect(result.valueOrNull, 1);
      expect(provider.entryCount, 0);
      expect(provider.usedBytes, 0);
      expect(_binFiles(dir), isEmpty);
    });

    test('an empty cache answers zero', () async {
      final provider = await _openProvider(
        dir,
        ttl: const Duration(seconds: 1),
      );
      final result = await provider.evictExpired();
      expect(result.valueOrNull, 0);
    });

    test('a partial eviction keeps the surviving content accounted', () async {
      final clock = _Clock();
      final provider = await _openProvider(
        dir,
        ttl: const Duration(seconds: 1),
        clock: clock.now,
      );
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1, 2]));
      clock.advance(const Duration(seconds: 1));
      await provider.getOrFetch(other, fetch: () => _bytes(<int>[3]));
      clock.advance(const Duration(seconds: 1));

      // The first entry is past its TTL; the second is exactly at its TTL.
      final result = await provider.evictExpired();

      expect(result.valueOrNull, 1);
      expect(provider.entryCount, 1);
      expect(provider.usedBytes, 1);
    });

    test('a cancelled context aborts and keeps the cache', () async {
      final clock = _Clock();
      final provider = await _openProvider(
        dir,
        ttl: const Duration(seconds: 1),
        clock: clock.now,
      );
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1]));
      clock.advance(const Duration(seconds: 2));
      final token = CancellationToken()..cancel('stop-sweep');

      final result = await provider.evictExpired(
        context: ZfaContext.root(cancellation: token),
      );

      expect(result.errorOrNull!.message, 'stop-sweep');
      expect(provider.entryCount, 1);
    });
  });

  group('clear', () {
    test('removes every entry and file, idempotently', () async {
      final provider = await _openProvider(dir);
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1, 2]));
      await provider.getOrFetch(other, fetch: () => _bytes(<int>[3]));

      final first = await provider.clear();

      expect(first.isOk, isTrue);
      expect(provider.entryCount, 0);
      expect(provider.usedBytes, 0);
      expect(_binFiles(dir), isEmpty);
      expect(_indexFile(dir).existsSync(), isFalse);

      expect((await provider.clear()).isOk, isTrue);
    });

    test('leaves files it does not own', () async {
      final provider = await _openProvider(dir);
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1]));
      File('${dir.path}/keep.txt').writeAsStringSync('mine');
      File('${dir.path}/notes.bin').writeAsStringSync('mine too');

      await provider.clear();

      expect(File('${dir.path}/keep.txt').existsSync(), isTrue);
      expect(File('${dir.path}/notes.bin').existsSync(), isTrue);
    });

    test('a cancelled context aborts and keeps the cache', () async {
      final provider = await _openProvider(dir);
      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1]));
      final token = CancellationToken()..cancel('stop-clear');

      final result = await provider.clear(
        context: ZfaContext.root(cancellation: token),
      );

      expect(result.errorOrNull!.message, 'stop-clear');
      expect(provider.entryCount, 1);
      expect(_binFiles(dir), <String>['0.bin']);
    });
  });

  group('persistence and recovery', () {
    test('a second instance serves the stored entries', () async {
      final first = await _openProvider(dir);
      await first.getOrFetch(
        uri,
        fetch: () => _bytes(<int>[5, 6]),
        contentType: 'image/png',
      );

      final second = await _openProvider(dir);
      final result = await second.getOrFetch(uri, fetch: _mustNotFetch);

      expect(result.valueOrNull!.fromCache, isTrue);
      expect(result.valueOrNull!.bytes, <int>[5, 6]);
      expect(result.valueOrNull!.contentType, 'image/png');
      expect(second.entryCount, 1);
      expect(second.usedBytes, 2);
    });

    test('the persisted LRU order is restored on reopen', () async {
      final first = await _openProvider(dir);
      await first.getOrFetch(uri, fetch: () => _bytes(<int>[1]));
      await first.getOrFetch(other, fetch: () => _bytes(<int>[2]));
      final third = Uri.parse('https://cdn.example.com/products/c.png');
      await first.getOrFetch(third, fetch: () => _bytes(<int>[3]));

      final second = await _openProvider(dir, maxEntries: 2);

      expect(second.entryCount, 2);
      // One 1-byte entry was evicted: the remaining content is accounted.
      expect(second.usedBytes, 2);
      // The oldest entry is the one evicted; its file is gone.
      expect(_binFiles(dir), <String>['1.bin', '2.bin']);
      final refetched = await second.getOrFetch(
        uri,
        fetch: () => _bytes(<int>[9]),
      );
      expect(refetched.valueOrNull!.fromCache, isFalse);
      expect(_binFiles(dir), contains('3.bin'));
    });

    for (final corrupt in <(String, String)>[
      ('garbage', 'not json at all'),
      ('wrong shape', '[1, 2, 3]'),
      ('wrong version', '{"v": 2, "tick": 0, "nextId": 0, "entries": []}'),
      (
        'a malformed entry',
        '{"v": 1, "tick": 0, "nextId": 0, "entries": [{"uri": 5}]}',
      ),
    ]) {
      test(
        'a corrupt index (${corrupt.$1}) is discarded and rebuilt',
        () async {
          _indexFile(dir).writeAsStringSync(corrupt.$2);
          File('${dir.path}/5.bin').writeAsBytesSync(<int>[1]);

          final provider = await _openProvider(dir);

          expect(provider.entryCount, 0);
          expect(provider.usedBytes, 0);
          expect(_binFiles(dir), isEmpty);
          // The index is healed, not left corrupt.
          final healed = jsonDecode(_indexFile(dir).readAsStringSync()) as Map;
          expect(healed['v'], 1);
          expect(healed['entries'], isEmpty);
          // And the cache keeps working.
          await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1, 2]));
          expect(provider.entryCount, 1);
          expect(_binFiles(dir), <String>['0.bin']);
        },
      );
    }

    test('an index row with an unknown key keeps the entry', () async {
      File('${dir.path}/5.bin').writeAsBytesSync(<int>[1, 2, 3]);
      _indexFile(dir).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'v': 1,
          'tick': 1,
          'nextId': 6,
          'entries': <Object?>[
            <String, Object?>{
              'uri': uri.toString(),
              'file': '5.bin',
              'bytes': 3,
              'fetchedAt': 0,
              'lastUsed': 1,
              // A key a newer writer may add: forward compatibility must not
              // discard the index (and reap this entry's asset as an orphan).
              'futureField': 'ignored',
            },
          ],
        }),
      );

      final provider = await _openProvider(dir);

      expect(provider.entryCount, 1);
      expect(provider.usedBytes, 3);
      expect(_binFiles(dir), <String>['5.bin']);
      final cached = await provider.getOrFetch(uri, fetch: _mustNotFetch);
      expect(cached.valueOrNull!.fromCache, isTrue);
      expect(cached.valueOrNull!.bytes, <int>[1, 2, 3]);
    });

    test('an unreadable index file is treated as corrupt', () async {
      // Invalid UTF-8: readAsStringSync throws.
      _indexFile(dir).writeAsBytesSync(<int>[0xFF, 0xFE, 0x00]);

      final provider = await _openProvider(dir);

      expect(provider.entryCount, 0);
      final healed = jsonDecode(_indexFile(dir).readAsStringSync()) as Map;
      expect(healed['entries'], isEmpty);
    });

    test('an index entry whose file is gone is dropped', () async {
      final first = await _openProvider(dir);
      await first.getOrFetch(uri, fetch: () => _bytes(<int>[1, 2]));
      File('${dir.path}/0.bin').deleteSync();

      final second = await _openProvider(dir);

      expect(second.entryCount, 0);
      expect(second.usedBytes, 0);
      var calls = 0;
      await second.getOrFetch(
        uri,
        fetch: () async {
          calls++;
          return Ok<List<int>, AppFailure>(<int>[3]);
        },
      );
      expect(calls, 1);
    });

    test('an index entry whose file length drifted is dropped', () async {
      final first = await _openProvider(dir);
      await first.getOrFetch(uri, fetch: () => _bytes(<int>[1, 2, 3]));
      File('${dir.path}/0.bin').writeAsBytesSync(<int>[1]);

      final second = await _openProvider(dir);

      expect(second.entryCount, 0);
      expect(_binFiles(dir), isEmpty);
    });

    test('a lagged index counter never reuses a live file id', () async {
      File('${dir.path}/5.bin').writeAsBytesSync(<int>[1, 2, 3]);
      _indexFile(dir).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'v': 1,
          'tick': 1,
          'nextId': 3,
          'entries': <Object?>[
            <String, Object?>{
              'uri': uri.toString(),
              'file': '5.bin',
              'bytes': 3,
              'fetchedAt': 0,
              'lastUsed': 1,
            },
          ],
        }),
      );

      final provider = await _openProvider(dir);
      await provider.getOrFetch(other, fetch: () => _bytes(<int>[9]));

      // The stale counter is healed past the kept file, so the new entry
      // gets a fresh id instead of overwriting 5.bin.
      expect(_binFiles(dir), <String>['5.bin', '6.bin']);
      final cached = await provider.getOrFetch(uri, fetch: _mustNotFetch);
      expect(cached.valueOrNull!.fromCache, isTrue);
      expect(cached.valueOrNull!.bytes, <int>[1, 2, 3]);
    });

    test('an index counter equal to a live file id is bumped', () async {
      File('${dir.path}/5.bin').writeAsBytesSync(<int>[1, 2, 3]);
      _indexFile(dir).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'v': 1,
          'tick': 1,
          'nextId': 5,
          'entries': <Object?>[
            <String, Object?>{
              'uri': uri.toString(),
              'file': '5.bin',
              'bytes': 3,
              'fetchedAt': 0,
              'lastUsed': 1,
            },
          ],
        }),
      );

      final provider = await _openProvider(dir);
      await provider.getOrFetch(other, fetch: () => _bytes(<int>[9]));

      expect(_binFiles(dir), <String>['5.bin', '6.bin']);
      final cached = await provider.getOrFetch(uri, fetch: _mustNotFetch);
      expect(cached.valueOrNull!.fromCache, isTrue);
      expect(cached.valueOrNull!.bytes, <int>[1, 2, 3]);
    });

    test(
      'an index row naming a path outside the cache never deletes it',
      () async {
        final outside = Directory('${dir.path}-outside')..createSync();
        addTearDown(() async {
          if (outside.existsSync()) await outside.delete(recursive: true);
        });
        final victim = File('${outside.path}/victim.txt')
          ..writeAsStringSync('keep');
        final name = outside.path.split('/').last;
        _indexFile(dir).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'v': 1,
            'tick': 1,
            'nextId': 1,
            'entries': <Object?>[
              <String, Object?>{
                'uri': uri.toString(),
                'file': '../$name/victim.txt',
                'bytes': 4,
                'fetchedAt': 0,
                'lastUsed': 0,
              },
            ],
          }),
        );

        final provider = await _openProvider(dir, maxEntries: 1);
        expect(provider.entryCount, 0);
        await provider.getOrFetch(other, fetch: () => _bytes(<int>[1]));

        expect(victim.existsSync(), isTrue);
      },
    );

    test('orphan asset files are reaped, foreign files are kept', () async {
      File('${dir.path}/7.bin').writeAsBytesSync(<int>[1]);
      File('${dir.path}/8.bin.tmp').writeAsBytesSync(<int>[1]);
      File('${dir.path}/notes.bin').writeAsStringSync('x');
      File('${dir.path}/keep.txt').writeAsStringSync('x');

      await _openProvider(dir);

      expect(_binFiles(dir), <String>['notes.bin']);
      expect(File('${dir.path}/8.bin.tmp').existsSync(), isFalse);
      expect(File('${dir.path}/keep.txt').existsSync(), isTrue);
    });

    test('a blocked index temp answers a storage failure on open', () async {
      Directory('${dir.path}/index.json.tmp').createSync();
      final provider = ZfaMediaCacheProvider(
        directory: dir.path,
        maxBytes: 16,
        maxEntries: 1,
      );

      final opened = await provider.open();

      expect(opened.isErr, isTrue);
      expect(opened.errorOrNull!.code, 'storage.media_cache');
    });

    test('a blocked index temp answers a storage failure on write', () async {
      final provider = await _openProvider(dir);
      Directory('${dir.path}/index.json.tmp').createSync();

      final result = await provider.getOrFetch(
        uri,
        fetch: () => _bytes(<int>[1]),
      );

      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.code, 'storage.media_cache');
      expect(provider.entryCount, 0);
    });
  });

  group('compute pool', () {
    test('every disk step runs through the injected compute pool', () async {
      final pool = _RecordingPool();
      final provider = await _openProvider(dir, computePool: pool);
      pool.inputs.clear();

      await provider.getOrFetch(uri, fetch: () => _bytes(<int>[1, 2]));
      // A hit reads the asset back through the pool as well.
      await provider.getOrFetch(uri, fetch: _mustNotFetch);

      expect(pool.inputs, isNotEmpty);
      expect(pool.inputs.whereType<String>(), contains('${dir.path}/0.bin'));
    });

    test('a pool failure is propagated', () async {
      final provider = ZfaMediaCacheProvider(
        directory: dir.path,
        maxBytes: 16,
        maxEntries: 1,
        computePool: const _FailingPool(),
      );

      final result = await provider.getOrFetch(
        uri,
        fetch: () => _bytes(<int>[1]),
      );

      expect(result.errorOrNull!.message, 'compute pool unavailable');
      expect(provider.entryCount, 0);
    });
  });
}
