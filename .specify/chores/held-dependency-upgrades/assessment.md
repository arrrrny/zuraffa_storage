# Chore Assessment: held dependency upgrades after 8.0.0-dev.47

- **Slug**: held-dependency-upgrades
- **Created**: 2026-12-17
- **Source**: https://github.com/arrrrny/zuraffa_storage/issues/21
- **Verdict**: in scope
- **Size**: small

## Report (verbatim or summarized)

The 8.0.0-dev.47 pre-release survey (`dart pub outdated`) found 18 packages
whose declared constraint (or a transitive pin) refused an available upgrade:
17 marked **Resolvable** (`_fe_analyzer_shared`, `analyzer`, `build_runner`,
`built_collection`, `built_value`, `cli_util`, `coverage`, `http`,
`http_parser`, `native_toolchain_c`, `package_config`, `petitparser`,
`shelf_packages_handler`, `shelf_static`, `test`, `test_api`, `test_core`) and
`xml` **Latest-only** (intentionally overridden fleet-wide to 7.1.0).

## Summary

Take the upgrades the 8.0.0-dev.47 release did not take: resolve the committed
lockfile to the newest versions the constraints allow, realign the declared
constraints to what resolved, and keep the policy-pinned `xml` override.
Maintenance only: no runtime behavior is added or changed on purpose.

## Constitution Check

`.specify/memory/constitution.md` is the unscaffolded template (placeholder
principles only), so no project-specific principle constrains this chore. The
repo `AGENTS.md` dependency rules govern: the lockfile is committed and is the
pin (never deleted), and declared constraints are aligned to what resolved.

## Affected Paths

- `pubspec.yaml` / `packages/zuraffa_sqlite/pubspec.yaml` — direct constraint
  alignment (`test`, `build_runner`, `zuraffa_core`).
- `pubspec.lock` — the resolved upgrade set (the deliverable).
- `.dart_tool/package_config.json`, `.dart_tool/package_graph.json` — the
  resolved root package config is tracked on purpose.
- `api.txt` — public-API golden: the resolved `zorphy_annotation` 3.9.6 shows
  `ZorphyBoundedWireEncodable` on the generated entity surface, and the golden
  records the runtime dependency constraints.

## Proposed Approach

**Preferred**: `dart pub upgrade` at the workspace root (one resolution for
the root package and the `zuraffa_sqlite` workspace member), then set the
declared constraints to the resolved versions for direct dependencies that
moved. Regenerate `api.txt` with `tool/api_summary_regenerate.sh`. Keep
`xml: 7.1.0` in `dependency_overrides` (fleet policy, not drift).

**Paths likely to change**: the five files above.

**Verification to run**:
- `dart format --set-exit-if-changed lib test` and `dart analyze --fatal-infos`
  (root and `packages/zuraffa_sqlite`)
- `./tool/api_summary_regenerate.sh --check`
- `dart test -j 2` (root and `packages/zuraffa_sqlite`)
- `dart pub outdated` afterwards: only `xml` (overridden) and
  `zuraffa_mutation_gate` (not in the issue's list, constraint `^0.11.1`)
  remain.

## Risks & Considerations

- `built_collection` 5→6 and `package_config` 2→3 are majors; they are
  transitive dev dependencies and they resolved cleanly, but the test suite is
  the proof.
- `xml` stays at 7.1.0 on purpose; its 7.2.0 entry is policy, not drift.
- `zuraffa_mutation_gate` 0.12.0 is a constraint edit away but was not in the
  issue's list; bumping it unvalidated would widen scope, so it is reported,
  not taken.

## Open Questions

- None.
