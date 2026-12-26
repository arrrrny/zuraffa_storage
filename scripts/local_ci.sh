#!/usr/bin/env sh
# The local gate: zci reproduces this repository's pull_request workflows.
#
# Standardized zuraffa_ci contract (issue #46): pin the engine, guard it, then
# run it. ZURAFFA_CI_VERSION defaults to ^1.5.7 (the contract; dev_dependencies
# carries ^1.5.8, which satisfies it) and zci_engine_guard fails closed with
# the remedy instead of running a stranger — it activates the pin when the
# activated engine does not satisfy it. The gate then runs the pinned global
# engine, so the guard governs exactly what executes.
set -eu

# The standardized engine pin (issue #46). Overridable for a deliberate
# one-off against a different engine; the default is the contract.
ZURAFFA_CI_VERSION="${ZURAFFA_CI_VERSION:-^1.5.7}"

# shellcheck source=scripts/zci_engine.sh
. "$(dirname "$0")/zci_engine.sh"
zci_engine_guard || exit 2

exec dart pub global run zuraffa_ci:local_ci "$@"
