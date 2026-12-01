`zuraffa_storage` is not released on its own schedule. It is one node in a **mono-versioned fleet** where every Zuraffa package — core, storage, minio, graphql, flutter, ocr, purchase — carries the *same* version number, and where the release itself is a manual, six-step `pub.dev` publish performed only after a local CI gate has gone green. This page documents the two coupled mechanisms that make that work: the fleet-wide version contract that decides *what number this package wears*, and the publish procedure that decides *when that number reaches pub.dev*. It is an explanation-plus-procedure page: expect a concept diagram, a step-by-step release flowchart, and a verification table you can run against the working tree before you publish.

Sources: [pubspec.yaml](pubspec.yaml#L1-L23), [PUBLISH.md](PUBLISH.md#L1-L25)

## The Mono-Version Contract

The governing rule is stated once, in this repository's release notes, and it admits no exceptions: **every package in the Zuraffa fleet shares one version number**. The practical consequence is that `version: 7.6.1` in this manifest is not a statement about `zuraffa_storage`'s own feature set — it is a statement about the fleet's position on a single shared version line. A release that adds a feature to core and a release that only refreshes pub.dev metadata both land under the same number, which is why the CHANGELOG for 7.6.1 describes a fleet-wide pana-score sweep rather than anything storage-specific.

Two hard couplings follow from the contract, and both are non-negotiable. First, whenever the version moves, the `zuraffa` dependency constraint must move to `^<version>` in the same change — the companion may never declare a caret range that excludes the core release it ships beside. Second, the install guide in this repository's `README.md` **must** be updated to that release version in the same change, with no stale version constraints left lingering in install snippets. The first coupling keeps resolution honest; the second keeps documentation from lying about what `dart pub add` will actually pull.

Sources: [PUBLISH.md](PUBLISH.md#L22-L25), [README.md](README.md#L35-L41), [CHANGELOG.md](CHANGELOG.md#L1-L3)

The diagram below shows the direction of authority. The core repository owns the version decision and the bump tooling; this repository is a *consumer* of that decision, and the three artifacts on the right are the surfaces the bump must keep mutually consistent. Read the arrows as "is written by", not "depends on at runtime".

```mermaid
graph LR
    Core["arrrrny/zuraffa (core)"] -->|owns| Script["scripts/update_fleet.sh"]
    Script -->|bumps| Ver["pubspec.yaml version:"]
    Script -->|rewrites| Constraint["zuraffa: ^&lt;version&gt;"]
    Script -->|rewrites| Readme["README.md install guide"]
    Script -->|prepends| Change["CHANGELOG.md entry"]
    Constraint --> Lock["pubspec.lock (re-resolved)"]
    Ver --> Lock
    Lock -->|is what ships| Publish["dart pub publish"]
```

Sources: [PUBLISH.md](PUBLISH.md#L12-L25), [pubspec.yaml](pubspec.yaml#L3-L15)

## What the Fleet Bump Actually Touches

The bump is not a manual edit; it is an invocation of `../zuraffa/scripts/update_fleet.sh <version>` from the core checkout, and this repository is registered in that script's `FLEET_REPOS` list. The table below maps each surface the script rewrites to the evidence of that rewrite in the current tree, so you can verify a bump landed completely rather than partially.

| Surface | Pre-bump (7.6.0) | Post-bump (7.6.1) | Where to verify |
|---|---|---|---|
| Package version | `version: 7.6.0` | `version: 7.6.1` | `pubspec.yaml` line 3 |
| Core constraint | `zuraffa: ^7.6.0` | `zuraffa: ^7.6.1` | `pubspec.yaml` line 15 |
| Fork constraint | `zuraffa_minio: ^7.6.0` | `zuraffa_minio: ^7.6.1` | `pubspec.yaml` line 13 |
| Install guide | `Requires zuraffa: ^7.6.0` | `Requires zuraffa: ^7.6.1` | `README.md` line 41 |
| Changelog | — | `## 7.6.1 - 2026-11-20` prepended | `CHANGELOG.md` lines 1-3 |
| Resolution | 7.6.0 graph | re-resolved graph | `pubspec.lock` |

Sources: [pubspec.yaml](pubspec.yaml#L1-L23), [README.md](README.md#L35-L41), [CHANGELOG.md](CHANGELOG.md#L1-L7)

One archaeological detail is worth naming because it tells you the bump is script-driven rather than hand-edited: the alignment is idempotent in content but **append-only in whitespace**. The manifest ends with a run of blank lines that grew by one with each successive alignment pass, because the tool appends its trailing newline rather than rewriting the file byte-for-byte. That trailing whitespace is a fingerprint of automation, not a formatting defect to fix by hand — and `dart format` does not touch `pubspec.yaml`, so nothing will strip it for you.

Sources: [pubspec.yaml](pubspec.yaml#L22-L29), [PUBLISH.md](PUBLISH.md#L22-L25)

The CHANGELOG reinforces the pattern across releases. Entries for 7.4.2, 7.3.6, and 7.3.0 are each phrased as *mono-version fleet alignment* with internal dependencies refreshed and the xml override restated, which tells you the override is a standing fleet policy reapplied at every bump rather than a one-off patch. The 7.2.0 entry is the notable inflection: it is where the family stopped shipping independently and where this package switched from the abandoned `minio` package to the maintained `zuraffa_minio` fork.

Sources: [CHANGELOG.md](CHANGELOG.md#L13-L40)

## Dependabot Proposes; the Fleet Script Disposes

Dependabot runs weekly against the pub ecosystem and treats the committed `pubspec.lock` as the reviewed artifact it diffs against. Its configuration encodes the mono-version rule directly as an ignore list: `zuraffa` and `zuraffa_minio` are excluded, with the inline rationale that the core repository's `update_fleet.sh` owns those two constraints and pushes them straight to master — a Dependabot PR would only race the script against an already-stale base.

The division of labour is therefore clean. Dependabot may propose bumps for *third-party* dependencies; those proposals are **candidates for the next fleet bump**, not standalone releases. The two fleet-internal constraints are never Dependabot's to move.

Sources: [dependabot.yml](.github/dependabot.yml#L1-L19)

## The Publish Sequence

Publishing is manual and local. There is no release job in CI — the workflow stops at `dart test` — so the six steps in the release notes are the entire path from a green gate to a live pub.dev version.

```mermaid
flowchart TD
    A["1. Bump version: in pubspec.yaml<br/>(via update_fleet.sh)"] --> B["2. Prepend CHANGELOG.md entry"]
    B --> C["3. dart pub get<br/>(re-resolve the lockfile)"]
    C --> D["4. dart format --set-exit-if-changed .<br/>&amp;&amp; dart analyze &amp;&amp; dart test"]
    D -->|fail| D
    D -->|pass| E["5. dart pub publish --dry-run<br/>(must report no errors)"]
    E -->|errors| F["Fix and re-run from 3"]
    F --> C
    E -->|clean| G["6. dart pub publish"]
    G --> H["Fleet chore: file upgrade issue<br/>for anything pub outdated reports"]
```

Sources: [PUBLISH.md](PUBLISH.md#L12-L20), [AGENTS.md](AGENTS.md#L239-L279)

The step order is load-bearing. `dart pub get` precedes the gate because the lockfile is the resolution that ships; the format-analyze-test gate precedes the dry run because `dart pub publish` will reject a package that fails its own analysis; and the dry run precedes the real publish because it is the only rehearsal that exercises pub.dev's own validation without consuming the version number — a burned version cannot be republished.

| Step | Command | Failure mode it prevents |
|---|---|---|
| 1 | Fleet script bump | Version/constraint/README drift across the fleet |
| 2 | CHANGELOG entry | A published version with no release history |
| 3 | `dart pub get` | Shipping a lockfile that resolves elsewhere |
| 4 | `format && analyze && test` | A red static-analysis score on pub.dev |
| 5 | `--dry-run` | Burning a version on a packaging error |
| 6 | `dart pub publish` | — (irreversible) |

Sources: [PUBLISH.md](PUBLISH.md#L12-L20), [analysis_options.yaml](analysis_options.yaml#L1-L4)

Step 4 is also where the fleet's test-concurrency guard applies: `dart test -j 2` is the mandated invocation, because a single un-capped test fan once starved the shared host's services. The repository's `analysis_options.yaml` keeps the bar high with `strict-casts: true`, which is the configuration that backs the "cleared all analyzer infos … for 50/50 static analysis" claim in the 7.6.1 entry.

Sources: [AGENTS.md](AGENTS.md#L217-L237), [analysis_options.yaml](analysis_options.yaml#L1-L4), [CHANGELOG.md](CHANGELOG.md#L1-L3)

## No Local Override to Strip

A recurring hazard in companion-package publishing is the local development `dependency_overrides` entry that must be removed before publishing and restored afterwards. This repository has eliminated that hazard structurally. The block that once pointed `zuraffa` at `../zuraffa` was removed for good: the published core version resolves the dependency on its own, so there is nothing to remove before publishing and nothing to restore after. The only surviving override is the fleet-wide `xml: 7.1.0` policy pin, which is intended to ship.

Sources: [PUBLISH.md](PUBLISH.md#L5-L10), [pubspec.yaml](pubspec.yaml#L20-L23)

## Pre-Publish Verification

The fleet's dependency-bump rule states the underlying principle bluntly: **publishing without a dependency bump is a no-op**, because a manifest declaring `^7.3.8` beside a resolved `7.4.2` only guarantees the next machine resolves to something else. The lockfile is what ships. Verify the working tree against this table before step 5.

| Check | Command / location | Healthy state |
|---|---|---|
| Manifest version matches fleet | `pubspec.yaml` line 3 | `7.6.1` |
| Core + fork constraints moved | `pubspec.yaml` lines 13, 15 | both `^7.6.1` |
| README install guide moved | `README.md` line 41 | `^7.6.1` |
| Lockfile re-resolved | `pubspec.lock` | root deps at the new version |
| No sibling path override | `pubspec.yaml` lines 22-23 | only `xml: 7.1.0` |
| Held-back upgrades filed | `dart pub outdated` | chore issue filed, publish not blocked |
| pana example present | `example/README.md` | pana-recognized example |

Sources: [AGENTS.md](AGENTS.md#L239-L279), [pubspec.yaml](pubspec.yaml#L1-L23), [example/README.md](example/README.md#L1-L4)

Two drift signals are visible in the current tree and are worth internalizing as *the* things this checklist catches. The committed `pubspec.lock` still records `zuraffa` and `zuraffa_minio` at `7.6.0` while the manifest declares `^7.6.1`, and its `sdks:` section records a Dart floor of `>=3.13.0 <4.0.0` against a manifest declaring `^3.11.0`. Both are stale-resolution symptoms of exactly the kind the dependency-bump rule warns about, and both are resolved by step 3 — re-resolve with `dart pub get` against the committed lock (this repo commits `pubspec.lock` as the artifact that ships, so never delete it), compare what the resolver picked against the lock, and align the declared caret constraints to the resolved versions. Separately, `README.md` still describes a local-sibling `dependency_overrides` entry as a development requirement, which contradicts both the manifest and the release notes; under the mono-version contract the install guide and the manifest must agree, so that paragraph is documentation debt to fix in the same change as the next bump.

Sources: [pubspec.lock](pubspec.lock#L604-L621), [pubspec.yaml](pubspec.yaml#L8-L15), [README.md](README.md#L57-L74), [PUBLISH.md](PUBLISH.md#L5-L10)

## Troubleshooting

| Symptom | Root cause | Action |
|---|---|---|
| `dart pub get` fails version solving | Core constraint below the fleet version | Move `zuraffa` to `^<version>` (fleet mono-versioning) |
| Published version resolves differently elsewhere | Lockfile not re-resolved before publish | `dart pub get` against the committed lock (never delete it), realign carets |
| README shows an old install version | Bump skipped the doc coupling | Update install guide in the same change |
| Dependabot opens a PR on `zuraffa` | Ignore rule missing or edited | Restore both entries in `dependabot.yml` |
| Publish blocked on outdated transitive | Held upgrade, not a repo constraint | File the chore issue; continue the publish |
| CI check is red with zero steps | Actions billing-blocked on private repos | Run `./scripts/local_ci.sh` as the real gate |

Sources: [PUBLISH.md](PUBLISH.md#L22-L25), [AGENTS.md](AGENTS.md#L153-L215), [dependabot.yml](.github/dependabot.yml#L13-L19)

On that last row: the local runner is not a second copy of the gate. It parses `.github/workflows/*` at run time, selects the workflow matching the simulated event, and executes its jobs and steps in order, so editing the workflow changes the local run with it. Note that the checked-in workflow's `sed` step rewrites a `path: ../zuraffa` override that the manifest no longer contains — it is a no-op today, harmless, and it does not weaken the gate.

Sources: [scripts/local_ci.sh](scripts/local_ci.sh#L1-L12), [ci.yml](.github/workflows/ci.yml#L15-L22)

## Where to Go Next

The architectural *reason* this package participates in a shared version line at all — dependency isolation, the heavyweight `zuraffa_minio` stack, and why the companion boundary exists — is developed in [Companion Package Architecture and Dependency Isolation](6-companion-package-architecture-and-dependency-isolation). The gate that must be green before step 5 is detailed in [Local CI Execution and Workflow Synchronization](15-local-ci-execution-and-workflow-synchronization), with the deterministic unit layer in [Unit Testing with Capturing Fakes and Hook Isolation](13-unit-testing-with-capturing-fakes-and-hook-isolation) and the live-server integration check in [Environment-Driven MinIO Integration Testing](14-environment-driven-minio-integration-testing). For the pre-7.x history of this surface and how the standalone split preserved it, see [Backward Compatibility and API Migration](17-backward-compatibility-and-api-migration).