# Workaround: `minio-client-endpoint-port`

## Why

- **Misfire**: `MinioClient(endpoint: 'http://127.0.0.1:<port>', ...)` throws `ArgumentError: Invalid argument (endpoint): not a valid MinIO endpoint` even though its doc comment explicitly specifies `endpoint` must include scheme and port (e.g., `http://localhost:9000`).
- **Root cause**: `lib/src/minio_client/minio_client_core.dart` only calls `_stripScheme(endpoint)` and passes the remaining `host:port` string directly as `endPoint:` to `official.Minio.create(...)`, without parsing out `port` and passing the separate `port:` parameter.
- **Tracking issue**: https://github.com/arrrrny/zuraffa_storage/issues/56

## What

- `example/bin/zuraffa_storage_example.dart` (`_runReq02`): passes `endpoint: 'http://127.0.0.1'` (no port) and runs the loopback S3 operations inside `HttpOverrides.runZoned` with a `connectionFactory` redirecting sockets to `server.port` (the same pattern used by `test/minio_client_wrapper_test.dart`).
- Prints `[WORKAROUND arrrrny/zuraffa_storage#56] REQ-02: ...` instead of `[PASS]`.

## Proper implementation plan

In `lib/src/minio_client/minio_client_core.dart`, parse `endpoint` via `Uri.parse`, extract `uri.host`, `uri.hasPort ? uri.port : null`, and `uri.scheme == 'https'`, and pass `port:` explicitly to `official.Minio.create(...)`. Add a unit test verifying `MinioClient(endpoint: 'http://127.0.0.1:<port>', ...)` works without `HttpOverrides`.

## Exit criteria

- `arrrrny/zuraffa_storage#56` is fixed and merged.
- `example/bin/zuraffa_storage_example.dart` passes `endpoint: server.endpoint` directly without `HttpOverrides.runZoned` and prints `[PASS] REQ-02`.
- Remove `.workarounds/minio-client-endpoint-port/workaround.md`.
