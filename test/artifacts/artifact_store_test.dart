// Contract tests for the ArtifactStore port (STO-V8-000, issue #2).
//
// ArtifactStore is the separate port for large raw payloads (HTML dumps,
// images, PDFs) that do not belong in the descriptor-wire document store.
// Both the in-memory and local-file backends are exercised; the local-file
// backend commits atomically (temp file + rename) so a crash before the
// rename leaves no partial artifact. Every port method takes a ZfaContext and
// answers a typed Result.

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

void main() {
  final ZfaContext context = ZfaContext.root();

  group('InMemoryArtifactStore', () {
    test('put / get / exists / list / delete round-trip', () async {
      final store = InMemoryArtifactStore();
      final payload = Uint8List.fromList([1, 2, 3, 4]);
      expect(
        (await store.put(
          'failures/a.html',
          payload,
          contentType: 'text/html',
          context: context,
        )).isOk,
        isTrue,
      );

      expect(
        (await store.exists('failures/a.html', context: context)).valueOrNull,
        isTrue,
      );
      final got = await store.get('failures/a.html', context: context);
      expect(got.valueOrNull, isNotNull);
      expect(got.valueOrNull!.toList(), [1, 2, 3, 4]);

      await store.put(
        'failures/b.html',
        Uint8List.fromList([9]),
        context: context,
      );
      final keys = await store.list(prefix: 'failures/', context: context);
      expect(keys.valueOrNull, ['failures/a.html', 'failures/b.html']);

      await store.delete('failures/a.html', context: context);
      expect(
        (await store.exists('failures/a.html', context: context)).valueOrNull,
        isFalse,
      );
      expect(
        (await store.get('failures/a.html', context: context)).valueOrNull,
        isNull,
      );
    });

    test('a large payload survives a round-trip intact', () async {
      final store = InMemoryArtifactStore();
      final big = Uint8List(1 << 20); // 1 MiB
      for (var i = 0; i < big.length; i++) {
        big[i] = i & 0xFF;
      }
      await store.put('big/blob.bin', big, context: context);
      final got = await store.get('big/blob.bin', context: context);
      expect(got.valueOrNull?.length, big.length);
      expect(got.valueOrNull, equals(big));
    });

    test('contentType round-trips and is null when unset', () async {
      final store = InMemoryArtifactStore();
      await store.put(
        'a/b.html',
        Uint8List.fromList([1]),
        contentType: 'text/html',
        context: context,
      );
      expect(
        (await store.contentType('a/b.html', context: context)).valueOrNull,
        'text/html',
      );
      await store.put('a/c.bin', Uint8List.fromList([2]), context: context);
      expect(
        (await store.contentType('a/c.bin', context: context)).valueOrNull,
        isNull,
      );
      expect(
        (await store.contentType('missing', context: context)).valueOrNull,
        isNull,
      );
    });

    test('a key containing the suffix survives list() round-trip', () async {
      final store = InMemoryArtifactStore();
      await store.put(
        'foo.artifactbar',
        Uint8List.fromList([1]),
        context: context,
      );
      expect((await store.list(context: context)).valueOrNull, [
        'foo.artifactbar',
      ]);
    });

    test('a cancelled context answers its typed abort', () async {
      final store = InMemoryArtifactStore();
      final cancellation = CancellationToken()..cancel('done');
      final aborted = ZfaContext.root(cancellation: cancellation);
      final result = await store.get('x', context: aborted);
      expect(result.isErr, isTrue);
      expect(result.errorOrNull, isA<CancelledFailure>());
    });
  });

  group('LocalFileArtifactStore', () {
    test('put / get / list / delete round-trip through disk', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_art_2_');
      final store = LocalFileArtifactStore(directory: dir.path);
      final payload = Uint8List.fromList([10, 20, 30]);
      await store.put(
        'scan/x.png',
        payload,
        contentType: 'image/png',
        context: context,
      );

      final got = await store.get('scan/x.png', context: context);
      expect(got.valueOrNull?.toList(), [10, 20, 30]);
      expect(
        (await store.list(prefix: 'scan/', context: context)).valueOrNull,
        ['scan/x.png'],
      );

      await store.delete('scan/x.png', context: context);
      expect(
        (await store.get('scan/x.png', context: context)).valueOrNull,
        isNull,
      );
      await dir.delete(recursive: true);
    });

    test('crash-before-commit leaves no partial artifact file', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_art_2_');
      final store = LocalFileArtifactStore(
        directory: dir.path,
        fault: WriteFaultInjector.crashAt(
          writeNumber: 1,
          phase: CommitPhase.beforeCommit,
        ),
      );
      await expectLater(
        store.put(
          'failures/a.html',
          Uint8List.fromList([1, 2, 3]),
          context: context,
        ),
        throwsA(isA<SimulatedCrash>()),
      );
      expect(
        (await store.get('failures/a.html', context: context)).valueOrNull,
        isNull,
      );
      final leftovers = dir
          .listSync(recursive: true)
          .where((e) => e.path.endsWith('.tmp'));
      expect(leftovers, isEmpty);
      await dir.delete(recursive: true);
    });

    test('a 1 MiB payload round-trips through disk intact', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_art_2_');
      final store = LocalFileArtifactStore(directory: dir.path);
      final big = Uint8List(1 << 20);
      for (var i = 0; i < big.length; i++) {
        big[i] = (i * 7) & 0xFF;
      }
      await store.put('big/blob.bin', big, context: context);
      final got = await store.get('big/blob.bin', context: context);
      expect(got.valueOrNull, equals(big));
      await dir.delete(recursive: true);
    });

    test('contentType persists through disk and clears on delete', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_art_2_');
      final store = LocalFileArtifactStore(directory: dir.path);
      await store.put(
        'scan/x.png',
        Uint8List.fromList([1]),
        contentType: 'image/png',
        context: context,
      );
      expect(
        (await store.contentType('scan/x.png', context: context)).valueOrNull,
        'image/png',
      );
      await store.put('scan/y.bin', Uint8List.fromList([2]), context: context);
      expect(
        (await store.contentType('scan/y.bin', context: context)).valueOrNull,
        isNull,
      );
      await store.delete('scan/x.png', context: context);
      expect(
        (await store.contentType('scan/x.png', context: context)).valueOrNull,
        isNull,
      );
      await dir.delete(recursive: true);
    });

    test(
      'a key containing the suffix survives list() round-trip through disk',
      () async {
        final dir = await Directory.systemTemp.createTemp('zfa_art_2_');
        final store = LocalFileArtifactStore(directory: dir.path);
        await store.put(
          'foo.artifactbar',
          Uint8List.fromList([1]),
          context: context,
        );
        expect((await store.list(context: context)).valueOrNull, [
          'foo.artifactbar',
        ]);
        await dir.delete(recursive: true);
      },
    );
  });
}
