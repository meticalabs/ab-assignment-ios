#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 1 ]; then
    echo "usage: $0 <path-to-ab-assignment-unity-checkout>" >&2
    exit 64
fi

fixture_dir="$(cd "$(dirname "$0")" && pwd)"
checkout="$(cd "$1" && pwd)"
package_path_in_repo="Packages/com.abassignment.unity"
unity="${UNITY_EDITOR:-/Applications/Unity/Hub/Editor/6000.6.3f1/Unity.app/Contents/MacOS/Unity}"
project="$fixture_dir/.unity-project"
package_copy="$project/PackageSource/com.abassignment.unity"
generated="$project/parity-fixture.json"

if [ ! -x "$unity" ]; then
    echo "error: Unity editor not found at $unity (set UNITY_EDITOR)" >&2
    exit 1
fi
if [ ! -f "$checkout/$package_path_in_repo/package.json" ]; then
    echo "error: $checkout/$package_path_in_repo/package.json not found; pass the root of an ab-assignment-unity checkout" >&2
    exit 1
fi
runtime_changes="$(git -C "$checkout" status --porcelain -- "$package_path_in_repo/Runtime")"
if [ -n "$runtime_changes" ]; then
    echo "error: uncommitted changes under $package_path_in_repo/Runtime; the fixture must come from a commit:" >&2
    echo "$runtime_changes" >&2
    exit 1
fi
package_commit="$(git -C "$checkout" rev-parse HEAD)"
editor_version="$("$unity" -version 2>/dev/null | head -n 1)"

rm -rf "$project"
mkdir -p "$project/Assets" "$project/Packages" "$project/ProjectSettings" "$project/PackageSource"
echo "m_EditorVersion: $editor_version" > "$project/ProjectSettings/ProjectVersion.txt"
git -C "$checkout" archive --format=tar "$package_commit" "$package_path_in_repo" | tar -x -C "$project/PackageSource" --strip-components=1
rm -rf "$package_copy/Tests" "$package_copy/Tests.meta"
cat > "$project/Packages/manifest.json" <<EOF
{
  "dependencies": {
    "com.abassignment.unity": "file:$package_copy",
    "com.unity.nuget.newtonsoft-json": "3.2.1"
  }
}
EOF
cp -R "$fixture_dir/Generator" "$project/Assets/ParityFixtureGenerator"

PARITY_INPUT_DIR="$fixture_dir/inputs" \
PARITY_OUTPUT="$generated" \
PARITY_PACKAGE_DIR="$package_copy" \
PARITY_PACKAGE_COMMIT="$package_commit" \
    "$unity" -batchmode -nographics -quit -projectPath "$project" \
    -executeMethod ParityFixtureGenerator.Run -logFile -

if [ ! -f "$generated" ]; then
    echo "error: Unity finished but $generated was not written" >&2
    exit 1
fi
fixture="$fixture_dir/../Tests/ABAssignmentKitTests/Fixtures/parity-fixture.json"
cp "$generated" "$fixture"
echo "wrote $fixture"
