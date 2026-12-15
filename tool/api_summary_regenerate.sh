#!/usr/bin/env bash
# Regenerate the committed `api.txt` public-API golden, or verify that it
# still matches this tree.
#
#   tool/api_summary_regenerate.sh            # rewrite api.txt from this tree
#   tool/api_summary_regenerate.sh --check    # fail when api.txt is stale
#
# `api.txt` summarizes the exported `lib/` declarations of every public library
# PLUS the `pubspec.yaml` sections that form a consumer's contract:
# `environment` (the SDK floor), the runtime `dependencies` whose types the
# public API references, and `executables`. Committing it turns a public-API
# change from a silent behaviour difference into a diff a reviewer can read.
set -euo pipefail

package_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$package_root"

case "${1:-}" in
  '' | --write) exec dart run api_summary --write ;;
  --check) exec dart run api_summary --check ;;
  -h | --help)
    sed -n '2,/^set /p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'
    ;;
  *)
    echo "usage: $(basename "$0") [--write|--check]" >&2
    exit 64
    ;;
esac
