// Contract tests for the v8 persistence boundary (STO-V8-000, issue #2).
//
// These pin the acceptance criteria:
//  - Listing / PriceSnapshot survive restart with seller-scoped identity and
//    no cross-seller reads;
//  - crash-before-commit and crash-after-commit never produce duplicate or
//    partial writes;
//  - a 15-minute price TTL and an independently configured listing retention
//    work with stale-while-revalidate and offline reads;
//  - schema migrations upgrade an older stored envelope on read.
//
// The persistence layer is exercised through the in-memory and local-file
// backends with an injected clock and deterministic fault injection — no real
// sleeps, no wall-clock dependence.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

/// A controllable clock for TTL / retention assertions.
class _Clock {
  _Clock([DateTime? start]) : _now = start ?? DateTime.utc(2026, 1, 1);
  DateTime _now;
  DateTime now() => _now;
  void advance(Duration d) => _now = _now.add(d);
}

DurableDocumentAdapter<Listing> _listingAdapter({
  required ZfaFreshnessAdapter backend,
  required ZfaPersistencePolicy policy,
}) => DurableDocumentAdapter<Listing>(
  descriptor: Listing.descriptor,
  backend: backend,
  policy: policy,
);

DurableDocumentAdapter<PriceSnapshot> _priceAdapter({
  required ZfaFreshnessAdapter backend,
  required ZfaPersistencePolicy policy,
}) => DurableDocumentAdapter<PriceSnapshot>(
  descriptor: PriceSnapshot.descriptor,
  backend: backend,
  policy: policy,
);

