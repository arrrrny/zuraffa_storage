import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_minio/io.dart';
import 'package:zuraffa_minio/minio.dart' as official;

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

/// A thin S3-compatible client over the maintained `zuraffa_minio` fork.
///
/// Implements [ObjectStoragePort]: every operation takes a [ZfaContext] and
/// answers a typed [Result], so a caller composes failures instead of
/// branching on booleans.
///
/// ## Usage
///
/// ```dart
/// final client = MinioClient(
///   endpoint: 'https://minio.myapp.com',
///   accessKey: 'minioadmin',
///   secretKey: 'minioadmin',
/// );
/// final context = ZfaContext.root();
/// await client.putObject(
///   bucket: 'scrape-failures',
///   key: 'task-123/failure.html',
///   data: '<html>...</html>',
///   contentType: 'text/html',
///   context: context,
/// );
/// client.close();
/// ```
class MinioClient implements ObjectStoragePort {
  static final Logger _logger = Logger('MinioClient');

  final official.Minio _delegate;

  /// Base endpoint URL (e.g. `http://localhost:9000`).
  final String endpoint;

  /// S3 access key (MinIO username).
  final String accessKey;

  /// S3 secret key (MinIO password).
  final String secretKey;

  /// AWS region string. MinIO defaults to `us-east-1`.
  final String region;

  /// Whether to use path-style addressing (`host/bucket/key`).
  final bool pathStyle;

  /// Creates a new MinIO client.
  ///
  /// - [endpoint] must include scheme and port, e.g. `http://localhost:9000`
  /// - [region] defaults to `us-east-1` which is MinIO's default
  /// - [pathStyle] defaults to `true` (required for MinIO)
  MinioClient({
    required this.endpoint,
    required this.accessKey,
    required this.secretKey,
    this.region = 'us-east-1',
    this.pathStyle = true,
  }) : _delegate =
           official.Minio.create(
             endPoint: _stripScheme(endpoint),
             accessKey: accessKey,
             secretKey: secretKey,
             region: region,
             useSSL: endpoint.startsWith('https'),
             pathStyle: pathStyle,
           ).getOrElse(
             () => throw ArgumentError.value(
               endpoint,
               'endpoint',
               'not a valid MinIO endpoint',
             ),
           );

  @override
  String get id => 'minio-object-storage';

  static String _stripScheme(String url) {
    return url.replaceFirst(RegExp(r'^https?://'), '');
  }

  /// Unwraps a typed MinIO [Result], rethrowing its [AppFailure].
  ///
  /// The enclosing [_guard] then handles it exactly like a transport error:
  /// the failure keeps its variant (it is already typed) and is logged with
  /// the operation name.
  static T _unwrap<T>(Result<T, AppFailure> result) =>
      result.fold((value) => value, (failure) => throw failure);

  /// Runs [body] under the caller's context and normalizes every error.
  Future<Result<T, AppFailure>> _guard<T>({
    required ZfaContext context,
    required String operation,
    required Future<T> Function() body,
  }) async {
    final abort = context.abortFailure;
    if (abort != null) return Result<T, AppFailure>.err(abort);
    try {
      final value = await body();
      context.throwIfCancelled();
      return Result<T, AppFailure>.ok(value);
    } on Object catch (error, stackTrace) {
      final failure = mapFailure(error, stackTrace, operation);
      _logger.warning('$operation failed: ${failure.message}');
      return Result<T, AppFailure>.err(failure);
    }
  }

