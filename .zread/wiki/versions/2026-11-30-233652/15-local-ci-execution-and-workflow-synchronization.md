This page explains how `zuraffa_storage` reproduces its GitHub Actions quality gate on a developer machine without maintaining a second, drift-prone copy of that gate. The subject is a single mechanism: `scripts/local_ci.sh` reads `.github/workflows/*` at run time and executes the selected workflow's jobs and steps in order, so the local gate and the server-side gate are the same artifact rather than two artifacts that must be kept equal by hand. The scope is the synchronization contract, the execution model, and the fidelity boundaries — the boundaries being the part an advanced reader most needs, because they define exactly where a green local run does and does not predict a green CI run.

## The Synchronization Problem and the Parse-at-Runtime Answer

The premise is economic, not technical: the private repositories behind this package have no GitHub Actions budget, so every server-side `ci` run terminates in roughly three seconds with zero steps executed, and the red check carries no signal. The local script exists to give "is CI green?" a real answer by running the identical gate on the developer's host. The naive implementation — a shell script that re-issues `dart format`, `dart analyze`, and `dart test` — would be a second copy of the gate, and a second copy drifts: the workflow gains a step, the script does not, and the local green becomes a lie. The design rejects that path explicitly. The script does not duplicate the workflow; it parses `.github/workflows/*` at run time, picks the workflow whose triggers match the simulated event (default `pull_request`), and runs its jobs and steps in the declared order, so editing the workflow changes the local run with it and there is no second copy to fall out of sync.
Sources: [local_ci.sh](scripts/local_ci.sh#L1-L12), [AGENTS.md](AGENTS.md#L154-L173)

The mechanism is a self-contained Bash launcher that embeds a Python program and hands it the repository root through `LOCAL_CI_ROOT`. Root resolution prefers an explicit `LOCAL_CI_ROOT`, then the enclosing git top-level, then the parent of the script directory, and finally the script directory itself, so the same file works whether it is invoked from a checkout or from an installed location. The embedded program carries its own indentation-based YAML reader rather than depending on a system YAML library, because it must cover exactly the shape GitHub Actions files use — mappings, sequences, flow lists and maps, block scalars, quoted and plain scalars, comments — and it is built to raise a `YamlError` with a line number for anything it cannot read rather than guessing.
Sources: [local_ci.sh](scripts/local_ci.sh#L58-L76), [local_ci.sh](scripts/local_ci.sh#L114-L122), [local_ci.sh](scripts/local_ci.sh#L349-L365)

The following diagram shows the runtime relationship. The prerequisite is simply that a workflow file exists under `.github/workflows`; everything else is derived from it at run time, which is the whole point of the design.

```mermaid
flowchart TD
    A["developer runs ./scripts/local_ci.sh"] --> B["Bash launcher resolves LOCAL_CI_ROOT"]
    B --> C["embedded Python program"]
    C --> D["workflow_files() scans .github/workflows/*.yml"]
    D --> E["pick_workflow(event) selects the gate"]
    E --> F["parse_workflow() -> in-house YAML reader"]
    F --> G["Runner.run() orders jobs via needs graph"]
    G --> H["run_step() dispatches uses: vs run:"]
    H --> I["executes step, streams output"]
    I --> J["summary() + exit status"]
    style E fill:#e8f0ff,stroke:#3366cc
    style F fill:#e8f0ff,stroke:#3366cc
```

Sources: [local_ci.sh](scripts/local_ci.sh#L60-L76), [local_ci.sh](scripts/local_ci.sh#L1964-L2015), [local_ci.sh](scripts/local_ci.sh#L2097-L2158)

## The Workflow Being Synchronized

The gate this repository synchronizes against is deliberately small: a single `dart` job on `ubuntu-latest`, triggered on pushes to `master` and on every pull request. Its step sequence is the contract the local run reproduces — checkout the companion repo, checkout core `zuraffa` into `zuraffa-core`, rewrite the `pubspec.yaml` override to point at that CI core checkout, install the Dart SDK, resolve dependencies, verify formatting, analyze, and test. Because the local runner executes these steps in this order rather than a hand-copied equivalent, the sequence below is both the CI definition and the local plan.
Sources: [ci.yml](.github/workflows/ci.yml#L1-L40)

| Order | Step | Kind | Local behavior |
|-------|------|------|----------------|
| 1 | Checkout companion repo | `uses: actions/checkout` | No-op (repo is already the root) |
| 2 | Checkout core zuraffa into workspace | `uses: actions/checkout` with `path:` | Stages `zuraffa-core/` as a symlink to this checkout |
| 3 | Point override at CI core checkout | `run: sed …` | Executed verbatim against `pubspec.yaml` |
| 4 | Install Dart SDK | `uses: dart-lang/setup-dart` | Version assertion against local `dart` |
| 5 | Resolve dependencies | `run: dart pub get` | Executed |
| 6 | Verify formatting | `run: dart format --set-exit-if-changed` | Executed |
| 7 | Analyze | `run: dart analyze lib test` | Executed |
| 8 | Test | `run: dart test` | Executed |

Sources: [ci.yml](.github/workflows/ci.yml#L11-L39), [local_ci.sh](scripts/local_ci.sh#L1481-L1504)

## Command Surface and Inspection Modes

The script exposes a compact flag set, parsed by a hand-written argument loop that maps `--workflow`, `--job`, and `--event` to values and the rest to booleans, defaulting the simulated event to `pull_request`. The inspection modes matter for advanced use because they let a developer interrogate the gate without running it: `--plan` (aliased `--dry-run`) prints every step that would run and executes nothing, `--list` prints each workflow's triggers and jobs, and `--job <id>` narrows execution to a single job. Execution-control flags are `--keep-going` (do not stop at the first failure), `--strict` (count local-only failures as real), `-v`/`--verbose` (echo each command before running it), and `--allow-outside-clone` (permit steps that would clone over an existing sibling checkout).
Sources: [local_ci.sh](scripts/local_ci.sh#L2032-L2066), [local_ci.sh](scripts/local_ci.sh#L14-L24)

| Flag | Effect | Category |
|------|--------|----------|
| `--plan` / `--dry-run` | Print steps, execute nothing | Inspection |
| `--list` | List workflows, triggers, jobs | Inspection |
| `--job <id>` | Run one job by id | Scoping |
| `--event <name>` | Simulate a specific trigger | Scoping |
| `--workflow <path>` | Force a specific workflow file | Scoping |
| `--keep-going` | Continue past failures | Execution |
| `--strict` | Treat local-only failures as CI failures | Execution |
| `-v` / `--verbose` | Echo each command | Execution |
| `--allow-outside-clone` | Allow cloning over sibling checkouts | Execution |

Sources: [local_ci.sh](scripts/local_ci.sh#L2039-L2065), [local_ci.sh](scripts/local_ci.sh#L2074-L2094)

The `run()` entry point ties these together: it resolves the target workflow (explicit path, or `pick_workflow` over the scanned files), parses it, prints a header describing the workflow, simulated event, and platform, then constructs a `Runner`, seeds a GitHub context via `build_github`, and finally runs and summarizes. Notably it prints an advisory when the working tree has uncommitted changes, because CI runs the committed tree while the local run sees the working tree.
Sources: [local_ci.sh](scripts/local_ci.sh#L2097-L2158)

## Execution Model: Job Ordering, Matrix, and Step Dispatch

The `Runner` reproduces GitHub's job semantics rather than a flat command list. `run()` selects jobs either by the `--job` filter or by `job_order`, which performs a topological sort over the `needs` graph so a job runs only after the jobs it depends on. Each job is expanded through `strategy.matrix` as a cross product, with `include` merging into matching combinations and `exclude` dropping them, mirroring GitHub's expansion rules. A job that declares `uses:` (a reusable workflow call) is skipped by name, and a job whose `runs-on` names a Windows runner is skipped outright because a Windows runner cannot be reproduced on a POSIX host.
Sources: [local_ci.sh](scripts/local_ci.sh#L1028-L1062), [local_ci.sh](scripts/local_ci.sh#L1932-L1949)

Step dispatch is where the `uses:`-versus-`run:` distinction is enforced. `run_step` first evaluates any `if:` condition, then reproduces CI's implicit `if: success()` behavior: after an unsoftened failed step, a later step without its own `if:` is skipped because CI would skip it. A `uses:` step is routed to `run_uses`, while a `run:` step is expanded, checked for unresolvable GitHub context, and executed. The command is run under `bash -e -o pipefail -c` (or `sh -e -c`), with `CI`, `GITHUB_ACTIONS`, `RUNNER_TEMP`, `RUNNER_OS`, `RUNNER_ARCH`, `RUNNER_TOOL_CACHE`, `GITHUB_WORKSPACE`, `GITHUB_REPOSITORY`, `GITHUB_REF_NAME`, and `GITHUB_EVENT_NAME` forced into the environment so that steps reading either the expression or the shell spelling of a runner value see the same thing CI provides.
Sources: [local_ci.sh](scripts/local_ci.sh#L1180-L1233), [local_ci.sh](scripts/local_ci.sh#L1343-L1379)

The `run_uses` dispatcher classifies each action. `actions/checkout` is emulated; cache, artifact, coverage, and `github-script` actions are noted as local no-ops; a table of toolchain setups (`setup-dart`, `flutter-action`, `setup-node`, `rust-toolchain`, and others) becomes a version assertion against the local tool; and any remaining action is skipped by name. This is the crux of synchronization for the `dart` job: `dart-lang/setup-dart` is not installed locally — instead the local `dart` on `PATH` is asserted to exist and its version compared with the `sdk:` the workflow pins.
Sources: [local_ci.sh](scripts/local_ci.sh#L1481-L1504), [local_ci.sh](scripts/local_ci.sh#L969-L988), [local_ci.sh](scripts/local_ci.sh#L1527-L1558)

Checkout emulation deserves a specific note because this workflow uses a `path:` input. When `actions/checkout` carries `with: path: <rel>`, CI stages the repository at `<workspace>/<rel>` and the job reaches it through `working-directory`. Since the repo already is the root locally, `emulate_checkout` stages the same relative path as a self-referential symlink to the checkout and removes it at exit, so a `working-directory: zuraffa-core` step does not fail against a directory CI itself creates. If a real directory already occupies that path, it is left untouched and noted.
Sources: [local_ci.sh](scripts/local_ci.sh#L1449-L1479), [local_ci.sh](scripts/local_ci.sh#L93-L108)

## Fidelity Boundaries: What a Green Local Run Does Not Promise

The script's honesty about its own limits is a first-class feature: rather than silently passing or guessing, it prints what it cannot reproduce at startup and skips the affected step with the reason. The boundaries fall into a small number of categories, summarized below and then examined where they most affect this repository.
Sources: [local_ci.sh](scripts/local_ci.sh#L26-L56), [AGENTS.md](AGENTS.md#L175-L211)

| Boundary | Local treatment | Effect on the verdict |
|----------|-----------------|-----------------------|
| Linux vs macOS host | Step set identical, platform not | `apt-get` steps become a presence probe |
| GitHub context (`secrets/inputs/vars/steps/needs/github.event`) | Step skipped with reason | Never run with a guessed value |
| `uses:` actions | Toolchain → assertion; others → skip/no-op | Action not executed |
| `container:` jobs | Run on host toolchain | Image ignored, noted |
| `continue-on-error` | Advisory | Job red, run green — as in CI |
| Cargo cross targets | rustup toolchain that carries the target, else skip | Host fact, not repo failure |
| Local-only checkout state | Failure confined to ignored paths → local-only | Not a CI failure unless `--strict` |

Sources: [local_ci.sh](scripts/local_ci.sh#L26-L56), [local_ci.sh](scripts/local_ci.sh#L1577-L1603)

The platform boundary is handled concretely for `apt-get`: `apt_step` detects the presence of `apt`/`apt-get` in a step body, refuses to run it, and instead probes the local host for the mapped tool from `APT_EQUIVALENTS` (for example `libssl-dev` → `openssl`, `build-essential` → `cc`). A package with no mapping is reported as not validated locally rather than silently passed, which keeps the local run from asserting a green it did not earn.
Sources: [local_ci.sh](scripts/local_ci.sh#L1577-L1603), [local_ci.sh](scripts/local_ci.sh#L643-L653)

The GitHub-context boundary is defined by `NO_LOCAL_CONTEXT`, the set of expression roots a local run genuinely lacks. A step whose body or `working-directory` needs one of these is skipped with the specific unresolved references printed, never executed with a fabricated value. This is why the `dart` job — which uses no secrets or event context in its `run:` steps — reproduces cleanly, while a hypothetical publish step gated on `secrets.*` would be skipped rather than falsely green.
Sources: [local_ci.sh](scripts/local_ci.sh#L368-L372), [local_ci.sh](scripts/local_ci.sh#L1221-L1233)

## Secrets: The One Context an Operator Can Supply for Real

Secrets are treated as the single GitHub context an operator can legitimately provide, because the operator running the gate locally holds the value that CI resolves server-side. Two mechanisms feed them: `LOCAL_CI_SECRET_<NAME>=…` supplies a value directly, and `LOCAL_CI_SECRETS="<NAME>,…"` reads each named secret from the ambient environment. A listed name the environment cannot back is a misconfiguration — it is named at startup and the secret stays blanked rather than guessed. The report distinguishes which secrets resolved for real and which were blanked, and only names are ever printed.
Sources: [local_ci.sh](scripts/local_ci.sh#L374-L412), [local_ci.sh](scripts/local_ci.sh#L1680-L1687)

The masking guarantee is enforced at the output boundary. `stream_command` replaces every supplied secret value with `***` on each echoed and captured line, exactly as GitHub masks a secret in a run log, so a step that prints its environment or a tool that logs its credential writes no token to the local console. An `env:` entry that resolves to an unresolvable expression is exported empty rather than as its literal `${{ … }}` text, and the step says so, so a variable a step reads as empty is explained rather than mysterious.
Sources: [local_ci.sh](scripts/local_ci.sh#L1690-L1714), [local_ci.sh](scripts/local_ci.sh#L1239-L1252)

## Local-Only Failures, Advisory Gates, and Exit Status

A subtle divergence between a local checkout and CI is that CI checks out only the committed tree, while the local checkout also contains gitignored and untracked paths that whole-tree commands such as `dart analyze` can see. When a step fails and every path named in its output lives under such a path, the failure is classified as local-only and reported loudly as not a CI failure; `--strict` overrides this and counts it. This prevents a stray generated file from turning the local gate red for a reason CI would never encounter.
Sources: [local_ci.sh](scripts/local_ci.sh#L1399-L1409), [local_ci.sh](scripts/local_ci.sh#L1717-L1755)

Failure handling reproduces CI's `continue-on-error` semantics at both step and job level. A step-level `continue-on-error` failure is recorded as advisory and does not gate later steps, because CI records that step's conclusion as success; an unsoftened failure — a hard step, or a step inside a job-level soft gate — marks the job as failed and causes later implicit-success steps to be skipped, matching CI. Unless `--keep-going` is set, the first hard failure prints the summary and exits with status 1.
Sources: [local_ci.sh](scripts/local_ci.sh#L1412-L1441), [local_ci.sh](scripts/local_ci.sh#L1010-L1020)

The run closes with a summary that tallies steps run, checked or pinned, targets verified, skipped, advisory, local-only, and failed, followed by the secret provenance lines. The process exit status is 0 when every executed step passed and 1 otherwise, which is the same contract a developer relies on when wiring the script into a pre-push hook or a task runner.
Sources: [local_ci.sh](scripts/local_ci.sh#L1666-L1687), [local_ci.sh](scripts/local_ci.sh#L2156-L2162)

## Operational Notes for This Repository

Because the canonical copy of this script lives in `arrrrny/forklift` and is referenced here, the synchronization guarantee is transitive: the workflow file is the local source of truth, and the script is a faithful interpreter of it rather than a fork. The practical consequence for a contributor is that the correct response to a red server-side check is not to edit the script but to run it, read the printed boundary notes, and reproduce the failing step locally — the step set is identical, and any divergence is announced rather than hidden.
Sources: [AGENTS.md](AGENTS.md#L213-L215), [local_ci.sh](scripts/local_ci.sh#L2122-L2129)

For the surrounding quality story, the environment-driven MinIO integration gate is covered in [Environment-Driven MinIO Integration Testing](14-environment-driven-minio-integration-testing), the fakes and hook isolation that make `dart test` deterministic are in [Unit Testing with Capturing Fakes and Hook Isolation](13-unit-testing-with-capturing-fakes-and-hook-isolation), and the mono-versioning and `pub.dev` release path that runs after the gate is green is in [Fleet Mono-Versioning and pub.dev Publishing Workflow](16-fleet-mono-versioning-and-pub-dev-publishing-workflow).