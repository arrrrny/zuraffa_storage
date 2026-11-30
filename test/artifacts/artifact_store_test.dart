// Contract tests for the ArtifactStore port (STO-V8-000, issue #2).
//
// ArtifactStore is the separate port for large raw payloads (HTML dumps,
// images, PDFs) that do not belong in the descriptor-wire document store.
// Both the in-memory and local-file backends are exercised; the local-file
// backend commits atomically (temp file + rename) so a crash before the
// rename leaves no partial artifact.

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

void main() {
  group('InMemoryArtifactStore', () {
    test('put / get / exists / list / delete round-trip', () async {
      final store = InMemoryArtifactStore();
      final payload = Uint8List.fromList([1, 2, 3, 4]);
      await store.put('failures/a.html', payload, contentType: 'text/html');

      expect(await store.exists('failures/a.html'), isTrue);
      final got = await store.get('failures/a.html');
      expect(got, isNotNull);
      expect(got!.toList(), [1, 2, 3, 4]);

      await store.put('failures/b.html', Uint8List.fromList([9]));
      final keys = await store.list(prefix: 'failures/');
      expect(keys, ['failures/a.html', 'failures/b.html']);

      await store.delete('failures/a.html');
      expect(await store.exists('failures/a.html'), isFalse);
      expect(await store.get('failures/a.html'), isNull);
    });

    test('a large payload survives a round-trip intact', () async {
      final store = InMemoryArtifactStore();
      final big = Uint8List(1 << 20); // 1 MiB
      for (var i = 0; i < big.length; i++) {
        big[i] = i & 0xFF;
      }
      await store.put('big/blob.bin', big);
      final got = await store.get('big/blob.bin');
      expect(got?.length, big.length);
      expect(got, equals(big));
    });

    test('contentType round-trips and is null when unset', () async {
      final store = InMemoryArtifactStore();
      await store.put(
        'a/b.html',
        Uint8List.fromList([1]),
        contentType: 'text/html',
      );
      expect(await store.contentType('a/b.html'), 'text/html');
      await store.put('a/c.bin', Uint8List.fromList([2]));
      expect(await store.contentType('a/c.bin'), isNull);
      expect(await store.contentType('missing'), isNull);
    });

    test('a key containing the suffix survives list() round-trip', () async {
      final store = InMemoryArtifactStore();
      await store.put('foo.artifactbar', Uint8List.fromList([1]));
      expect(await store.list(), ['foo.artifactbar']);
    });
  });

  group('LocalFileArtifactStore', () {
    test('put / get / list / delete round-trip through disk', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_art_2_');
      final store = LocalFileArtifactStore(directory: dir.path);
      final payload = Uint8List.fromList([10, 20, 30]);
      await store.put('scan/x.png', payload, contentType: 'image/png');

      final got = await store.get('scan/x.png');
      expect(got?.toList(), [10, 20, 30]);
      expect(await store.list(prefix: 'scan/'), ['scan/x.png']);

      await store.delete('scan/x.png');
      expect(await store.get('scan/x.png'), isNull);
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
        store.put('failures/a.html', Uint8List.fromList([1, 2, 3])),
        throwsA(isA<SimulatedCrash>()),
      );
      expect(await store.get('failures/a.html'), isNull);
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
      await store.put('big/blob.bin', big);
      final got = await store.get('big/blob.bin');
      expect(got, equals(big));
      await dir.delete(recursive: true);
    });

    test('contentType persists through disk and clears on delete', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_art_2_');
      final store = LocalFileArtifactStore(directory: dir.path);
      await store.put(
        'scan/x.png',
        Uint8List.fromList([1]),
        contentType: 'image/png',
      );
      expect(await store.contentType('scan/x.png'), 'image/png');
      await store.put('scan/y.bin', Uint8List.fromList([2]));
      expect(await store.contentType('scan/y.bin'), isNull);
      await store.delete('scan/x.png');
      expect(await store.contentType('scan/x.png'), isNull);
      await dir.delete(recursive: true);
    });

    test(
      'a key containing the suffix survives list() round-trip through disk',
      () async {
        final dir = await Directory.systemTemp.createTemp('zfa_art_2_');
        final store = LocalFileArtifactStore(directory: dir.path);
        await store.put('foo.artifactbar', Uint8List.fromList([1]));
        expect(await store.list(), ['foo.artifactbar']);
        await dir.delete(recursive: true);
      },
    );
  });
}
