// Edge tests for the artifact stores: the stable ids, the content-type
// sidecar round trip, and the after-commit fault.

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

void main() {
  final kernel = ZfaContext.root();

  test('the in-memory store id is stable', () {
    expect(InMemoryArtifactStore().id, 'in-memory-artifact-store');
  });

  group('LocalFileArtifactStore', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('mutation-artifacts');
    });

    tearDown(() => root.delete(recursive: true));

    test('the id is stable', () {
      expect(
        LocalFileArtifactStore(directory: root.path).id,
        'local-file-artifact-store',
      );
    });

    test('the content type round-trips through its sidecar', () async {
      final store = LocalFileArtifactStore(directory: root.path);
      await store.put(
        'k',
        Uint8List.fromList([1, 2]),
        contentType: 'text/plain',
        context: kernel,
      );
      expect(
        (await store.contentType('k', context: kernel)).valueOrNull,
        'text/plain',
      );
      // The sidecar is the documented layout: <key>.artifact.content-type.
      expect(File('${root.path}/k.artifact.content-type').existsSync(), isTrue);

      // A put without a content type removes the sidecar.
      await store.put('k', Uint8List.fromList([1]), context: kernel);
      expect(
        (await store.contentType('k', context: kernel)).valueOrNull,
        isNull,
      );
    });

    test('an afterCommit fault throws once the bytes are durable', () async {
      final store = LocalFileArtifactStore(
        directory: root.path,
        fault: WriteFaultInjector.crashAt(
          writeNumber: 1,
          phase: CommitPhase.afterCommit,
        ),
      );
      await expectLater(
        store.put('k', Uint8List.fromList([1]), context: kernel),
        throwsA(isA<SimulatedCrash>()),
      );
      expect((await store.get('k', context: kernel)).valueOrNull, [1]);
    });
  });
}