  /// Maps a raw error onto the v8 failure vocabulary.
  ///
  /// Public for tests: the mapping is a pure function and the S3 error
  /// shapes it distinguishes are only constructible from outside the
  /// library.
  ///
  /// The S3 error code (and HTTP status) is what distinguishes an auth
  /// problem from a permission problem from a missing object; the transport
  /// error type names the network reason. The vendor's own code travels in
  /// [NetworkFailure.vendorCode] so a caller can branch without parsing a
  /// message.
  static AppFailure mapFailure(
    Object error,
    StackTrace stackTrace,
    String operation,
  ) {
    if (error is AppFailure) return error;
    if (error is ZfaContextAbortedException) return error.failure;
    if (error is TimeoutException) {
      return AppFailure.timeout(message: '$operation timed out: $error');
    }
    if (error is official.MinioAnonymousRequestError ||
        error is official.MinioAccessKeyRequiredError ||
        error is official.MinioSecretKeyRequiredError) {
      return AppFailure.unauthenticated(
        message: '$operation: $error',
        provider: 'minio',
      );
    }
    if (error is official.MinioRequestCancelledError) {
      return AppFailure.cancelled(message: '$operation cancelled: $error');
    }
    if (error is official.MinioS3Error) {
      final vendorCode = error.error?.code;
      final statusCode = error.response?.statusCode;
      final message = '$operation: ${error.error?.message ?? error.message}';
      // Check the credential codes BEFORE the status fallbacks: S3/MinIO
      // answer `InvalidAccessKeyId` and `SignatureDoesNotMatch` with HTTP
      // 403, so a 403-first branch would swallow them as policy denials.
      if (vendorCode == 'InvalidAccessKeyId' ||
          vendorCode == 'SignatureDoesNotMatch' ||
          statusCode == 401) {
        return AppFailure.unauthenticated(message: message, provider: 'minio');
      }
      if (vendorCode == 'AccessDenied' || statusCode == 403) {
        return AppFailure.policyDenied(message: message, code: vendorCode);
      }
      if (vendorCode == 'NoSuchKey' ||
          vendorCode == 'NoSuchBucket' ||
          statusCode == 404) {
        return AppFailure.notFound(message: message, code: vendorCode);
      }
      return AppFailure.network(
        message: message,
        statusCode: statusCode,
        reason: NetworkFailureReason.protocol,
        vendorCode: vendorCode,
      );
    }
    if (error is official.MinioInvalidBucketNameError ||
        error is official.MinioInvalidObjectNameError ||
        error is official.MinioInvalidArgumentError ||
        error is official.MinioExpiresParamError ||
        error is official.MinioInvalidDateError ||
        error is official.MinioInvalidPrefixError ||
        error is official.MinioIncorrectSizeError ||
        error is official.MinioInvalidXMLError ||
        error is official.MinioInvalidPortError ||
        error is official.MinioInvalidEndpointError) {
      return AppFailure.unexpected(
        message: '$operation: $error',
        code: 'minio.invalid_argument',
      );
    }
    if (error is SocketException) {
      return AppFailure.network(
        message: '$operation: $error',
        reason: NetworkFailureReason.connect,
        vendorCode: 'socket',
      );
    }
    if (error is HandshakeException) {
      return AppFailure.network(
        message: '$operation: $error',
        reason: NetworkFailureReason.tls,
        vendorCode: 'tls',
      );
    }
    if (error is HttpException) {
      return AppFailure.network(
        message: '$operation: $error',
        reason: NetworkFailureReason.protocol,
        vendorCode: 'http',
      );
    }
    if (error is FormatException) {
      return AppFailure.boundaryViolation(
        message: '$operation: malformed response: $error',
        violations: const <FieldViolation>[],
      );
    }
    if (error is official.MinioError) {
      return AppFailure.unexpected(
        message: '$operation: $error',
        code: 'minio.error',
      );
    }
    return AppFailure.from(error, stackTrace);
  }

  // ---------------------------------------------------------------------------
  // Bucket operations
  // ---------------------------------------------------------------------------

  @override
  Future<Result<bool, AppFailure>> bucketExists(
    String bucket, {
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'bucketExists($bucket)',
      body: () async => _unwrap(await _delegate.bucketExists(bucket)),
    );
  }

  /// Creates [bucket] when it does not exist yet.
  ///
  /// A create that fails because the bucket already exists is a success: the
  /// post-condition is "the bucket is there", not "this call made it".
  @override
  Future<Result<void, AppFailure>> ensureBucket(
    String bucket, {
    required ZfaContext context,
  }) async {
    final created = await _guard(
      context: context,
      operation: 'makeBucket($bucket)',
      body: () async => _unwrap(await _delegate.makeBucket(bucket, region)),
    );
    if (created case Ok()) return const Ok<void, AppFailure>(null);
    final exists = await bucketExists(bucket, context: context);
    if (exists case Ok(value: true)) return const Ok<void, AppFailure>(null);
    // The existence probe often carries the more informative failure (e.g.
    // an auth error); fall back to the create failure only when it answered
    // a plain `false`.
    final existsFailure = exists.errorOrNull;
    if (existsFailure != null) {
      return Result<void, AppFailure>.err(existsFailure);
    }
    return Result<void, AppFailure>.err(created.errorOrNull!);
  }

  /// Removes an empty bucket.
  Future<Result<void, AppFailure>> removeBucket(
    String bucket, {
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'removeBucket($bucket)',
      body: () async => _unwrap(await _delegate.removeBucket(bucket)),
    );
  }

  /// The region of [bucket].
  Future<Result<String?, AppFailure>> getBucketRegion(
    String bucket, {
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'getBucketRegion($bucket)',
      body: () async => _unwrap(await _delegate.getBucketRegion(bucket)),
    );
  }

  // ---------------------------------------------------------------------------
  // Object operations
  // ---------------------------------------------------------------------------

