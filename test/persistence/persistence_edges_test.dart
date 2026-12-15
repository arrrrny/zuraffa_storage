// Edge tests for the persistence boundary's unasserted branches: retention
// purge on every read face, TTL filtering, mirror removal, the file layout and
// the fault injector's scoping. The contract suite covers the happy paths;
// these pin the branches a mutant can otherwise flip unnoticed.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

class _Clock {
  _Clock(this.now);

  DateTime now;

  DateTime call() => now;

  void advance(Duration by) => now = now.add(by);
}

class _Listing {}

class _Price {}

void main() {
  late _Clock clock;

  setUp(() => clock = _Clock(DateTime.utc(2026, 12, 15, 12)));

  ZfaPersistencePolicy policy({
    Map<Type, Duration> ttls = const {},
    Map<Type, Duration> retentions = const {},
    WriteFaultInjector? fault,
  }) => ZfaPersistencePolicy(
    clock: clock.call,
    ttls: ttls,
    retentions: retentions,
    fault: fault,
  );

  group('WriteFaultInjector', () {
    test('rejects a write number below one', () {
      expect(
        () =>
            WriteFaultInjector(writeNumber: 0, phase: CommitPhase.beforeCommit),
        throwsA(
          isA<AssertionError>().having(
            (error) => error.message,
            'message',
            'writeNumber is 1-based',
          ),
        ),
      );
    });

    test('a type-scoped afterCommit fault ignores another type', () {
      final injector = WriteFaultInjector.crashAt(
        writeNumber: 1,
        phase: CommitPhase.afterCommit,
        entityType: _Listing,
      );
      injector.beforeWrite(_Listing);
      expect(() => injector.afterCommit(_Price), returnsNormally);
      expect(
        () => injector.afterCommit(_Listing),
        throwsA(isA<SimulatedCrash>()),
      );
    });

    test('a type-scoped beforeCommit fault ignores another type', () {
      final injector = WriteFaultInjector.crashAt(
        writeNumber: 1,
        phase: CommitPhase.beforeCommit,
        entityType: _Listing,
      );
      expect(() => injector.beforeWrite(_Price), returnsNormally);
      expect(
        () => injector.beforeWrite(_Listing),
        throwsA(isA<SimulatedCrash>()),
      );
    });
  });

  group('InMemoryZfaPersistenceAdapter', () {
    test('load purges a record past retention', () async {
      final adapter = InMemoryZfaPersistenceAdapter(
        policy: policy(retentions: {_Price: const Duration(minutes: 10)}),
      );
      await adapter.persist(_Price, {'id': 'a'});
      clock.advance(const Duration(minutes: 11));
      expect(await adapter.load(_Price, 'a'), isNull);
    });

    test('loadAll purges a record past retention', () async {
      final adapter = InMemoryZfaPersistenceAdapter(
        policy: policy(retentions: {_Price: const Duration(minutes: 10)}),
      );
      await adapter.persist(_Price, {'id': 'a'});
      clock.advance(const Duration(minutes: 11));
      expect(await adapter.loadAll(_Price), isEmpty);
    });

    test('readAllRaw purges a record past retention', () async {
      final adapter = InMemoryZfaPersistenceAdapter(
        policy: policy(retentions: {_Price: const Duration(minutes: 10)}),
      );
      await adapter.persist(_Price, {'id': 'a'});
      clock.advance(const Duration(minutes: 11));
      expect(adapter.readAllRaw(_Price), isEmpty);
    });

    test('loadAll skips a record past its ttl', () async {
      final adapter = InMemoryZfaPersistenceAdapter(
        policy: policy(ttls: {_Price: const Duration(minutes: 10)}),
      );
      await adapter.persist(_Price, {'id': 'a'});
      clock.advance(const Duration(minutes: 11));
      expect(await adapter.loadAll(_Price), isEmpty);
    });

    test('remove deletes the record', () async {
      final adapter = InMemoryZfaPersistenceAdapter();
      await adapter.persist(_Price, {'id': 'a'});
      await adapter.remove(_Price, 'a');
      expect(await adapter.load(_Price, 'a'), isNull);
    });

    test('clear empties the type', () async {
      final adapter = InMemoryZfaPersistenceAdapter();
      await adapter.persist(_Price, {'id': 'a'});
      await adapter.persist(_Price, {'id': 'b'});
      await adapter.clear(_Price);
      expect(await adapter.loadAll(_Price), isEmpty);
    });

    test('loadAll returns the stored docs', () async {
      final adapter = InMemoryZfaPersistenceAdapter();
      await adapter.persist(_Price, {'id': 'a', 'v': 1});
      await adapter.persist(_Price, {'id': 'b', 'v': 2});
      expect(await adapter.loadAll(_Price), [
        {'id': 'a', 'v': 1},
        {'id': 'b', 'v': 2},
      ]);
    });

    test('a missing String id names the field and the id', () async {
      final adapter = InMemoryZfaPersistenceAdapter(idField: 'sku');
      await expectLater(
        adapter.persist(_Price, {'id': 'a'}),
        throwsA(
          isA<ArgumentError>()
              .having((error) => error.name, 'name', 'idField')
              .having((error) => error.invalidValue, 'invalidValue', 'sku')
              .having(
                (error) => error.message,
                'message',
                'stored document has no String principal id under "sku"',
              ),
        ),
      );
    });
  });

  group('LocalFileZfaPersistenceAdapter', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('mutation-persist');
    });

    tearDown(() => root.delete(recursive: true));

    LocalFileZfaPersistenceAdapter adapter({ZfaPersistencePolicy? policy}) =>
        LocalFileZfaPersistenceAdapter(directory: root.path, policy: policy);

    test('writes under <root>/<TypeName>/<id>.json', () async {
      await adapter().persist(_Price, {'id': 'a'});
      final file = File('${root.path}/$_Price/a.json');
      expect(file.existsSync(), isTrue);
      expect(
        JsonDecoder().convert(file.readAsStringSync()),
        containsPair('doc', {'id': 'a'}),
      );
    });

    test('loadAll returns the stored docs', () async {
      final store = adapter();
      await store.persist(_Price, {'id': 'a'});
      await store.persist(_Price, {'id': 'b'});
      final loaded = await store.loadAll(_Price);
      expect(loaded.map((doc) => doc['id']).toSet(), {'a', 'b'});
    });

    test('loadAll skips a doc past its ttl', () async {
      final store = adapter(
        policy: policy(ttls: {_Price: const Duration(minutes: 10)}),
      );
      await store.persist(_Price, {'id': 'a'});
      clock.advance(const Duration(minutes: 11));
      expect(await store.loadAll(_Price), isEmpty);
    });

    test('readAllRaw ignores non-json files and directories', () async {
      final store = adapter();
      await store.persist(_Price, {'id': 'a'});
      final dir = Directory('${root.path}/$_Price');
      File('${dir.path}/notes.txt').writeAsStringSync('x');
      Directory('${dir.path}/nested').createSync();
      final raw = store.readAllRaw(_Price).toList();
      expect(raw, hasLength(1));
      expect(raw.single.id, 'a');
    });

    test('a non-json file is skipped even when its stem names a doc', () async {
      final store = adapter();
      await store.persist(_Price, {'id': 'abc'});
      File('${root.path}/$_Price/abcjsonx').writeAsStringSync('not json');
      expect(store.readAllRaw(_Price).map((doc) => doc.id), ['abc']);
      expect((await store.loadAll(_Price)).map((doc) => doc['id']), ['abc']);
    });

    test('an id containing .json survives the round trip', () async {
      final store = adapter();
      await store.persist(_Price, {'id': 'foo.jsonbar'});
      expect(store.readAllRaw(_Price).single.id, 'foo.jsonbar');
      expect(await store.load(_Price, 'foo.jsonbar'), {'id': 'foo.jsonbar'});
    });

    test('clear removes the type directory', () async {
      final store = adapter();
      await store.persist(_Price, {'id': 'a'});
      await store.clear(_Price);
      expect(Directory('${root.path}/$_Price').existsSync(), isFalse);
      expect(await store.loadAll(_Price), isEmpty);
    });

    test('an afterCommit fault throws once the write is durable', () async {
      final store = adapter(
        policy: policy(
          fault: WriteFaultInjector.crashAt(
            writeNumber: 1,
            phase: CommitPhase.afterCommit,
          ),
        ),
      );
      await expectLater(
        store.persist(_Price, {'id': 'a'}),
        throwsA(isA<SimulatedCrash>()),
      );
      expect(await store.load(_Price, 'a'), {'id': 'a'});
    });

    test('a record exactly at retention is still retained', () async {
      final store = adapter(
        policy: policy(retentions: {_Price: const Duration(minutes: 10)}),
      );
      await store.persist(_Price, {'id': 'a'});
      clock.advance(const Duration(minutes: 5));
      expect(store.readRaw(_Price, 'a'), isNotNull);
      clock.advance(const Duration(minutes: 5));
      expect(store.readRaw(_Price, 'a'), isNotNull);
      clock.advance(const Duration(minutes: 5));
      expect(store.readRaw(_Price, 'a'), isNull);
    });

    test('a record past retention is purged from disk', () async {
      final store = adapter(
        policy: policy(retentions: {_Price: const Duration(minutes: 10)}),
      );
      await store.persist(_Price, {'id': 'a'});
      clock.advance(const Duration(minutes: 11));
      expect(store.readRaw(_Price, 'a'), isNull);
      expect(File('${root.path}/$_Price/a.json').existsSync(), isFalse);
    });

    test('a missing String id names the field and the id', () async {
      final store = LocalFileZfaPersistenceAdapter(
        directory: root.path,
        idField: 'sku',
      );
      await expectLater(
        store.persist(_Price, {'id': 'a'}),
        throwsA(
          isA<ArgumentError>()
              .having((error) => error.name, 'name', 'idField')
              .having((error) => error.invalidValue, 'invalidValue', 'sku')
              .having(
                (error) => error.message,
                'message',
                'stored document has no String principal id under "sku"',
              ),
        ),
      );
    });
  });
}
