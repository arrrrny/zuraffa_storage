// Ported from package:zuraffa 8.0.0-dev.36
// (lib/src/infrastructure/durable/sqlite_durable_storage.dart) into
// zuraffa_sqlite, the native SQLite companion of zuraffa_core (issue #8).
//
// Split for issue #41: this file is the single library root. The
// implementation lives in cohesive `part` files under `sqlite_durable_storage/`
// (public class + task/idempotency/journal/outbox domains + the SQL/replay
// engine), so no public import path, exported symbol, API signature, or
// behavior changes.

import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';

part 'sqlite_durable_storage/storage.dart';
part 'sqlite_durable_storage/tasks.dart';
part 'sqlite_durable_storage/idempotency.dart';
part 'sqlite_durable_storage/journal.dart';
part 'sqlite_durable_storage/outbox.dart';
part 'sqlite_durable_storage/core.dart';
