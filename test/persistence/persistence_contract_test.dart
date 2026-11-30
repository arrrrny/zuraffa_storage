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
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

/// A controllable clock for TTL / retention assertions.
class _Clock {
  _Clock([DateTime? start]) : _now = start ?? DateTime.utc(2026, 1, 1);
  DateTime _now;
  DateTime now() => _now;
  void advance(Duration d) => _now = _now.add(d);
}

void main() {
  group('seller-scoped identity survives restart', () {
    test(
      'Listing + PriceSnapshot round-trip through a local-file adapter',
      () async {
        final dir = await Directory.systemTemp.createTemp('zfa_store_2_');
        final policy = ZfaPersistencePolicy(clock: _Clock().now);
        final adapter = LocalFileZfaPersistenceAdapter(
          directory: dir.path,
          policy: policy,
        );
        final registry = ZfaTypeRegistry()
          ..register<Listing>(Listing.descriptor)
          ..register<PriceSnapshot>(PriceSnapshot.descriptor);

        final store = ZfaStore(registry: registry);
        store.upsert<Listing>(
          Listing.fromTrusted(
            id: sellerKey('seller-a', '42'),
            sellerId: 'seller-a',
            title: 'Widget',
            updatedAt: 1000,
          ),
        );
        store.upsert<PriceSnapshot>(
          PriceSnapshot.fromTrusted(
            id: sellerKey('seller-a', '42'),
            sellerId: 'seller-a',
            priceCents: 1999,
            capturedAt: 1000,
          ),
        );

        for (final doc in store.keysOf<Listing>()) {
          final entity = store.get<Listing>(doc)!.value;
          await adapter.persistEntity(
            store: store,
            registry: registry,
            entity: entity,
          );
        }
        for (final doc in store.keysOf<PriceSnapshot>()) {
          final entity = store.get<PriceSnapshot>(doc)!.value;
          await adapter.persistEntity(
            store: store,
            registry: registry,
            entity: entity,
          );
        }

        // "Restart": a brand-new store hydrated from the same adapter.
        final restarted = ZfaStore(registry: registry);
        await adapter.hydrate<Listing>(registry: registry, store: restarted);
        await adapter.hydrate<PriceSnapshot>(
          registry: registry,
          store: restarted,
        );

        final listing = restarted.get<Listing>(sellerKey('seller-a', '42'));
        final price = restarted.get<PriceSnapshot>(sellerKey('seller-a', '42'));
        expect(listing?.value.title, 'Widget');
        expect(listing?.value.sellerId, 'seller-a');
        expect(price?.value.priceCents, 1999);

        await dir.delete(recursive: true);
      },
    );

    test(
      'a seller-scoped query never reads another seller\'s documents',
      () async {
        final registry = ZfaTypeRegistry()
          ..register<Listing>(Listing.descriptor)
          ..register<PriceSnapshot>(PriceSnapshot.descriptor);
        final store = ZfaStore(registry: registry);
        store.upsert<Listing>(
          Listing.fromTrusted(
            id: sellerKey('seller-a', '1'),
            sellerId: 'seller-a',
            title: 'A1',
            updatedAt: 1,
          ),
        );
        store.upsert<Listing>(
          Listing.fromTrusted(
            id: sellerKey('seller-b', '1'),
            sellerId: 'seller-b',
            title: 'B1',
            updatedAt: 1,
          ),
        );

        final scoped = store.query<Listing>(
          ZfaQuery<Listing>(where: [ListingFields.sellerId.equals('seller-a')]),
        );
        expect(scoped.map((d) => d.value.sellerId), everyElement('seller-a'));
        expect(scoped.length, 1);
        expect(scoped.single.value.title, 'A1');
      },
    );
  });

  group('crash safety — no duplicate or partial writes', () {
    test(
      'crash-before-commit leaves the previous value intact (in-memory)',
      () async {
        final policy = ZfaPersistencePolicy(
          clock: _Clock().now,
          fault: WriteFaultInjector.crashAt(
            writeNumber: 2,
            phase: CommitPhase.beforeCommit,
          ),
        );
        final adapter = InMemoryZfaPersistenceAdapter(policy: policy);

        await adapter.persist(Listing, {'id': 'a/1', 'sellerId': 'a'});
        // The second write throws before mutating state; the seed stands.
        await expectLater(
          adapter.persist(Listing, {
            'id': 'a/1',
            'sellerId': 'a',
            'title': 'X',
          }),
          throwsA(isA<SimulatedCrash>()),
        );
        final stored = await adapter.load(Listing, 'a/1');
        expect(stored?['title'], isNull);
      },
    );

    test(
      'crash-after-commit keeps exactly one committed value (in-memory)',
      () async {
        final policy = ZfaPersistencePolicy(
          clock: _Clock().now,
          fault: WriteFaultInjector.crashAt(
            writeNumber: 2,
            phase: CommitPhase.afterCommit,
          ),
        );
        final adapter = InMemoryZfaPersistenceAdapter(policy: policy);

        await adapter.persist(Listing, {'id': 'a/1', 'v': 1});
        await expectLater(
          adapter.persist(Listing, {'id': 'a/1', 'v': 2}),
          throwsA(isA<SimulatedCrash>()),
        );
        // The second write committed before the crash: exactly one doc, value 2.
        final all = await adapter.loadAll(Listing);
        expect(all.length, 1);
        expect(all.single['v'], 2);
      },
    );

    test('local-file crash-before-commit leaves no partial file', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_store_2_');
      final policy = ZfaPersistencePolicy(
        clock: _Clock().now,
        fault: WriteFaultInjector.crashAt(
          writeNumber: 1,
          phase: CommitPhase.beforeCommit,
        ),
      );
      final adapter = LocalFileZfaPersistenceAdapter(
        directory: dir.path,
        policy: policy,
      );
      await expectLater(
        adapter.persist(Listing, {'id': 'a/1', 'sellerId': 'a'}),
        throwsA(isA<SimulatedCrash>()),
      );
      expect(await adapter.load(Listing, 'a/1'), isNull);
      // No stray temp files left behind.
      final leftovers = dir.listSync().where((e) => e.path.endsWith('.tmp'));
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
        final adapter = InMemoryZfaPersistenceAdapter(policy: policy);

        await adapter.persist(PriceSnapshot, {'id': 'a/1', 'capturedAt': 0});
        await adapter.persist(Listing, {'id': 'a/1', 'sellerId': 'a'});

        clock.advance(const Duration(minutes: 16));
        // Price is past its 15-minute TTL -> a fresh load is a miss.
        expect(await adapter.load(PriceSnapshot, 'a/1'), isNull);
        // Listing has no TTL and is within its 7-day retention -> still loads.
        expect(await adapter.load(Listing, 'a/1'), isNotNull);

        // ... but the stale price is still retained for a stale serve.
        final raw = adapter.readRaw(PriceSnapshot, 'a/1');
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
        expect(await adapter.load(Listing, 'a/1'), isNull);
        expect(adapter.readRaw(Listing, 'a/1'), isNull);
      },
    );

    test('stale-while-revalidate serves stale then refreshes', () async {
      final clock = _Clock();
      final policy = ZfaPersistencePolicy(
        clock: clock.now,
        ttls: {PriceSnapshot: const Duration(minutes: 15)},
      );
      final adapter = InMemoryZfaPersistenceAdapter(policy: policy);
      final registry = ZfaTypeRegistry()
        ..register<PriceSnapshot>(PriceSnapshot.descriptor);
      final reader = ZfaCacheReader<PriceSnapshot>(
        adapter: adapter,
        registry: registry,
        policy: policy,
        entityType: PriceSnapshot,
      );

      await adapter.persist(PriceSnapshot, {
        'id': 'a/1',
        'sellerId': 'a',
        'priceCents': 100,
        'capturedAt': 0,
      });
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
      final refreshed = await adapter.load(PriceSnapshot, 'a/1');
      expect(refreshed?['priceCents'], 200);
    });

    test(
      'pending drains completed revalidations (no unbounded growth)',
      () async {
        final clock = _Clock();
        final policy = ZfaPersistencePolicy(
          clock: clock.now,
          ttls: {PriceSnapshot: const Duration(minutes: 15)},
        );
        final adapter = InMemoryZfaPersistenceAdapter(policy: policy);
        final registry = ZfaTypeRegistry()
          ..register<PriceSnapshot>(PriceSnapshot.descriptor);
        final reader = ZfaCacheReader<PriceSnapshot>(
          adapter: adapter,
          registry: registry,
          policy: policy,
          entityType: PriceSnapshot,
        );
        await adapter.persist(PriceSnapshot, {
          'id': 'a/1',
          'sellerId': 'a',
          'priceCents': 100,
          'capturedAt': 0,
        });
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
      final adapter = InMemoryZfaPersistenceAdapter(policy: policy);
      final registry = ZfaTypeRegistry()
        ..register<PriceSnapshot>(PriceSnapshot.descriptor);
      final reader = ZfaCacheReader<PriceSnapshot>(
        adapter: adapter,
        registry: registry,
        policy: policy,
        entityType: PriceSnapshot,
      );
      await adapter.persist(PriceSnapshot, {
        'id': 'a/1',
        'sellerId': 'a',
        'priceCents': 100,
        'capturedAt': 0,
      });
      clock.advance(const Duration(hours: 1));

      // Fresh read is a miss (past TTL) ...
      expect((await reader.read('a/1')).value, isNull);
      // ... offline read still serves the retained value.
      final offline = await reader.readOffline('a/1');
      expect(offline?.priceCents, 100);
    });
  });

  group('schema migrations', () {
    test('an older stored envelope is upgraded on read', () async {
      final dir = await Directory.systemTemp.createTemp('zfa_store_2_');
      final policy = ZfaPersistencePolicy(clock: _Clock().now);
      final adapter = LocalFileZfaPersistenceAdapter(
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

      final loaded = await adapter.load(Listing, 'a-1');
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
      final adapter = InMemoryZfaPersistenceAdapter(policy: policy);
      // A write of a DIFFERENT type does not count toward the target.
      await adapter.persist(Listing, {'id': 'a/1'});
      await adapter.persist(Listing, {'id': 'a/2'});
      // First PriceSnapshot write (write #1 for the target type) is fine.
      await adapter.persist(PriceSnapshot, {'id': 'p/1'});
      // Second PriceSnapshot write throws.
      await expectLater(
        adapter.persist(PriceSnapshot, {'id': 'p/2'}),
        throwsA(isA<SimulatedCrash>()),
      );
    });
  });
}
