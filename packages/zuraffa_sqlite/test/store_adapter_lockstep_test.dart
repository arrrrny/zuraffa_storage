// Tests for the SqliteStoreAdapter lockstep members (issue #16, v8 dev.41):
// compute-pool-backed decode, compareAndSet and watchQuery.

import 'dart:async';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_sqlite/zuraffa_sqlite.dart';

import 'support/product.dart';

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
  late Database db;
  late SqliteStoreAdapter<Product> adapter;

  setUp(() {
    db = sqlite3.openInMemory();
    final store = ZfaStore(
      registry: ZfaTypeRegistry(<ZorphyEntityDescriptor>[Product.descriptor]),
    );
    adapter = SqliteStoreAdapter<Product>(
      store,
      Product.descriptor,
      rows: SqliteStoreRows(database: db),
    );
  });

  tearDown(() async {
    await adapter.dispose();
    db.close();
  });

  Product product(int seed) => Product.fromTrusted(
    id: 'p-$seed',
    name: 'product-$seed',
    price: seed + 0.5,
  );

  group('decode', () {
    test('decodes inline without a compute pool', () async {
      final result = await adapter.decode(
        Product.descriptor.toWire(product(1)),
      );
      expect(result.valueOrNull?.id, 'p-1');
    });

    test('runs the same decode through an injected compute pool', () async {
      final pool = _RecordingPool();
      final raw = Product.descriptor.toWire(product(1));

      final result = await adapter.decode(raw, computePool: pool);

      expect(result.valueOrNull?.id, 'p-1');
      expect(pool.inputs, <Object?>[raw]);
    });

    test('propagates a pool failure', () async {
      final result = await adapter.decode(
        Product.descriptor.toWire(product(1)),
        computePool: const _FailingPool(),
      );
      expect(result.errorOrNull?.message, 'compute pool unavailable');
    });
  });

  group('compareAndSet', () {
    test('swaps and persists when the predicate accepts', () async {
      await adapter.upsert(product(1));

      final result = await adapter.compareAndSet(
        'p-1',
        (current) => current?.name == 'product-1',
        (current) => Product.fromTrusted(
          id: current!.id,
          name: 'renamed',
          price: current.price,
        ),
      );

      expect(result.valueOrNull?.name, 'renamed');
      expect((await adapter.read('p-1')).valueOrNull?.name, 'renamed');
      // The row driver carries the swap too.
      final rows = await SqliteStoreRows(database: db).rows('Product');
      expect(rows.single['name'], 'renamed');
    });

    test(
      'a racer over the same database cannot overwrite the winner',
      () async {
        await adapter.upsert(product(1));
        final rivalStore = ZfaStore(
          registry: ZfaTypeRegistry(<ZorphyEntityDescriptor>[
            Product.descriptor,
          ]),
        );
        final rival = SqliteStoreAdapter<Product>(
          rivalStore,
          Product.descriptor,
          rows: SqliteStoreRows(database: db),
        );

        // The rival never saw the row, so its hot store says the key is free.
        final result = await rival.compareAndSet(
          'p-1',
          (current) => current == null,
          (current) =>
              Product.fromTrusted(id: 'p-1', name: 'rival', price: 1.5),
        );

        expect(result.isOk, isTrue);
        expect(result.valueOrNull, isNull);
        final rows = await SqliteStoreRows(database: db).rows('Product');
        expect(rows.single['name'], 'product-1');
        expect((await rival.read('p-1')).valueOrNull?.name, 'product-1');
        await rival.dispose();
      },
    );

    test(
      'answers null and never calls next when the predicate refuses',
      () async {
        await adapter.upsert(product(1));

        final result = await adapter.compareAndSet(
          'p-1',
          (current) => false,
          (current) => fail('next must not run'),
        );

        expect(result.isOk, isTrue);
        expect(result.valueOrNull, isNull);
        expect((await adapter.read('p-1')).valueOrNull?.name, 'product-1');
      },
    );

    test('refuses a replacement keyed elsewhere', () async {
      await adapter.upsert(product(1));

      final result = await adapter.compareAndSet(
        'p-1',
        (current) => true,
        (current) => product(2),
      );

      expect(result.errorOrNull?.code, 'store.cas.key');
    });

    test('a throwing predicate answers store.cas.invalid', () async {
      final result = await adapter.compareAndSet(
        'p-1',
        (current) => throw StateError('bad predicate'),
        (current) => product(1),
      );

      expect(result.errorOrNull?.code, 'store.cas.invalid');
    });

    test('a failed row write rolls the hot store back', () async {
      await adapter.upsert(product(1));
      db.execute('DROP TABLE store_rows');

      final result = await adapter.compareAndSet(
        'p-1',
        (current) => true,
        (current) => Product.fromTrusted(
          id: current!.id,
          name: 'renamed',
          price: current.price,
        ),
      );

      expect(result.errorOrNull?.code, 'store.cas.unsupported');
      expect((await adapter.read('p-1')).valueOrNull?.name, 'product-1');
    });

    test(
      'a failed row write on a new key removes the hot-store value',
      () async {
        db.execute('DROP TABLE store_rows');

        final result = await adapter.compareAndSet(
          'p-9',
          (current) => current == null,
          (current) => product(9),
        );

        expect(result.errorOrNull?.code, 'store.cas.unsupported');
        expect((await adapter.read('p-9')).valueOrNull, isNull);
      },
    );
  });

  group('watchQuery', () {
    test('emits the current window and re-emits after a mutation', () async {
      await adapter.upsert(product(1));
      final events = <List<Product>>[];

      final subscription = adapter
          .watchQuery(adapter.query())
          .listen(events.add);
      await pumpEventQueue();
      expect(events, hasLength(1));

      await adapter.upsert(product(2));
      await pumpEventQueue();
      expect(events, hasLength(2));
      expect(events.last, hasLength(2));
      await subscription.cancel();
    });

    test('dispose closes a live query watch', () async {
      final done = Completer<void>();
      final subscription = adapter
          .watchQuery(adapter.query())
          .listen((_) {}, onDone: done.complete);
      await pumpEventQueue();

      await adapter.dispose();

      await done.future;
      await subscription.cancel();
    });
  });
}
