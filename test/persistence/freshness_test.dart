import 'package:test/test.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

void main() {
  final now = DateTime.utc(2026, 12, 15, 12);
  StoredDocument storedAt(DateTime instant) =>
      StoredDocument(id: 'a/1', wire: const {}, storedAt: instant);

  group('classifyFreshness', () {
    test('an absent document is missing', () {
      expect(
        classifyFreshness(
          doc: null,
          ttl: const Duration(minutes: 15),
          now: now,
        ),
        Freshness.missing,
      );
    });

    test('a document with no ttl never expires', () {
      expect(
        classifyFreshness(
          doc: storedAt(now.subtract(const Duration(days: 999))),
          ttl: null,
          now: now,
        ),
        Freshness.fresh,
      );
    });

    test('a document exactly at its ttl is still fresh', () {
      expect(
        classifyFreshness(
          doc: storedAt(now.subtract(const Duration(minutes: 15))),
          ttl: const Duration(minutes: 15),
          now: now,
        ),
        Freshness.fresh,
      );
    });

    test('a document one microsecond past its ttl is stale', () {
      expect(
        classifyFreshness(
          doc: storedAt(
            now.subtract(const Duration(minutes: 15, microseconds: 1)),
          ),
          ttl: const Duration(minutes: 15),
          now: now,
        ),
        Freshness.stale,
      );
    });

    test('a document stored now is fresh', () {
      expect(
        classifyFreshness(doc: storedAt(now), ttl: Duration.zero, now: now),
        Freshness.fresh,
      );
    });

    test('a document inside its ttl is fresh', () {
      expect(
        classifyFreshness(
          doc: storedAt(now.subtract(const Duration(seconds: 1))),
          ttl: const Duration(minutes: 15),
          now: now,
        ),
        Freshness.fresh,
      );
    });

    test('a storedAt in the future (a backwards clock) is fresh', () {
      expect(
        classifyFreshness(
          doc: storedAt(now.add(const Duration(seconds: 1))),
          ttl: const Duration(minutes: 15),
          now: now,
        ),
        Freshness.fresh,
      );
    });
  });
}
