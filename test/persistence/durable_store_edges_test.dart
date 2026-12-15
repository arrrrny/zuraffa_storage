// Edge tests for DurableDocumentAdapter: mirror hygiene on a vanished durable
// record, the watch initial/change emissions, and the batch undo of a delete.

import 'package:test/test.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

class _Clock {
  DateTime now = DateTime.utc(2026, 12, 15);

  DateTime call() => now;
}

void main() {
  late _Clock clock;

  setUp(() => clock = _Clock());

  ZfaPersistencePolicy policy({WriteFaultInjector? fault}) =>
      ZfaPersistencePolicy(clock: clock.call, fault: fault);

  Listing seed([String id = 'a/1', String title = 'seed']) =>
      Listing.fromTrusted(id: id, sellerId: 'a', title: title, updatedAt: 0);

  DurableDocumentAdapter<Listing> adapter({
    required ZfaFreshnessAdapter backend,
    required ZfaPersistencePolicy policy,
  }) => DurableDocumentAdapter<Listing>(
    descriptor: Listing.descriptor,
    backend: backend,
    policy: policy,
  );

  test('read drops the mirror row when the backend has no record', () async {
    final backend = InMemoryZfaPersistenceAdapter();
    final store = adapter(backend: backend, policy: policy());
    await store.persistEntity(seed());
    expect(store.store.read<Listing>(Listing.descriptor, 'a/1'), isNotNull);

    await backend.remove(Listing, 'a/1');
    expect((await store.read('a/1')).valueOrNull, isNull);
    expect(store.store.read<Listing>(Listing.descriptor, 'a/1'), isNull);
  });

  test('watch emits the initial snapshot on listen', () async {
    final store = adapter(
      backend: InMemoryZfaPersistenceAdapter(),
      policy: policy(),
    );
    await store.persistEntity(seed());

    final events = <List<Listing>>[];
    final subscription = store.watch().listen(events.add);
    await pumpEventQueue();
    expect(events, hasLength(1));
    expect(events.single.map((listing) => listing.id), ['a/1']);
    await subscription.cancel();
  });

  test('watch emits again on a change', () async {
    final store = adapter(
      backend: InMemoryZfaPersistenceAdapter(),
      policy: policy(),
    );

    final events = <List<Listing>>[];
    final subscription = store.watch().listen(events.add);
    await pumpEventQueue();
    await store.persistEntity(seed('a/2', 'second'));
    await pumpEventQueue();

    expect(events, hasLength(2));
    expect(events.last.map((listing) => listing.id), ['a/2']);
    await subscription.cancel();
  });

  test('a failed batch undoes a delete it already persisted', () async {
    final fault = WriteFaultInjector.crashAt(
      writeNumber: 2,
      phase: CommitPhase.beforeCommit,
    );
    final backend = InMemoryZfaPersistenceAdapter(policy: policy(fault: fault));
    final store = adapter(
      backend: backend,
      policy: policy(fault: fault),
    );
    await store.persistEntity(seed()); // fault write 1

    final result = await store.batch((batch) {
      batch.delete<Listing>(Listing.descriptor, 'a/1');
      batch.upsert<Listing>(Listing.descriptor, seed('a/2', 'new'));
    }); // delete: no fault hook; upsert: fault write 2 -> crash

    expect(result.isErr, isTrue);
    expect(backend.readRaw(Listing, 'a/1'), isNotNull);
  });
}
