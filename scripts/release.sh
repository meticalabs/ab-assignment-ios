#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

fail() {
    echo "$*" >&2
    exit 1
}

[[ $# -eq 1 ]] || fail "Usage: scripts/release.sh <version> (semver without a v prefix, for example 1.0.0)"
version="$1"
semver='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$'
[[ "$version" =~ $semver ]] || fail "Version '$version' is not semver without a v prefix (for example 1.0.0)"

[[ -t 0 ]] || fail "stdin is not a terminal: the release needs a typed confirmation"
gh auth status >/dev/null || fail "gh is not authenticated: run gh auth login"

[[ "$(git symbolic-ref --short HEAD)" == main ]] || fail "Not on main"
[[ -z "$(git status --porcelain)" ]] || fail "Working tree is not clean"
git fetch --tags origin main
release_commit="$(git rev-parse HEAD)"
[[ "$release_commit" == "$(git rev-parse origin/main)" ]] || fail "main is not equal to origin/main"
if git rev-parse --verify --quiet "refs/tags/$version" >/dev/null; then
    fail "Tag $version already exists"
fi
podspec_version="$(sed -nE 's/^ *s\.version *= *"([^"]+)"$/\1/p' ABAssignmentKit.podspec)"
[[ "$podspec_version" == "$version" ]] || fail "ABAssignmentKit.podspec has version '$podspec_version', not $version"

scripts/lint.sh
scripts/test.sh

[[ "$(git rev-parse HEAD)" == "$release_commit" ]] || fail "HEAD moved while the checks ran"
[[ -z "$(git status --porcelain)" ]] || fail "Working tree changed while the checks ran"

read -r -p "Type the version to tag $release_commit as $version and publish it: " typed_version
[[ "$typed_version" == "$version" ]] || fail "Confirmation '$typed_version' does not match $version"

git tag -a "$version" -m "Release $version" "$release_commit"
git push origin "refs/tags/$version"
gh release create "$version" --generate-notes --verify-tag
