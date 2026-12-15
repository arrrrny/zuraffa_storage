import 'package:test/test.dart';
import 'package:zuraffa_storage/zuraffa_storage.dart';

void main() {
  group('MinIOUploadHook', () {
    test('fromParams defaults the client region to us-east-1', () {
      final hook = MinIOUploadHook.fromParams(
        endpoint: 'https://artifacts.zuzu.dev',
        accessKey: 'test-access-key',
        secretKey: 'test-secret-key',
        bucket: 'artifacts',
      );

      expect(hook.client.region, 'us-east-1');
      expect(hook.bucket, 'artifacts');
    });

    test('fromParams forwards an explicit region', () {
      final hook = MinIOUploadHook.fromParams(
        endpoint: 'https://artifacts.zuzu.dev',
        accessKey: 'test-access-key',
        secretKey: 'test-secret-key',
        bucket: 'artifacts',
        region: 'eu-central-1',
      );

      expect(hook.client.region, 'eu-central-1');
    });
  });
}
