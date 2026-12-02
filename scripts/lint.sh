#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

lint_paths=(Sources Tests Package.swift)
if [[ -d Sample ]]; then
    lint_paths+=(Sample)
fi
swift format lint --strict --recursive "${lint_paths[@]}"

em_dash=$'\xe2\x80\x94'
untracked_scope=--no-untracked
if ! git rev-parse --verify --quiet HEAD >/dev/null; then
    untracked_scope=--untracked
fi
grep_status=0
git grep -I -n -F "$untracked_scope" -e "$em_dash" || grep_status=$?
case "$grep_status" in
    0)
        echo "Em dash (U+2014) found in the files above. Use a plain dash." >&2
        exit 1
        ;;
    1) ;;
    *) exit "$grep_status" ;;
esac