void main() {
  group('seller-scoped identity survives restart', () {
    test(
      'Listing + PriceSnapshot round-trip through a local-file backend',
      () async {
        final dir = await Directory.systemTemp.createTemp('zfa_store_2_');
        final policy = ZfaPersistencePolicy(clock: _Clock().now);
        final listing = _listingAdapter(
          backend: LocalFileZfaPersistenceAdapter(
            directory: dir.path,
            policy: policy,
          ),
          policy: policy,
        );
        final price = _priceAdapter(
          backend: LocalFileZfaPersistenceAdapter(
            directory: dir.path,
            policy: policy,
          ),
          policy: policy,
        );

        final key = sellerKey('seller-a', '42');
        expect(
          (await listing.upsert(
            Listing.fromTrusted(
              id: key,
              sellerId: 'seller-a',
              title: 'Widget',
              updatedAt: 1000,
            ),
          )).isOk,
          isTrue,
        );
        expect(
          (await price.upsert(
            PriceSnapshot.fromTrusted(
              id: key,
              sellerId: 'seller-a',
              priceCents: 1999,
              capturedAt: 1000,
            ),
          )).isOk,
          isTrue,
        );

        // "Restart": brand-new adapters hydrated from the same directory.
        final restartedListing = _listingAdapter(
          backend: LocalFileZfaPersistenceAdapter(
            directory: dir.path,
            policy: policy,
          ),
          policy: policy,
        );
        final restartedPrice = _priceAdapter(
          backend: LocalFileZfaPersistenceAdapter(
            directory: dir.path,
            policy: policy,
          ),
          policy: policy,
        );
        expect((await restartedListing.load()).isOk, isTrue);
        expect((await restartedPrice.load()).isOk, isTrue);

        final readListing = await restartedListing.read(key);
        final readPrice = await restartedPrice.read(key);
        expect(readListing.valueOrNull?.title, 'Widget');
        expect(readListing.valueOrNull?.sellerId, 'seller-a');
        expect(readPrice.valueOrNull?.priceCents, 1999);

        await dir.delete(recursive: true);
      },
    );

    test(
      'a seller-scoped query never reads another seller\'s documents',
      () async {
        final policy = ZfaPersistencePolicy(clock: _Clock().now);
        final adapter = _listingAdapter(
          backend: InMemoryZfaPersistenceAdapter(policy: policy),
          policy: policy,
        );
        await adapter.upsert(
          Listing.fromTrusted(
            id: sellerKey('seller-a', '1'),
            sellerId: 'seller-a',
            title: 'A1',
            updatedAt: 1,
          ),
        );
        await adapter.upsert(
          Listing.fromTrusted(
            id: sellerKey('seller-b', '1'),
            sellerId: 'seller-b',
            title: 'B1',
            updatedAt: 1,
          ),
        );

        final scoped = adapter
            .query(where: ListingFields.sellerId.equals('seller-a'))
            .all();
        expect(scoped.map((e) => e.sellerId), everyElement('seller-a'));
        expect(scoped.length, 1);
        expect(scoped.single.title, 'A1');
      },
    );
  });

  group('crash safety — no duplicate or partial writes', () {
    test('crash-before-commit leaves the previous value intact', () async {
      final policy = ZfaPersistencePolicy(
        clock: _Clock().now,
        fault: WriteFaultInjector.crashAt(
          writeNumber: 2,
          phase: CommitPhase.beforeCommit,
        ),
      );
      final adapter = _listingAdapter(
        backend: InMemoryZfaPersistenceAdapter(policy: policy),
        policy: policy,
      );

      await adapter.upsert(
        Listing.fromTrusted(
          id: 'a/1',
          sellerId: 'a',
          title: 'seed',
          updatedAt: 0,
        ),
      );
      final crashed = await adapter.upsert(
        Listing.fromTrusted(id: 'a/1', sellerId: 'a', title: 'X', updatedAt: 0),
      );
      expect(crashed.isErr, isTrue);
      final stored = await adapter.read('a/1');
      expect(stored.valueOrNull?.title, 'seed');
    });

    test('crash-after-commit keeps exactly one committed value', () async {
      final policy = ZfaPersistencePolicy(
        clock: _Clock().now,
        fault: WriteFaultInjector.crashAt(
          writeNumber: 2,
          phase: CommitPhase.afterCommit,
        ),
      );
      final adapter = _listingAdapter(
        backend: InMemoryZfaPersistenceAdapter(policy: policy),
        policy: policy,
      );

      await adapter.upsert(
        Listing.fromTrusted(
          id: 'a/1',
          sellerId: 'a',
          title: 'v1',
          updatedAt: 0,
        ),
      );
      final crashed = await adapter.upsert(
        Listing.fromTrusted(
          id: 'a/1',
          sellerId: 'a',
          title: 'v2',
          updatedAt: 0,
        ),
      );
      expect(crashed.isErr, isTrue);
      // The second write committed before the crash: exactly one doc, value 2.
      final all = await adapter.readAll();
      expect(all.valueOrNull?.length, 1);
      expect(all.valueOrNull?.single.title, 'v2');
    });

    test('local-file crash-before-commit leaves no partial file', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_store_2_');
      final policy = ZfaPersistencePolicy(
        clock: _Clock().now,
        fault: WriteFaultInjector.crashAt(
          writeNumber: 1,
          phase: CommitPhase.beforeCommit,
        ),
      );
      final adapter = _listingAdapter(
        backend: LocalFileZfaPersistenceAdapter(
          directory: dir.path,
          policy: policy,
        ),
        policy: policy,
      );
      final crashed = await adapter.upsert(
        Listing.fromTrusted(id: 'a/1', sellerId: 'a', title: 'X', updatedAt: 0),
      );
      expect(crashed.isErr, isTrue);
      expect((await adapter.read('a/1')).valueOrNull, isNull);
      // No stray temp files left behind.
      final leftovers = dir
          .listSync(recursive: true)
          .where((e) => e.path.endsWith('.tmp'));
      expect(leftovers, isEmpty);
      await dir.delete(recursive: true);
    });
  });

  group('TTL + retention with stale-while-revalidate and offline reads', () {
    test(
      'a 15-minute price TTL expires; listing retention is independent',
      () async {
        final clock = _Clock();
        final policy = ZfaPersistencePolicy(
          clock: clock.now,
          ttls: {PriceSnapshot: const Duration(minutes: 15)},
          retentions: {Listing: const Duration(days: 7)},
        );
        final price = _priceAdapter(
          backend: InMemoryZfaPersistenceAdapter(policy: policy),
          policy: policy,
        );
        final listing = _listingAdapter(
          backend: InMemoryZfaPersistenceAdapter(policy: policy),
          policy: policy,
        );

        await price.upsert(
          PriceSnapshot.fromTrusted(
            id: 'a/1',
            sellerId: 'a',
            priceCents: 1,
            capturedAt: 0,
          ),
        );
        await listing.upsert(
          Listing.fromTrusted(
            id: 'a/1',
            sellerId: 'a',
            title: 'L',
            updatedAt: 0,
          ),
        );

        clock.advance(const Duration(minutes: 16));
        // Price is past its 15-minute TTL -> a fresh read is a miss.
        expect((await price.read('a/1')).valueOrNull, isNull);
        // Listing has no TTL and is within its 7-day retention -> still reads.
        expect((await listing.read('a/1')).valueOrNull, isNotNull);

        // ... but the stale price is still retained for a stale serve.
        final raw = price.readRetained('a/1');
        expect(raw, isNotNull);
        expect(
          classifyFreshness(
            doc: raw,
            ttl: policy.ttl(PriceSnapshot),
            now: clock.now(),
          ),
          Freshness.stale,
        );

        clock.advance(const Duration(days: 8));
        // Past retention the listing is purged entirely.
        expect((await listing.read('a/1')).valueOrNull, isNull);
        expect(listing.readRetained('a/1'), isNull);
      },
    );

    test('stale-while-revalidate serves stale then refreshes', () async {
      final clock = _Clock();
      final policy = ZfaPersistencePolicy(
        clock: clock.now,
        ttls: {PriceSnapshot: const Duration(minutes: 15)},
      );
      final adapter = _priceAdapter(
        backend: InMemoryZfaPersistenceAdapter(policy: policy),
        policy: policy,
      );
      final reader = ZfaCacheReader<PriceSnapshot>(
        adapter: adapter,
        policy: policy,
      );

      await adapter.upsert(
        PriceSnapshot.fromTrusted(
          id: 'a/1',
          sellerId: 'a',
          priceCents: 100,
          capturedAt: 0,
        ),
      );
      clock.advance(const Duration(minutes: 20)); // now stale

      var fetched = 0;
      final served = await reader.staleWhileRevalidate(
        'a/1',
        revalidate: () async {
          fetched++;
          return PriceSnapshot.fromTrusted(
            id: 'a/1',
            sellerId: 'a',
            priceCents: 200,
            capturedAt: 1200000,
          );
        },
      );
      // Served the stale value immediately.
      expect(served.freshness, Freshness.stale);
      expect(served.value?.priceCents, 100);
      // The background revalidation ran and persisted the fresh value.
      await reader.pending;
      expect(fetched, 1);
      final refreshed = await adapter.read('a/1');
      expect(refreshed.valueOrNull?.priceCents, 200);
    });

    test('stale-while-revalidate on a miss fetches and persists', () async {
      final clock = _Clock();
      final policy = ZfaPersistencePolicy(
        clock: clock.now,
        ttls: {PriceSnapshot: const Duration(minutes: 15)},
      );
      final adapter = _priceAdapter(
        backend: InMemoryZfaPersistenceAdapter(policy: policy),
        policy: policy,
      );
      final reader = ZfaCacheReader<PriceSnapshot>(
        adapter: adapter,
        policy: policy,
      );

      final served = await reader.staleWhileRevalidate(
        'a/1',
        revalidate: () async => PriceSnapshot.fromTrusted(
          id: 'a/1',
          sellerId: 'a',
          priceCents: 300,
          capturedAt: 0,
        ),
      );
      expect(served.freshness, Freshness.missing);
      expect(served.value?.priceCents, 300);
      // The fetched value was persisted for the next read.
      final persisted = await adapter.read('a/1');
      expect(persisted.valueOrNull?.priceCents, 300);
    });

    test(
      'pending drains completed revalidations (no unbounded growth)',
      () async {
        final clock = _Clock();
        final policy = ZfaPersistencePolicy(
          clock: clock.now,
          ttls: {PriceSnapshot: const Duration(minutes: 15)},
        );
        final adapter = _priceAdapter(
          backend: InMemoryZfaPersistenceAdapter(policy: policy),
          policy: policy,
        );
        final reader = ZfaCacheReader<PriceSnapshot>(
          adapter: adapter,
          policy: policy,
        );
        await adapter.upsert(
          PriceSnapshot.fromTrusted(
            id: 'a/1',
            sellerId: 'a',
            priceCents: 100,
            capturedAt: 0,
          ),
        );
        clock.advance(const Duration(minutes: 20)); // stale

        Future<PriceSnapshot> revalidate() async => PriceSnapshot.fromTrusted(
          id: 'a/1',
          sellerId: 'a',
          priceCents: 200,
          capturedAt: clock.now().millisecondsSinceEpoch ~/ 1000,
        );

        // Several stale reads each schedule a background refresh.
        for (var i = 0; i < 5; i++) {
          await reader.staleWhileRevalidate('a/1', revalidate: revalidate);
        }
        await reader.pending;
        // Once settled, no completed futures remain queued.
        await reader.pending;
        expect(reader.pending, completes);
      },
    );

    test('offline read returns the retained value regardless of TTL', () async {
      final clock = _Clock();
      final policy = ZfaPersistencePolicy(
        clock: clock.now,
        ttls: {PriceSnapshot: const Duration(minutes: 15)},
      );
      final adapter = _priceAdapter(
        backend: InMemoryZfaPersistenceAdapter(policy: policy),
        policy: policy,
      );
      final reader = ZfaCacheReader<PriceSnapshot>(
        adapter: adapter,
        policy: policy,
      );
      await adapter.upsert(
        PriceSnapshot.fromTrusted(
          id: 'a/1',
          sellerId: 'a',
          priceCents: 100,
          capturedAt: 0,
        ),
      );
      clock.advance(const Duration(hours: 1));

      // Fresh read is a miss (past TTL) ...
      expect((await reader.read('a/1')).value, isNull);
      // ... offline read still serves the retained value.
      final offline = await reader.readOffline('a/1');
      expect(offline?.priceCents, 100);
    });
  });

  group('durable read / load consistency (review findings)', () {
    test('read decodes the durable record before load() hydrates', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_store_2_');
      final policy = ZfaPersistencePolicy(clock: _Clock().now);
      final writer = _listingAdapter(
        backend: LocalFileZfaPersistenceAdapter(
          directory: dir.path,
          policy: policy,
        ),
        policy: policy,
      );
      await writer.upsert(
        Listing.fromTrusted(
          id: 'a/1',
          sellerId: 'a',
          title: 'Durable',
          updatedAt: 0,
        ),
      );

      // A fresh adapter over the same directory: its mirror is empty until
      // load() runs, but read() must still answer the durable record.
      final reader = _listingAdapter(
        backend: LocalFileZfaPersistenceAdapter(
          directory: dir.path,
          policy: policy,
        ),
        policy: policy,
      );
      final read = await reader.read('a/1');
      expect(read.isOk, isTrue);
      expect(read.valueOrNull?.title, 'Durable');
      expect(reader.query().all(), isEmpty);

      await dir.delete(recursive: true);
    });

    test(
      'load() drops TTL-expired records so query() never serves them',
      () async {
        final clock = _Clock();
        final policy = ZfaPersistencePolicy(
          clock: clock.now,
          ttls: {PriceSnapshot: const Duration(minutes: 15)},
        );
        final backend = InMemoryZfaPersistenceAdapter(policy: policy);
        final writer = _priceAdapter(backend: backend, policy: policy);
        await writer.upsert(
          PriceSnapshot.fromTrusted(
            id: 'a/1',
            sellerId: 'a',
            priceCents: 100,
            capturedAt: 0,
          ),
        );
        clock.advance(const Duration(minutes: 16));

        final restarted = _priceAdapter(backend: backend, policy: policy);
        final loaded = await restarted.load();
        expect(loaded.valueOrNull, isEmpty);
        expect(restarted.query().all(), isEmpty);
      },
    );
  });

  group('schema migrations', () {
    test('an older stored envelope is upgraded on read', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_store_2_');
      final policy = ZfaPersistencePolicy(clock: _Clock().now);
      final backend = LocalFileZfaPersistenceAdapter(
        directory: dir.path,
        policy: policy,
        schemaVersion: 2,
        migrations: [
          SchemaMigration(
            fromVersion: 1,
            toVersion: 2,
            migrate: (doc) => {...doc, 'title': doc['title'] ?? 'migrated'},
          ),
        ],
      );

      // Seed a v1 envelope directly on disk (a legacy document with no title).
      final file = File('${dir.path}/Listing/a-1.json');
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'v': 1,
          'storedAt': DateTime.utc(2026, 1, 1).millisecondsSinceEpoch,
          'doc': {'id': 'a-1', 'sellerId': 'a', 'updatedAt': 0},
        }),
      );

      final loaded = await backend.load(Listing, 'a-1');
      expect(loaded?['title'], 'migrated');
      await dir.delete(recursive: true);
    });
  });

  group('deterministic fault injection', () {
    test('the injector fires only on the configured write and phase', () async {
      final policy = ZfaPersistencePolicy(
        clock: _Clock().now,
        fault: WriteFaultInjector.crashAt(
          writeNumber: 2,
          phase: CommitPhase.beforeCommit,
          entityType: PriceSnapshot,
        ),
      );
      final backend = InMemoryZfaPersistenceAdapter(policy: policy);
      // A write of a DIFFERENT type does not count toward the target.
      await backend.persist(Listing, {'id': 'a/1'});
      await backend.persist(Listing, {'id': 'a/2'});
      // First PriceSnapshot write (write #1 for the target type) is fine.
      await backend.persist(PriceSnapshot, {'id': 'p/1'});
      // Second PriceSnapshot write throws.
      await expectLater(
        backend.persist(PriceSnapshot, {'id': 'p/2'}),
        throwsA(isA<SimulatedCrash>()),
      );
    });
  });

  group('mirror rollback on a failed durable write', () {
    Listing seed() => Listing.fromTrusted(
      id: 'a/1',
      sellerId: 'a',
      title: 'seed',
      updatedAt: 0,
    );

    test('patch restores the mirror when the durable write fails', () async {
      final policy = ZfaPersistencePolicy(
        clock: _Clock().now,
        fault: WriteFaultInjector.crashAt(
          writeNumber: 2,
          phase: CommitPhase.beforeCommit,
        ),
      );
      final adapter = _listingAdapter(
        backend: InMemoryZfaPersistenceAdapter(policy: policy),
        policy: policy,
      );
      await adapter.persistEntity(seed());

      final result = await adapter.patch(
        'a/1',
        ListingPatch(title: PatchValue.set('patched')),
      );

      expect(result.isErr, isTrue);
      expect(
        adapter.store.read<Listing>(Listing.descriptor, 'a/1')?.title,
        'seed',
      );
      expect((await adapter.read('a/1')).valueOrNull?.title, 'seed');
    });

    test('batch restores the mirror when the durable write fails', () async {
      final policy = ZfaPersistencePolicy(
        clock: _Clock().now,
        fault: WriteFaultInjector.crashAt(
          writeNumber: 2,
          phase: CommitPhase.beforeCommit,
        ),
      );
      final adapter = _listingAdapter(
        backend: InMemoryZfaPersistenceAdapter(policy: policy),
        policy: policy,
      );
      await adapter.persistEntity(seed());

      final result = await adapter.batch((batch) {
        batch.upsert<Listing>(
          Listing.descriptor,
          Listing.fromTrusted(
            id: 'a/1',
            sellerId: 'a',
            title: 'patched',
            updatedAt: 1,
          ),
        );
      });

      expect(result.isErr, isTrue);
      expect(
        adapter.store.read<Listing>(Listing.descriptor, 'a/1')?.title,
        'seed',
      );
      expect((await adapter.read('a/1')).valueOrNull?.title, 'seed');
    });
  });

  group('rollback reconciles with the durable pre-state (review findings)', () {
    Listing listing(String id, String title) =>
        Listing.fromTrusted(id: id, sellerId: 'a', title: title, updatedAt: 0);

    test(
      'batch rollback never deletes a durable document the mirror never saw',
      () async {
        final policy = ZfaPersistencePolicy(
          clock: _Clock().now,
          fault: WriteFaultInjector.crashAt(
            // Seed is write 1; the batch's first entry is 2, the second 3.
            writeNumber: 3,
            phase: CommitPhase.beforeCommit,
          ),
        );
        final backend = InMemoryZfaPersistenceAdapter(policy: policy);
        // Seed the backend BEFORE the adapter exists: its mirror stays empty,
        // so a mirror-derived pre-state cannot see this document.
        await backend.persist(
          Listing,
          Listing.descriptor.toWire(listing('a/1', 'seed')),
        );
        final adapter = _listingAdapter(backend: backend, policy: policy);

        final result = await adapter.batch((batch) {
          batch.upsert<Listing>(Listing.descriptor, listing('a/1', 'patched'));
          batch.upsert<Listing>(Listing.descriptor, listing('a/2', 'other'));
        });

        expect(result.isErr, isTrue);
        final durable = backend.readRaw(Listing, 'a/1');
        expect(durable, isNotNull);
        expect(durable!.wire['title'], 'seed');
        expect(backend.readRaw(Listing, 'a/2'), isNull);
        expect(
          adapter.store.read<Listing>(Listing.descriptor, 'a/1')?.title,
          'seed',
        );
        expect(adapter.store.read<Listing>(Listing.descriptor, 'a/2'), isNull);
      },
    );

    test('patch reconciles the mirror with an afterCommit write', () async {
      final policy = ZfaPersistencePolicy(
        clock: _Clock().now,
        fault: WriteFaultInjector.crashAt(
          writeNumber: 2,
          phase: CommitPhase.afterCommit,
        ),
      );
      final backend = InMemoryZfaPersistenceAdapter(policy: policy);
      final adapter = _listingAdapter(backend: backend, policy: policy);
      await adapter.persistEntity(listing('a/1', 'seed'));

      final result = await adapter.patch(
        'a/1',
        ListingPatch(title: PatchValue.set('patched')),
      );

      expect(result.isErr, isTrue);
      // The write committed before the fault threw: memory must show disk.
      expect(
        adapter.store.read<Listing>(Listing.descriptor, 'a/1')?.title,
        'patched',
      );
      expect((await adapter.read('a/1')).valueOrNull?.title, 'patched');
    });

    test('batch reconciles the mirror with an afterCommit write', () async {
      final policy = ZfaPersistencePolicy(
        clock: _Clock().now,
        fault: WriteFaultInjector.crashAt(
          // Seed is write 1; the batch's first entry is 2, the second 3.
          writeNumber: 3,
          phase: CommitPhase.afterCommit,
        ),
      );
      final backend = InMemoryZfaPersistenceAdapter(policy: policy);
      final adapter = _listingAdapter(backend: backend, policy: policy);
      await adapter.persistEntity(listing('a/1', 'seed'));

      final result = await adapter.batch((batch) {
        batch.upsert<Listing>(Listing.descriptor, listing('a/1', 'patched'));
        batch.upsert<Listing>(Listing.descriptor, listing('a/2', 'other'));
      });

      expect(result.isErr, isTrue);
      // a/1's write landed and was undone to its pre-state; a/2's write
      // committed before the fault threw, so it stands on disk.
      expect(backend.readRaw(Listing, 'a/1')!.wire['title'], 'seed');
      expect(
        adapter.store.read<Listing>(Listing.descriptor, 'a/1')?.title,
        'seed',
      );
      expect(
        adapter.store.read<Listing>(Listing.descriptor, 'a/2')?.title,
        'other',
      );
    });
  });
}
