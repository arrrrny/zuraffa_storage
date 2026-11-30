/// Deterministic fault injection for the persistence and artifact backends
/// (v8, STO-V8-000).
///
/// A [WriteFaultInjector] makes crash-safety testable without real crashes or
/// sleeps: it throws a [SimulatedCrash] at a configured **commit phase** of a
/// configured **write number**, optionally scoped to one entity [Type]. The
/// backends call [beforeWrite] immediately before they mutate state and
/// [afterCommit] immediately after the mutation is durable, so a
/// `beforeCommit` crash proves no partial write landed and an `afterCommit`
/// crash proves exactly one committed write landed.
library;

/// The point in a write at which a [WriteFaultInjector] may crash.
enum CommitPhase {
  /// Crash before the backend mutates state — nothing is written.
  beforeCommit,

  /// Crash after the backend has committed the write — the write stands.
  afterCommit,
}

/// The deterministic exception a [WriteFaultInjector] throws.
class SimulatedCrash implements Exception {
  /// Creates a crash with a human-readable [message].
  const SimulatedCrash(this.message);

  /// Why the simulated crash fired.
  final String message;

  @override
  String toString() => 'SimulatedCrash: $message';
}

/// A deterministic, stateful write-fault injector.
///
/// Arm it with [crashAt] and hand it to a [ZfaPersistencePolicy] or a
/// backend. It counts writes **per targeted type** (or globally when no
/// [entityType] is given) and throws a [SimulatedCrash] at the configured
/// [CommitPhase] of the configured 1-based write number. Every other write
/// passes through untouched, so a test can interleave unrelated writes without
/// disturbing the armed fault.
class WriteFaultInjector {
  /// Creates an injector. Prefer the [crashAt] factory.
  WriteFaultInjector({
    required this.writeNumber,
    required this.phase,
    this.entityType,
  }) : assert(writeNumber >= 1, 'writeNumber is 1-based');

  /// Arms a crash at [phase] of the [writeNumber]-th write, optionally only
  /// for writes of [entityType].
  factory WriteFaultInjector.crashAt({
    required int writeNumber,
    required CommitPhase phase,
    Type? entityType,
  }) => WriteFaultInjector(
    writeNumber: writeNumber,
    phase: phase,
    entityType: entityType,
  );

  /// The 1-based write number that crashes.
  final int writeNumber;

  /// The commit phase that crashes.
  final CommitPhase phase;

  /// The entity type the count is scoped to, or `null` for a global count.
  final Type? entityType;

  int _count = 0;

  /// Called by a backend immediately before it mutates state.
  ///
  /// Increments the per-type write counter and throws a [SimulatedCrash] when
  /// this write is the armed `beforeCommit` target.
  void beforeWrite(Type type) {
    if (entityType != null && entityType != type) return;
    _count++;
    if (phase == CommitPhase.beforeCommit && _count == writeNumber) {
      throw SimulatedCrash(
        'crash before commit on write #$writeNumber of <$type>',
      );
    }
  }

  /// Called by a backend immediately after it has committed a write.
  ///
  /// Throws a [SimulatedCrash] when the write that just committed is the armed
  /// `afterCommit` target. The write has already landed, so the crash proves
  /// the committed value stands.
  void afterCommit(Type type) {
    if (entityType != null && entityType != type) return;
    if (phase == CommitPhase.afterCommit && _count == writeNumber) {
      throw SimulatedCrash(
        'crash after commit on write #$writeNumber of <$type>',
      );
    }
  }
}
