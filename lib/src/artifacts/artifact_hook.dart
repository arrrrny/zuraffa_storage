/// The artifact-publishing capability: the artifact value object, the hook
/// port, and the priority-dispatching publisher.
///
/// v8 removed the framework-side `ArtifactPublisher` / `ArtifactHook` /
/// `ArtifactContext` (they lived in `package:zuraffa` up to 8.0.0-dev.1), so
/// the storage companion owns them now. The surface is a capability port, not
/// a service locator: a host constructs an [ArtifactPublisher], registers its
/// hooks, and injects it where artifacts are published. Every fallible call
/// takes the caller's [ZfaContext] as its trailing `context` argument and
/// answers a typed [Result] instead of throwing.
library;

import 'dart:typed_data';

import 'package:zuraffa_core/zuraffa_core.dart';

/// One artifact to publish: its identity, payload, content type and the
/// classification metadata a hook turns into an object key.
class ArtifactContext {
  /// Creates an artifact context.
  ///
  /// [data] is either a [String] (HTML, JSON, text) or a [Uint8List] (images,
  /// PDFs); [reason] groups artifacts by what happened (`failure`, `scan`,
  /// `debug`); [metadata] is free-form correlation data. [timestamp] defaults
  /// to the current UTC instant.
  ArtifactContext({
    required this.id,
    required this.data,
    required this.contentType,
    required this.reason,
    this.source,
    this.label,
    this.metadata = const <String, Object?>{},
    this.stackTrace,
    this.pathSegments = const <String>[],
    this.traceId,
    this.spanId,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now().toUtc();

  /// The entity id the artifact belongs to (the key's filename part).
  final String id;

  /// The payload: a [String] or a [Uint8List].
  final Object data;

  /// The payload's MIME type (e.g. `text/html; charset=utf-8`).
  final String contentType;

  /// What happened: `failure`, `scan`, `debug`, `success`, …
  final String reason;

  /// Which component produced the artifact.
  final String? source;

  /// What kind of artifact it is.
  final String? label;

  /// Free-form correlation data carried into the hook metadata.
  final Map<String, Object?> metadata;

  /// The stack trace of the failure this artifact documents, when any.
  final StackTrace? stackTrace;

  /// Extra key path segments injected between the label and the id.
  final List<String> pathSegments;

  /// The trace identity the artifact was produced under, when any.
  final String? traceId;

  /// The span identity the artifact was produced under, when any.
  final String? spanId;

  /// When the artifact was created (UTC).
  final DateTime timestamp;

  /// Whether [data] is a [String].
  bool get isText => data is String;

  /// Whether [data] is a [Uint8List].
  bool get isBinary => data is Uint8List;

  /// Whether the payload is HTML.
  bool get isHtml => contentType.startsWith('text/html');

  /// Whether the payload is an image.
  bool get isImage => contentType.startsWith('image/');

  /// The payload as a [String], or `null` when it is binary.
  String? get dataAsString => data is String ? data as String : null;

  /// The payload as bytes, or `null` when it is text.
  Uint8List? get dataAsBytes => data is Uint8List ? data as Uint8List : null;

  /// Reads [metadata] entry [name] as a [T], or `null` when absent or of
  /// another type.
  T? get<T>(String name) {
    final value = metadata[name];
    return value is T ? value : null;
  }
}

/// A hook that publishes artifacts of the kinds it accepts.
///
/// Implementations are registered on an [ArtifactPublisher]; the publisher
/// dispatches to them in ascending [priority] order (lower runs first).
abstract class ArtifactHook {
  /// Stable unique hook id; registering another hook with the same id
  /// replaces this one.
  String get id;

  /// Dispatch order: lower runs first. Defaults to `0`.
  int get priority => 0;

  /// Whether this hook wants [artifact]. Defaults to `true`.
  bool shouldPublish(ArtifactContext artifact) => true;

  /// Publishes [artifact]. Returns an [Err] carrying the typed failure when
  /// the upload could not be delivered; never throws.
  Future<Result<void, AppFailure>> onPublish(
    ArtifactContext artifact, {
    required ZfaContext context,
  });
}

/// The artifact publisher: a registry of [ArtifactHook]s with priority
/// dispatch.
///
/// Not a singleton: a host constructs one (or several, scoped per feature),
/// registers hooks on it, and injects it. [publish] runs every accepting hook
/// in priority order and reports the first typed failure while still running
/// the remaining hooks, so one misbehaving sink never blocks another.
class ArtifactPublisher {
  final Map<String, ArtifactHook> _hooks = <String, ArtifactHook>{};

  /// Registers [hook], replacing any hook with the same [ArtifactHook.id].
  void register(ArtifactHook hook) {
    _hooks[hook.id] = hook;
  }

  /// Removes the hook registered under [id]; returns whether one was there.
  bool unregister(String id) => _hooks.remove(id) != null;

  /// Removes every registered hook.
  void clear() => _hooks.clear();

  /// The registered hooks, in dispatch (ascending priority) order.
  List<ArtifactHook> get hooks {
    final hooks = _hooks.values.toList()
      ..sort((a, b) => a.priority.compareTo(b.priority));
    return List<ArtifactHook>.unmodifiable(hooks);
  }

  /// Publishes [artifact] to every accepting hook.
  ///
  /// Hooks run in priority order even after one fails; the returned failure
  /// is the first [Err] encountered, or `Ok(null)` when every hook accepted
  /// the artifact.
  Future<Result<void, AppFailure>> publish(
    ArtifactContext artifact, {
    required ZfaContext context,
  }) async {
    // A context that is already aborted (cancelled, past its deadline or out
    // of budget) is answered up front: no hook runs for work nobody wants.
    final abort = context.abortFailure;
    if (abort != null) return Result<void, AppFailure>.err(abort);
    AppFailure? firstFailure;
    for (final hook in hooks) {
      Result<void, AppFailure> result;
      try {
        // shouldPublish runs inside the guard too: a hook that throws there
        // must not abort dispatch for the other hooks.
        if (!hook.shouldPublish(artifact)) continue;
        result = await hook.onPublish(artifact, context: context);
      } on Object catch (error, stackTrace) {
        // One misbehaving hook never blocks another: its throw becomes a
        // typed failure and dispatch continues.
        result = Result<void, AppFailure>.err(
          AppFailure.from(error, stackTrace),
        );
      }
      if (result case Err(:final failure)) {
        firstFailure ??= failure;
      }
    }
    final failure = firstFailure;
    if (failure != null) return Result<void, AppFailure>.err(failure);
    return const Ok<void, AppFailure>(null);
  }

  /// Publishes [artifact] without awaiting the result.
  ///
  /// The returned future is the underlying publish; a caller that does not
  /// await it still gets the same dispatch, and a failure is not thrown into
  /// the zone.
  Future<Result<void, AppFailure>> publishFireAndForget(
    ArtifactContext artifact, {
    required ZfaContext context,
  }) {
    return publish(artifact, context: context);
  }
}
