#!/usr/bin/env bash
# Thin adapter over the shared mutation gate (`zuraffa_mutation_gate`).
#
# The model — scope parsing, shard partition and manifest emission, report
# grading, diff scoping, mass weights — lives in the published package so the
# Zuraffa v8 repos cannot drift into forked gates. What remains here is this
# repository's *configuration*: which tree the gate protects, which generated
# parts it exempts, and where the manifest and the report pair live.
#
# Two namespaces, and they are not interchangeable:
#   * the manifest (`mutation-scope.xml`) speaks the REPORT's namespace —
#     `mutation_test` writes each file's classname exactly as the manifest
#     spells it, so entries are `lib/...` and are never re-rooted;
#   * `--lib-path` / `--exclude` speak the DIFF's namespace — repo-relative,
#     the way git reports a changed path.
#
# Usage:
#   scripts/mutation_gate.sh                       grade mutation-out/mutation-test.xunit.xml
#   scripts/mutation_gate.sh --run mutation-scope.xml --out mutation-out
#                                                  sweep the whole scope, then grade it
#   scripts/mutation_gate.sh --run mutation-scope.xml --shard 0/6 \
#       --weights mutation-weights.txt --out mutation-out/shard-0
#                                                  sweep one shard of six
#   scripts/mutation_gate.sh --emit-shard-config 0/6 mutation-out/shard-0/shard-scope.xml
#   scripts/mutation_gate.sh --measure-weights mutation-weights.txt --out mutation-out
#   scripts/mutation_gate.sh --base origin/master --head HEAD --emit-changed-config changed.xml
#   scripts/mutation_gate.sh --report mutation-out/shard-0/mutation-test.xunit.xml \
#       --scope mutation-out/shard-0/shard-scope.xml --require-report
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"

# Generated `*.zorphy.dart` parts and `*.g.dart` codegen outputs are exempt from
# the DIFF: their bodies are emitted, so a change to one is not a package
# change. They are out of mutation scope too (see `mutation-scope.xml`), and the
# hand-written documents that own them are covered by the package suite.
EXCLUDES=(
    'lib/**/*.zorphy.dart'
    'lib/**/*.g.dart'
)

args=()
have_scope=0
have_lib=0
report=""
while [ $# -gt 0 ]; do
    case "$1" in
        --base|--head|--weights|--measure-weights|--emit-shard-plan|--out|\
            --command-timeout|--shards|--expect-head|\
            --aggregate-shards|--file|--command)
            args+=("$1" "$2"); shift 2 ;;
        --run)
            # Local convenience: sweep a manifest and grade the report it writes.
            # A full local sweep is exactly what --run asks for, so it carries the
            # consent the gate and the engine both require before mutating: the
            # gate's --allow-local-full, and the same flag forwarded to the engine.
            args+=(--run "$2" --allow-local-full --engine-arg=--allow-local-full)
            shift 2 ;;
        --report)
            report="$2"; args+=(--report "$2"); shift 2 ;;
        --scope)
            args+=(--config "$2"); have_scope=1; shift 2 ;;
        --lib-path)
            args+=(--lib-path "$2"); have_lib=1; shift 2 ;;
        --require-report|--list-scope|--strict|--json|--survey)
            args+=("$1"); shift ;;
        --shard)
            args+=(--shard "$2"); shift 2 ;;
        --emit-shard-config)
            args+=(--emit-shard-config "$2" --emit-out "$3"); shift 3 ;;
        --emit-changed-config)
            args+=(--emit-changed-config "$2"); shift 2 ;;
        *)
            echo "mutation_gate: unknown argument: $1" >&2
            exit 2 ;;
    esac
done

[ "$have_scope" -eq 0 ] && args+=(--config mutation-scope.xml)
[ "$have_lib" -eq 0 ] && args+=(--lib-path lib)
for glob in "${EXCLUDES[@]}"; do args+=(--exclude "$glob"); done

# The report pair and its run marker are the evidence this repo commits. Only
# ask for them when a sweep was actually recorded: emitting a config, planning
# a shard, censusing weights or diff-scoping never reads a report.
emit=0
for a in "${args[@]}"; do
    case "$a" in
        --emit-shard-config|--emit-shard-plan|--emit-changed-config|\
            --measure-weights|--list-scope|--run|--aggregate-shards) emit=1 ;;
    esac
done
if [ "$emit" -eq 0 ]; then
    [ -z "$report" ] && report="mutation-out/mutation-test.xunit.xml" && args+=(--report "$report")
    # Completeness is enforced on every graded sweep: a scoped file the report
    # never mentions is a gap, not an assumption.
    args+=(--require-cover)
    # A shard can own only zero-mutant files. The waiver is evidence-backed:
    # every scoped file needs a `0 / 0` row in the HTML completeness report,
    # which an empty or truncated report cannot fake.
    args+=(--allow-zero-mutants)
    args+=(--zero-mutant-evidence "$(dirname "$report")/mutation-test-report.html")
    args+=(--head-marker "$(dirname "$report")/mutation-run.head")
    # This repo requires the PAIR, not just the xunit: a sweep always writes
    # both files in the same run, so an xunit without its HTML is a report
    # nobody can trace to a sweep.
    if [ -f "$report" ] && [ ! -f "$(dirname "$report")/mutation-test-report.html" ]; then
        echo "mutation_gate: FAIL — HTML completeness report is missing at $(dirname "$report")/mutation-test-report.html" >&2
        exit 1
    fi
fi

# The gate measures the tree the caller is standing in; the package that
# supplies it is the workspace root.
TARGET="$(pwd)"
cd "$REPO_ROOT"
exec dart run zuraffa_mutation_gate:zmutation_gate --root "$TARGET" "${args[@]}"
