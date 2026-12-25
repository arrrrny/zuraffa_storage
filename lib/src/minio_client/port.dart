part of 'package:zuraffa_storage/src/minio_client.dart';

/// The object-storage capability port this package exposes (v8).
///
/// Every fallible method takes the caller's [ZfaContext] as its trailing
/// `context` argument (the `ZFA006` context-last convention) and answers a
/// typed [Result] instead of throwing. The `zuraffa_minio` delegate classifies
/// S3 answers by HTTP status before the wrapper sees them: 401 and 403 become
/// [UnauthenticatedFailure] (a 403 `AccessDenied` included), 404
/// [NotFoundFailure], 429 [RateLimitFailure] and 5xx [StorageFailure];
/// transport errors become [NetworkFailure] (`reason` + `vendorCode`), and
/// deadlines [TimeoutFailure]. That typed failure is propagated unchanged and
/// carries no operation name — the wrapper's warning log names the operation.
/// [MinioClient.mapFailure]'s S3-code-aware mapping ([PolicyDeniedFailure] for
/// a raw `AccessDenied`, for instance) applies only to the raw
/// `MinioS3Error`s a byte stream can still raise while its body is consumed.
/// [getObject] and [statObject] answer `Ok(null)` for a missing object instead
/// of an error.
abstract interface class ObjectStoragePort {
  /// Stable port identifier.
  String get id;

  /// Whether [bucket] exists.
  Future<Result<bool, AppFailure>> bucketExists(
    String bucket, {
    required ZfaContext context,
  });

  /// Creates [bucket] when it does not exist yet.
  Future<Result<void, AppFailure>> ensureBucket(
    String bucket, {
    required ZfaContext context,
  });

  /// Uploads a string payload.
  Future<Result<void, AppFailure>> putObject({
    required String bucket,
    required String key,
    required String data,
    String contentType = 'application/octet-stream',
    Map<String, String>? metadata,
    required ZfaContext context,
  });

  /// Uploads raw bytes.
  Future<Result<void, AppFailure>> putObjectBytes({
    required String bucket,
    required String key,
    required Uint8List bytes,
    String contentType = 'application/octet-stream',
    Map<String, String>? metadata,
    required ZfaContext context,
  });

  /// Reads an object as a string; `Ok(null)` when it does not exist.
  Future<Result<String?, AppFailure>> getObject(
    String bucket,
    String key, {
    required ZfaContext context,
  });

  /// Deletes one object.
  Future<Result<void, AppFailure>> deleteObject(
    String bucket,
    String key, {
    required ZfaContext context,
  });

  /// Lists objects under [prefix].
  Future<Result<List<ObjectInfo>, AppFailure>> listObjects(
    String bucket, {
    String? prefix,
    bool recursive = false,
    required ZfaContext context,
  });

  /// Mints a presigned GET URL.
  Future<Result<String, AppFailure>> presignedGetObject(
    String bucket,
    String key, {
    int expires = 604800,
    required ZfaContext context,
  });

  /// Mints a presigned PUT URL.
  Future<Result<String, AppFailure>> presignedPutObject(
    String bucket,
    String key, {
    int expires = 604800,
    required ZfaContext context,
  });

  /// Releases the client's resources.
  void close();
}
