#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

simulator_id="${1:-}"
if [[ -z "$simulator_id" ]]; then
    simulator_id="$(xcrun simctl list devices available --json | python3 -c '
import json, sys

devices = json.load(sys.stdin)["devices"]

def runtime_version(runtime):
    return tuple(int(part) for part in runtime.rsplit(".iOS-", 1)[1].split("-"))

ios_runtimes = sorted((runtime for runtime in devices if ".SimRuntime.iOS-" in runtime), key=runtime_version)
iphones = [
    device["udid"]
    for runtime in ios_runtimes
    for device in devices[runtime]
    if device["isAvailable"] and device["name"].startswith("iPhone")
]
print(iphones[-1] if iphones else "")
')"
fi
if [[ -z "$simulator_id" ]]; then
    echo "No available iPhone simulator found" >&2
    exit 1
fi
echo "Using simulator $simulator_id"

result_bundle=.build/TestResults.xcresult
rm -rf "$result_bundle"
xcodebuild_args=(
    test
    -scheme ab-assignment-ios
    -destination "platform=iOS Simulator,id=$simulator_id"
    -derivedDataPath .build/dd-test
    -resultBundlePath "$result_bundle"
)
if command -v xcbeautify >/dev/null; then
    xcodebuild "${xcodebuild_args[@]}" | xcbeautify
else
    xcodebuild "${xcodebuild_args[@]}"
fi
