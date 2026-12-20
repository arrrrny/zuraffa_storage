/// S3/MinIO storage capability for Zuraffa (optional companion package).
///
/// Spec 1653-trim-heavy-deps (issue #1661): MinioClient and the MinIO
/// artifact hooks moved out of the core package. See the core CHANGELOG
/// for the migration map.
library;

export 'src/artifacts/artifact_hook.dart';
export 'src/artifacts/artifact_store.dart';
export 'src/documents/listing_document.dart';
export 'src/documents/price_snapshot_document.dart';
export 'src/documents/seller_scope.dart';
export 'src/data/providers/media_cache_provider.dart';
export 'src/minio_artifact_hook.dart';
export 'src/minio_client.dart';
export 'src/minio_upload_hook.dart';
export 'src/module/storage_module.dart';
export 'src/persistence/durable_store_adapter.dart';
export 'src/persistence/fault_injection.dart';
export 'src/persistence/freshness.dart';
export 'src/persistence/in_memory_persistence_adapter.dart';
export 'src/persistence/local_file_persistence_adapter.dart';
export 'src/persistence/schema_migration.dart';
export 'src/persistence/stored_document.dart';
export 'src/persistence/zfa_cache_reader.dart';
export 'src/persistence/zfa_freshness_adapter.dart';
export 'src/persistence/zfa_persistence_policy.dart';
