// Tests for the ZfaStoreAdapter lockstep members (issue #16, v8 dev.41):
// compute-pool-backed decode, compareAndSet, and watchQuery.

import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

/// Records every input handed to the pool, then runs it inline.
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

/// A pool that cannot run anything.
final class _FailingPool implements ZfaComputePool {
  const _FailingPool();

  @override
  Future<Result<O, AppFailure>> run<I, O>(
    I input,
    O Function(I) work, {
    ZfaContext? context,
  }) async => Err<O, AppFailure>(
    AppFailure.timeout(message: 'compute pool unavailable'),
  );
}

void main() {
  late _Clock clock;

  setUp(() => clock = _Clock());

  DurableDocumentAdapter<Listing> adapter({
    ZfaFreshnessAdapter? backend,
    ZfaPersistencePolicy? policy,
  }) => DurableDocumentAdapter<Listing>(
    descriptor: Listing.descriptor,
    backend: backend ?? InMemoryZfaPersistenceAdapter(),
    policy: policy ?? ZfaPersistencePolicy(clock: clock.call),
  );

  Listing seed([String id = 'a/1', String title = 'seed']) =>
      Listing.fromTrusted(id: id, sellerId: 'a', title: title, updatedAt: 0);

  group('decode', () {
    test('decodes inline without a compute pool', () async {
      final store = adapter();
      final raw = Listing.descriptor.toWire(seed());

      final result = await store.decode(raw);

      expect(result.valueOrNull?.id, 'a/1');
    });

    test('runs the same decode through an injected compute pool', () async {
      final store = adapter();
      final pool = _RecordingPool();
      final raw = Listing.descriptor.toWire(seed());

      final result = await store.decode(raw, computePool: pool);

      expect(result.valueOrNull?.id, 'a/1');
      expect(pool.inputs, <Object?>[raw]);
    });

    test('propagates a pool failure', () async {
      final store = adapter();

      final result = await store.decode(
        Listing.descriptor.toWire(seed()),
        computePool: const _FailingPool(),
      );

      expect(result.errorOrNull?.message, 'compute pool unavailable');
    });

    test('propagates the decode failure the pool returned', () async {
      final store = adapter();

      final result = await store.decode(<String, Object?>{
        'id': 7,
      }, computePool: const InlineComputePool());

      expect(result.isErr, isTrue);
    });
  });

  group('compareAndSet', () {
    test('swaps and persists when the predicate accepts', () async {
      final backend = InMemoryZfaPersistenceAdapter();
      final store = adapter(backend: backend);
      await store.persistEntity(seed());

      final result = await store.compareAndSet(
        'a/1',
        (current) => current?.title == 'seed',
        (current) => Listing.fromTrusted(
          id: current!.id,
          sellerId: 'a',
          title: 'next',
          updatedAt: 1,
        ),
      );

      expect(result.valueOrNull?.title, 'next');
      expect((await store.read('a/1')).valueOrNull?.title, 'next');
      // Durable, not just the mirror: a fresh adapter over the same backend.
      final fresh = adapter(backend: backend);
      expect((await fresh.read('a/1')).valueOrNull?.title, 'next');
    });

    test('two unawaited calls on one key serialize', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_cas_race_');
      addTearDown(() => dir.delete(recursive: true));
      final store = adapter(
        backend: LocalFileZfaPersistenceAdapter(directory: dir.path),
      );
      await store.persistEntity(seed());

      final first = store.compareAndSet(
        'a/1',
        (current) => current?.title == 'seed',
        (current) => Listing.fromTrusted(
          id: current!.id,
          sellerId: 'a',
          title: 'first',
          updatedAt: 1,
        ),
      );
      final second = store.compareAndSet(
        'a/1',
        (current) => current?.title == 'first',
        (current) => Listing.fromTrusted(
          id: current!.id,
          sellerId: 'a',
          title: 'second',
          updatedAt: 2,
        ),
      );
      final results = await Future.wait(<Future<Result<Listing?, AppFailure>>>[
        first,
        second,
      ]);

      expect(results[0].isOk, isTrue);
      expect(results[1].isOk, isTrue);
      expect(results[0].valueOrNull?.title, 'first');
      expect(results[1].valueOrNull?.title, 'second');
      expect((await store.read('a/1')).valueOrNull?.title, 'second');
    });

    test(
      'answers null and never calls next when the predicate refuses',
      () async {
        final store = adapter();
        await store.persistEntity(seed());

        final result = await store.compareAndSet(
          'a/1',
          (current) => false,
          (current) => fail('next must not run'),
        );

        expect(result.isOk, isTrue);
        expect(result.valueOrNull, isNull);
        expect((await store.read('a/1')).valueOrNull?.title, 'seed');
      },
    );

    test('a missing key is presented to the predicate as null', () async {
      final store = adapter();

      final result = await store.compareAndSet(
        'a/9',
        (current) => current == null,
        (current) => seed('a/9', 'created'),
      );

      expect(result.valueOrNull?.title, 'created');
      expect((await store.read('a/9')).valueOrNull?.title, 'created');
    });

    test('a TTL-expired record is presented as null', () async {
      final policy = ZfaPersistencePolicy(
        clock: clock.call,
        ttls: <Type, Duration>{Listing: const Duration(minutes: 1)},
      );
      final store = adapter(
        backend: InMemoryZfaPersistenceAdapter(policy: policy),
        policy: policy,
      );
      await store.persistEntity(seed());
      clock.advance(const Duration(minutes: 2));

      final result = await store.compareAndSet(
        'a/1',
        (current) => current == null,
        (current) => seed('a/1', 'replaced'),
      );

      expect(result.valueOrNull?.title, 'replaced');
    });

    test('refuses a replacement keyed elsewhere', () async {
      final store = adapter();
      await store.persistEntity(seed());

      final result = await store.compareAndSet(
        'a/1',
        (current) => true,
        (current) => seed('b/2'),
      );

      expect(result.errorOrNull?.code, 'store.cas.key');
      expect((await store.read('a/1')).valueOrNull?.title, 'seed');
    });

    test('a throwing predicate answers store.cas.invalid', () async {
      final store = adapter();
      await store.persistEntity(seed());

      final result = await store.compareAndSet(
        'a/1',
        (current) => throw StateError('bad predicate'),
        (current) => seed(),
      );

      expect(result.errorOrNull?.code, 'store.cas.invalid');
    });

    test('a throwing next answers store.cas.invalid', () async {
      final store = adapter();

      final result = await store.compareAndSet(
        'a/1',
        (current) => true,
        (current) => throw StateError('bad next'),
      );

      expect(result.errorOrNull?.code, 'store.cas.invalid');
    });

    test('a persist failure is propagated and writes nothing', () async {
      final fault = WriteFaultInjector.crashAt(
        writeNumber: 1,
        phase: CommitPhase.beforeCommit,
      );
      final policy = ZfaPersistencePolicy(clock: clock.call, fault: fault);
      final store = adapter(
        backend: InMemoryZfaPersistenceAdapter(policy: policy),
        policy: policy,
      );

      final result = await store.compareAndSet(
        'a/1',
        (current) => true,
        (current) => seed(),
      );

      expect(result.isErr, isTrue);
      expect((await store.read('a/1')).valueOrNull, isNull);
    });

    test('a corrupt backend record answers a typed failure', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_cas_corrupt_');
      addTearDown(() => dir.delete(recursive: true));
      final store = adapter(
        backend: LocalFileZfaPersistenceAdapter(directory: dir.path),
      );
      final file = File(
        '${dir.path}/Listing/${Uri.encodeComponent('a/1')}.json',
      );
      await file.parent.create(recursive: true);
      await file.writeAsString('{not json');

      final result = await store.compareAndSet(
        'a/1',
        (current) => true,
        (current) => seed(),
      );

      expect(result.isErr, isTrue);
    });

    test('an undecodable retained wire answers the decode failure', () async {
      final backend = InMemoryZfaPersistenceAdapter();
      await backend.persist(Listing, <String, Object?>{
        'id': 'a/1',
        'sellerId': 5,
        'title': 'x',
        'updatedAt': 0,
      });
      final store = adapter(backend: backend);

      final result = await store.compareAndSet(
        'a/1',
        (current) => true,
        (current) => seed(),
      );

      expect(result.isErr, isTrue);
    });
  });

  group('watchQuery', () {
    test('emits the current window on listen', () async {
      final store = adapter();
      await store.persistEntity(seed());
      final events = <List<Listing>>[];

      final subscription = store.watchQuery(store.query()).listen(events.add);
      await pumpEventQueue();

      expect(events, hasLength(1));
      expect(events.single.map((listing) => listing.id), <String>['a/1']);
      await subscription.cancel();
    });

    test('re-emits after a mutation', () async {
      final store = adapter();
      final events = <List<Listing>>[];
      final subscription = store.watchQuery(store.query()).listen(events.add);
      await pumpEventQueue();

      await store.persistEntity(seed('a/2', 'second'));
      await pumpEventQueue();

      expect(events, hasLength(2));
      expect(events.last.map((listing) => listing.id), <String>['a/2']);
      await subscription.cancel();
    });

    test('drops a re-evaluation equal to the last emission', () async {
      final store = adapter();
      await store.persistEntity(seed());
      final events = <List<Listing>>[];
      final subscription = store.watchQuery(store.query()).listen(events.add);
      await pumpEventQueue();

      // Same value again: the store changes, the window does not.
      await store.persistEntity(seed());
      await pumpEventQueue();

      expect(events, hasLength(1));
      await subscription.cancel();
    });

    test('debounces a burst into one emission', () async {
      final store = adapter();
      final events = <List<Listing>>[];
      final subscription = store
          .watchQuery(store.query(), debounce: const Duration(milliseconds: 20))
          .listen(events.add);
      await pumpEventQueue();

      await store.persistEntity(seed('a/1'));
      await store.persistEntity(seed('a/2'));
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(events, hasLength(2));
      expect(events.last, hasLength(2));
      await subscription.cancel();
    });

    test('collapses changes while paused into one on resume', () async {
      final store = adapter();
      await store.persistEntity(seed());
      final events = <List<Listing>>[];
      final subscription = store.watchQuery(store.query()).listen(events.add);
      await pumpEventQueue();

      subscription.pause();
      await store.persistEntity(seed('a/2'));
      await store.persistEntity(seed('a/3'));
      await pumpEventQueue();
      expect(events, hasLength(1));

      subscription.resume();
      await pumpEventQueue();
      expect(events, hasLength(2));
      expect(events.last, hasLength(3));
      await subscription.cancel();
    });

    test('cancelling detaches from the store', () async {
      final store = adapter();
      final events = <List<Listing>>[];
      final subscription = store.watchQuery(store.query()).listen(events.add);
      await pumpEventQueue();

      await subscription.cancel();
      await store.persistEntity(seed());
      await pumpEventQueue();

      expect(events, hasLength(1));
    });

    test('dispose closes a live query watch', () async {
      final store = adapter();
      final done = Completer<void>();
      final subscription = store
          .watchQuery(store.query())
          .listen((_) {}, onDone: done.complete);
      await pumpEventQueue();

      await store.dispose();

      await done.future;
      await subscription.cancel();
    });

    test('a watch opened after dispose is already done', () async {
      final store = adapter();
      final query = store.query();
      await store.dispose();

      expect(await store.watchQuery(query).toList(), isEmpty);
    });
  });
}

/// A controllable clock.
final class _Clock {
  DateTime now = DateTime.utc(2026, 12, 16);
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}
