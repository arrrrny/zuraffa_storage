import 'package:test/test.dart';
import 'package:zuraffa_core/testing.dart';

/// The `package:test` adapter for the shared conformance harness: registration
/// and assertion delegate straight to the framework, so the suites under
/// `zuraffa_core/testing.dart` stay free of any test-runner dependency.
const ZfaConformanceHarness harness = ZfaConformanceHarness(
  group: group,
  test: test,
  expectEqual: expect,
  fail: fail,
  addTearDown: addTearDown,
);
