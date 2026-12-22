// Unit tests for MinioClient's failure mapping and missing-object contract.
//
// The typed zuraffa_minio surface answers every call with a Result and maps
// vendor errors to AppFailure before they reach the wrapper, so the raw
// MinioS3Error shapes mapFailure still classifies (a byte-stream error raised
// while the body is consumed) are built directly here.

import 'package:test/test.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import 'package:zuraffa_minio/zuraffa_minio.dart' as official;
import 'package:zuraffa_storage/zuraffa_storage.dart';

official.MinioS3Error _s3Error(String code) => official.MinioS3Error(
  'S3 said $code',
  official.Error.fromTrusted(code: code, message: 'S3 said $code'),
);

void main() {
  final stackTrace = StackTrace.current;
  AppFailure map(Object error) =>
      MinioClient.mapFailure(error, stackTrace, 'op');

  group('S3 error mapping', () {
    test('InvalidAccessKeyId maps to UnauthenticatedFailure', () {
      expect(
        map(_s3Error('InvalidAccessKeyId')),
        isA<UnauthenticatedFailure>(),
      );
    });

    test('SignatureDoesNotMatch maps to UnauthenticatedFailure', () {
      expect(
        map(_s3Error('SignatureDoesNotMatch')),
        isA<UnauthenticatedFailure>(),
      );
    });

    test('a raw mid-stream AccessDenied maps to PolicyDeniedFailure', () {
      // The live delegate classifies by HTTP status and answers
      // UnauthenticatedFailure for a 403; this raw shape only survives a
      // byte-stream error raised while the body is consumed.
      expect(map(_s3Error('AccessDenied')), isA<PolicyDeniedFailure>());
    });

    test('the vendor-typed 403 failure is propagated unchanged', () {
      final failure = AppFailure.unauthenticated(
        message: 'AccessDenied',
        code: 's3.403',
      );
      expect(map(failure), same(failure));
    });

    test('NoSuchKey maps to NotFoundFailure', () {
      expect(map(_s3Error('NoSuchKey')), isA<NotFoundFailure>());
    });

    test('NoSuchBucket maps to NotFoundFailure', () {
      expect(map(_s3Error('NoSuchBucket')), isA<NotFoundFailure>());
    });

    test('an unclassified S3 code is a protocol network failure', () {
      final failure = map(_s3Error('InternalError'));
      expect(failure, isA<NetworkFailure>());
      expect((failure as NetworkFailure).reason, NetworkFailureReason.protocol);
      expect(failure.vendorCode, 'InternalError');
    });

    test(
      'an S3 error with no code or response is still a protocol failure',
      () {
        expect(map(official.MinioS3Error('boom')), isA<NetworkFailure>());
      },
    );
  });

  group('missing object', () {
    test('a NoSuchKey error is recognized', () {
      expect(MinioClient.isMissingObject(_s3Error('NoSuchKey')), isTrue);
    });

    test('an S3 error without a response is not a missing object', () {
      expect(
        MinioClient.isMissingObject(official.MinioS3Error('boom')),
        isFalse,
      );
    });

    test('a 403 AccessDenied is not a missing object', () {
      expect(MinioClient.isMissingObject(_s3Error('AccessDenied')), isFalse);
    });
  });
}
