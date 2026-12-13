/// A single schema migration step for the persistence backends
/// (v8, STO-V8-000).
///
/// A [SchemaMigration] upgrades a stored document wire map from [fromVersion]
/// to [toVersion]. The local-file backend stamps every record with the schema
/// version it was written under and, on read, runs the registered migrations in
/// ascending version order until the record reaches the backend's current
/// [LocalFileZfaPersistenceAdapter.schemaVersion]. A migration is pure: it
/// returns the upgraded map and never mutates its input.
library;

/// Upgrades a stored document wire map from one schema version to the next.
typedef DocumentMigration = Map<String, Object?> Function(
  Map<String, Object?> document,
);

/// One version-to-version migration step.
class SchemaMigration {
  /// Creates a migration from [fromVersion] to [toVersion] via [migrate].
  const SchemaMigration({
    required this.fromVersion,
    required this.toVersion,
    required this.migrate,
  });

  /// The schema version this step upgrades FROM.
  final int fromVersion;

  /// The schema version this step upgrades TO.
  final int toVersion;

  /// The pure upgrade function.
  final DocumentMigration migrate;
}
