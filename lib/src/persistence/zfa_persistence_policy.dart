/// Configuration for the v8 persistence backends (v8, STO-V8-000).
///
/// A [ZfaPersistencePolicy] carries the three things the issue requires the
/// persistence boundary to support without hardcoding a global interval:
///
/// - an **injected clock** ([clock]) — TTL and retention are evaluated against
///   it, so tests advance time virtually instead of sleeping;
/// - **per-document freshness** ([ttls]) — a per-type time-to-live after which
///   a [ZfaPersistenceAdapter.load] reads as a miss (the stale value may still
///   be retained for a stale serve);
/// - **per-document retention** ([retentions]) — an independent per-type
///   horizon after which the document is purged entirely.
///
/// A type absent from [ttls] never expires (freshness is unbounded); a type
/// absent from [retentions] is retained indefinitely. The two maps are
/// independent, so a short price TTL can coexist with a long listing retention
/// (the issue's 15-minute price TTL + independently configured listing
/// retention).
library;

import 'fault_injection.dart';

/// The injected clock, freshness and retention configuration for a backend.
class ZfaPersistencePolicy {
  /// Creates a policy.
  ///
  /// [clock] defaults to [DateTime.now] (UTC). [ttls] and [retentions] are
  /// per-type; a missing entry means "no expiry" / "retain forever"
  /// respectively. [fault] arms deterministic crash injection.
  ZfaPersistencePolicy({
    DateTime Function()? clock,
    Map<Type, Duration> ttls = const <Type, Duration>{},
    Map<Type, Duration> retentions = const <Type, Duration>{},
    this.fault,
  }) : _clock = clock ?? (() => DateTime.now().toUtc()),
       _ttls = Map<Type, Duration>.unmodifiable(ttls),
       _retentions = Map<Type, Duration>.unmodifiable(retentions);

  final DateTime Function() _clock;
  final Map<Type, Duration> _ttls;
  final Map<Type, Duration> _retentions;

  /// The deterministic write-fault injector, or `null` when none is armed.
  final WriteFaultInjector? fault;

  /// The current time from the injected clock.
  DateTime now() => _clock();

  /// The freshness TTL for [type], or `null` when it never expires.
  Duration? ttl(Type type) => _ttls[type];

  /// The retention horizon for [type], or `null` when it is retained forever.
  Duration? retention(Type type) => _retentions[type];
}
