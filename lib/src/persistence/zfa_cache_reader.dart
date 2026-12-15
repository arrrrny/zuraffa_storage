/// Freshness-aware reads — fresh / stale-while-revalidate / offline — over a
/// durable adapter (v8, STO-V8-000).
///
/// A [ZfaCacheReader] decodes retained records through the registered
/// descriptor's trust-boundary codec and classifies them against the policy's
/// per-type TTL, so a caller can express the three read modes the issue names
/// without re-deriving freshness each time:
///
/// - [read] — a TTL-respecting read: [Freshness.fresh] serves the value,
///   [Freshness.stale] / [Freshness.missing] serve `null` (use [readOffline] or
///   [staleWhileRevalidate] to act on a stale value);
/// - [readOffline] — an offline read: the retained value regardless of TTL (a
///   stale-but-present document still answers);
/// - [staleWhileRevalidate] — serve the retained value immediately (fresh or
///   stale) and refresh it in the background through `revalidate`, persisting
///   the fresh value. A missing document degrades to a synchronous fetch.
library;

import 'dart:async';

import 'package:zorphy_annotation/zorphy_annotation.dart';

import 'durable_store_adapter.dart';
import 'freshness.dart';
import 'stored_document.dart';
import 'zfa_persistence_policy.dart';

/// A value served by [ZfaCacheReader.staleWhileRevalidate].
class ServedRead<T> {
  /// Creates a served read.
  const ServedRead({required this.value, required this.freshness});

  /// The value served to the caller (the retained value, possibly stale).
  final T? value;

  /// How fresh the served value was when it was served.
  final Freshness freshness;
}

/// Decodes and classifies retained records for one entity type [T].
class ZfaCacheReader<T extends ZorphyEntityBase> {
  /// Creates a reader over [adapter], classified against [policy].
  ZfaCacheReader({
    required RetainedReader<T> adapter,
    required ZfaPersistencePolicy policy,
  }) : _adapter = adapter, // ignore: prefer_initializing_formals
       // ignore: prefer_initializing_formals -- a named parameter cannot be private.
       _policy = policy;

  final RetainedReader<T> _adapter;
  final ZfaPersistencePolicy _policy;
  final List<Future<void>> _pending = <Future<void>>[];

  /// Completes once every background revalidation started so far has settled.
  ///
  /// A test awaits this to observe the effect of a [staleWhileRevalidate]
  /// refresh deterministically, without a real delay.
  Future<void> get pending => Future.wait<void>(_pending);

  /// A TTL-respecting read: the value when [Freshness.fresh], else `null`.
  Future<ServedRead<T?>> read(String id) async {
    final doc = _adapter.readRetained(id);
    final freshness = classifyFreshness(
      doc: doc,
      ttl: _policy.ttl(T),
      now: _policy.now(),
    );
    if (freshness != Freshness.fresh || doc == null) {
      return ServedRead<T?>(value: null, freshness: freshness);
    }
    return ServedRead<T?>(value: _decode(doc), freshness: freshness);
  }

  /// An offline read: the retained value regardless of TTL, or `null` when
  /// nothing is retained.
  Future<T?> readOffline(String id) async {
    final doc = _adapter.readRetained(id);
    if (doc == null) return null;
    return _decode(doc);
  }

  /// Serves the retained value immediately and refreshes it in the background.
  ///
  /// A missing document degrades to a synchronous [revalidate] (whose result
  /// is persisted). A fresh document is served without a refresh. A stale
  /// document is served at once and [revalidate] runs in the background; its
  /// fresh value is persisted and the in-flight future is observable through
  /// [pending]. A background [revalidate] failure is swallowed — the served
  /// stale value stays authoritative.
  Future<ServedRead<T?>> staleWhileRevalidate(
    String id, {
    required Future<T> Function() revalidate,
  }) async {
    final doc = _adapter.readRetained(id);
    final freshness = classifyFreshness(
      doc: doc,
      ttl: _policy.ttl(T),
      now: _policy.now(),
    );

    if (doc == null) {
      final fresh = await revalidate();
      await _persist(fresh);
      return ServedRead<T?>(value: fresh, freshness: Freshness.missing);
    }

    if (freshness == Freshness.fresh) {
      return ServedRead<T?>(value: _decode(doc), freshness: freshness);
    }

    // Stale: serve now, refresh in the background.
    final future = _refresh(revalidate);
    // Drain the future once it settles so a long-lived reader does not
    // accumulate one completed future per stale read (and `pending` does not
    // re-await all history).
    _pending.add(future.whenComplete(() => _pending.remove(future)));
    return ServedRead<T?>(value: _decode(doc), freshness: freshness);
  }

  Future<void> _refresh(Future<T> Function() revalidate) async {
    try {
      final fresh = await revalidate();
      await _persist(fresh);
    } on Object {
      // Background failures are non-authoritative: the stale value stands.
    }
  }

  Future<void> _persist(T entity) => _adapter.persistEntity(entity);

  T? _decode(StoredDocument doc) {
    return switch (_adapter.descriptor.fromWire(doc.wire)) {
      BoundaryOk<T>(:final value) => value,
      _ => null,
    };
  }
}