  @override
  Future<Result<void, AppFailure>> putObject({
    required String bucket,
    required String key,
    required String data,
    String contentType = 'application/octet-stream',
    Map<String, String>? metadata,
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'putObject($bucket/$key)',
      body: () async {
        final bytes = utf8.encode(data);
        _unwrap(
          await _delegate.putObject(
            bucket,
            key,
            Stream.value(Uint8List.fromList(bytes)),
            metadata: _withContentType(metadata, contentType),
          ),
        );
      },
    );
  }

  @override
  Future<Result<void, AppFailure>> putObjectBytes({
    required String bucket,
    required String key,
    required Uint8List bytes,
    String contentType = 'application/octet-stream',
    Map<String, String>? metadata,
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'putObjectBytes($bucket/$key)',
      body: () async => _unwrap(
        await _delegate.putObject(
          bucket,
          key,
          Stream.value(bytes),
          metadata: _withContentType(metadata, contentType),
        ),
      ),
    );
  }

  @override
  Future<Result<String?, AppFailure>> getObject(
    String bucket,
    String key, {
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'getObject($bucket/$key)',
      body: () async {
        final bytesBuilder = BytesBuilder(copy: false);
        try {
          final opened = await _delegate.getObject(bucket, key);
          if (opened.errorOrNull is NotFoundFailure) return null;
          final stream = _unwrap(opened);
          await for (final chunk in stream) {
            bytesBuilder.add(chunk);
          }
        } on official.MinioS3Error catch (error) {
          // A byte-stream error raised while the body is consumed is still
          // the raw MinioS3Error (zuraffa_minio's streamed-operation caveat):
          // when the object disappears between the open and the read, the
          // mid-stream NoSuchKey/404 keeps the missing-object contract.
          if (isMissingObject(error)) return null;
          rethrow;
        }
        return utf8.decode(bytesBuilder.takeBytes());
      },
    );
  }

  @override
  Future<Result<void, AppFailure>> deleteObject(
    String bucket,
    String key, {
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'deleteObject($bucket/$key)',
      body: () async => _unwrap(await _delegate.removeObject(bucket, key)),
    );
  }

  /// Deletes several objects in one request.
  Future<Result<void, AppFailure>> deleteObjects(
    String bucket,
    List<String> keys, {
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'deleteObjects($bucket)',
      body: () async => _unwrap(await _delegate.removeObjects(bucket, keys)),
    );
  }

  // ---------------------------------------------------------------------------
  // Object operations — file-based
  // ---------------------------------------------------------------------------

  /// Uploads a local file.
  Future<Result<void, AppFailure>> fPutObject({
    required String bucket,
    required String key,
    required String filePath,
    Map<String, String>? metadata,
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'fPutObject($bucket/$key)',
      body: () async => _unwrap(
        await _delegate.fPutObject(
          bucket,
          key,
          filePath,
          metadata: _sanitizeMetadata(metadata),
        ),
      ),
    );
  }

  /// Downloads an object to a local file.
  Future<Result<void, AppFailure>> fGetObject({
    required String bucket,
    required String key,
    required String filePath,
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'fGetObject($bucket/$key)',
      body: () async =>
          _unwrap(await _delegate.fGetObject(bucket, key, filePath)),
    );
  }

  // ---------------------------------------------------------------------------
  // Object metadata / copy
  // ---------------------------------------------------------------------------

  /// Stat of an object; `Ok(null)` when it does not exist.
  Future<Result<ObjectStat?, AppFailure>> statObject(
    String bucket,
    String key, {
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'statObject($bucket/$key)',
      body: () async {
        final statResult = await _delegate.statObject(bucket, key);
        if (statResult.errorOrNull is NotFoundFailure) return null;
        final stat = _unwrap(statResult);
        return ObjectStat(
          etag: stat.etag ?? '',
          size: stat.size ?? 0,
          lastModified: stat.lastModified,
          metadata:
              stat.metaData?.map((k, v) => MapEntry(k, v ?? '')) ??
              <String, String>{},
        );
      },
    );
  }

  /// Copies an object within or across buckets.
  Future<Result<void, AppFailure>> copyObject({
    required String srcBucket,
    required String srcKey,
    required String destBucket,
    required String destKey,
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'copyObject($srcBucket/$srcKey -> $destBucket/$destKey)',
      body: () async => _unwrap(
        await _delegate.copyObject(destBucket, destKey, '$srcBucket/$srcKey'),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Listing
  // ---------------------------------------------------------------------------

  @override
  Future<Result<List<ObjectInfo>, AppFailure>> listObjects(
    String bucket, {
    String? prefix,
    bool recursive = false,
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'listObjects($bucket)',
      body: () async {
        final results = <ObjectInfo>[];
        await for (final chunk in _delegate.listObjects(
          bucket,
          prefix: prefix ?? '',
          recursive: recursive,
        )) {
          for (final obj in _unwrap(chunk).objects) {
            results.add(
              ObjectInfo(
                key: obj.key ?? '',
                size: obj.size ?? 0,
                etag: obj.eTag ?? '',
                lastModified: obj.lastModified,
              ),
            );
          }
        }
        return results;
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Presigned URLs
  // ---------------------------------------------------------------------------

  @override
  Future<Result<String, AppFailure>> presignedGetObject(
    String bucket,
    String key, {
    int expires = 604800,
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'presignedGetObject($bucket/$key)',
      body: () async => _unwrap(
        await _delegate.presignedGetObject(bucket, key, expires: expires),
      ),
    );
  }

  @override
  Future<Result<String, AppFailure>> presignedPutObject(
    String bucket,
    String key, {
    int expires = 604800,
    required ZfaContext context,
  }) {
    return _guard(
      context: context,
      operation: 'presignedPutObject($bucket/$key)',
      body: () async => _unwrap(
        await _delegate.presignedPutObject(bucket, key, expires: expires),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  /// Closes the client.
  ///
  /// Releases the HTTP client the `zuraffa_minio` delegate owns; the delegate
  /// recreates one lazily on the next request, so a closed client stays usable.
  /// A client the caller injected into the delegate remains the caller's
  /// responsibility.
  @override
  void close() => _delegate.close();

  /// Whether [error] is the S3 "no such object" answer.
  ///
  /// `GET` answers `NoSuchKey` with a 404; a `HEAD` (`statObject`) has no
  /// body to carry a code, so the status is the only signal there.
  ///
  /// Public for tests, alongside [mapFailure].
  static bool isMissingObject(official.MinioS3Error error) {
    return error.error?.code == 'NoSuchKey' ||
        error.response?.statusCode == 404;
  }

  static const int _maxHeaderValueLength = 512;
  static const int _headerPreviewLength = 200;

  Map<String, String> _withContentType(
    Map<String, String>? metadata,
    String contentType,
  ) {
    final map = _sanitizeMetadata(metadata);
    map['Content-Type'] = _sanitizeHeaderValue(contentType);
    return map;
  }

  Map<String, String> _sanitizeMetadata(Map<String, String>? metadata) {
    final map = <String, String>{};
    if (metadata == null) return map;

    for (final entry in metadata.entries) {
      map[entry.key] = _sanitizeHeaderValue(entry.value);
    }

    return map;
  }

  String _sanitizeHeaderValue(String value) {
    final normalized = value.replaceAll(RegExp(r'[\r\n\t]+'), ' ').trim();
    if (normalized.isEmpty) return '';

    var isAscii = true;
    for (final codeUnit in normalized.codeUnits) {
      if (codeUnit < 32 || codeUnit > 126) {
        isAscii = false;
        break;
      }
    }

    if (isAscii && normalized.length <= _maxHeaderValueLength) {
      return normalized;
    }

    final buffer = <String>[];
    var previousWasSpace = false;
    for (final codeUnit in normalized.codeUnits) {
      String char;
      if (codeUnit == 13 || codeUnit == 10 || codeUnit == 9) {
        char = ' ';
      } else if (codeUnit >= 32 && codeUnit <= 126) {
        char = String.fromCharCode(codeUnit);
      } else {
        char = '?';
      }

      if (char == ' ') {
        if (previousWasSpace) continue;
        previousWasSpace = true;
      } else {
        previousWasSpace = false;
      }

      buffer.add(char);
      if (buffer.length >= _headerPreviewLength) {
        break;
      }
    }

    final preview = buffer.join().trim();
    return '[sanitized len=${normalized.length}] '
        '${normalized.length > _headerPreviewLength ? '$preview...' : preview}';
  }
}

// ---------------------------------------------------------------------------
// Data classes
// ---------------------------------------------------------------------------

/// Metadata/stat result from [MinioClient.statObject].
class ObjectStat {
  /// Creates an object stat.
  const ObjectStat({
    required this.etag,
    required this.size,
    required this.lastModified,
    required this.metadata,
  });

  /// The object's entity tag.
  final String etag;

  /// The object's size in bytes.
  final int size;

  /// When the object was last modified, when the server said.
  final DateTime? lastModified;

  /// The object's custom metadata.
  final Map<String, String> metadata;

  @override
  String toString() =>
      'ObjectStat(etag=$etag, size=$size, lastModified=$lastModified)';
}

/// Info about a listed object.
class ObjectInfo {
  /// Creates an object listing entry.
  const ObjectInfo({
    required this.key,
    required this.size,
    required this.etag,
    this.lastModified,
  });

  /// The object key.
  final String key;

  /// The object's size in bytes.
  final int size;

  /// The object's entity tag.
  final String etag;

  /// When the object was last modified, when the server said.
  final DateTime? lastModified;

  @override
  String toString() => 'ObjectInfo(key=$key, size=$size, etag=$etag)';
}
