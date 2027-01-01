#!/bin/bash
# Builds the tests once, then runs independent parts side by side, then the
# `timed...` tests alone.
#
#   scripts/test.sh             everything
#   scripts/test.sh --built     skip the build (the tests are already built)
#   scripts/test.sh NAME...     only suites or tests matching these patterns
#
# `swift test` locks .build, so two of them only queue. The finished bundles
# are therefore run directly with SwiftPM's own helper. Logs: .build/test-logs.
set -uo pipefail
cd "$(dirname "$0")/.."

jobs="${BOMBILLA_JOBS:-4}"
limit="${BOMBILLA_TEST_LIMIT:-300}"   # seconds for one part
if [[ "${1:-}" == --built ]]; then shift; else
    nice -n 10 scripts/swift.sh build --build-tests -j "$jobs" || exit 1
fi

tool="$(dirname "$(xcrun --find swift)")"
helper="$tool/../libexec/swift/pm/swiftpm-testing-helper"
platform="$(cd "$tool/../../../../Platforms/MacOSX.platform/Developer" 2>/dev/null && pwd)"
bin="$(swift build --show-bin-path)"
# Keep all fixtures under one private root, including files left by a failed
# test or a helper stopped by the time limit. Never sweep other runs' folders.
scratch="$(mktemp -d "${TMPDIR:-/tmp}/bombilla-run.XXXXXXXX")" || exit 1
trap 'rm -rf "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export TMPDIR="$scratch/"
if [[ ! -x "$helper" || -z "$platform" ]]; then
    scripts/swift.sh test --skip-build ${1:+--filter "$1"}
    exit $?
fi
logs=.build/test-logs
rm -rf "$logs"; mkdir -p "$logs"

# One bundle per module (newer SwiftPM) or one for the package (older).
bundle() {
    local b="$bin/$1.xctest"
    [[ -d "$b" ]] || b="$(ls -d "$bin"/*PackageTests.xctest | head -1)"
    echo "$b/Contents/MacOS/$(basename "$b" .xctest)"
}
# part NAME MODULE [helper options]: status in $logs/NAME.status
part() {
    local name=$1 module=$2 start=$SECONDS status x
    shift 2
    x="$(bundle "$module")"
    # A part that hangs is stopped and names the tests it hung in. env comes
    # last: nice and perl are protected binaries and drop DYLD_ variables.
    nice -n 10 perl -e 'alarm shift; exec @ARGV' "$limit" env DYLD_FRAMEWORK_PATH="$platform/Library/Frameworks" DYLD_LIBRARY_PATH="$platform/usr/lib" \
        "$helper" --test-bundle-path "$x" "$x" --testing-library swift-testing "$@" >"$logs/$name.log" 2>&1
    status=$?
    echo "$status" >"$logs/$name.status"
    printf '%-22s %4ss  %s\n' "$name" $((SECONDS - start)) "$(grep -E 'Test run with' "$logs/$name.log" | tail -1 || true)"
    if ((status == 142)); then
        echo "stopped after $limit s; still running:"
        comm -23 <(sed -nE 's/^◇ (Test .*) started\.$/\1/p' "$logs/$name.log" | grep -vE '^Test (case|run)' | sort -u) \
                 <(sed -nE 's/^(✔|✘) (Test .*) (passed|failed) after .*$/\2/p' "$logs/$name.log" | sed -E 's/ with [0-9]+ test cases?$//' | sort -u)
    fi
    if ((status != 0)); then grep -E -A3 '✘ Test .*recorded|error:|Fatal' "$logs/$name.log" | head -60; fi
}

if (($#)); then
    n=0
    for pattern in "$@"; do
        for m in EditorCoreTests EditorKitTests PostingTests MCPServerTests MediaEngineTests; do
            grep -rqE "(func|struct|class) \w*($pattern)" "Tests/$m" 2>/dev/null || [[ "$m" == *"$pattern"* ]] || continue
            n=$((n + 1)); part "pick$n" "$m" --filter "^$m\..*$pattern"
        done
    done
else
    timed='timed[A-Z]'
    sweep='^MediaEngineTests\.LookSweep'
    pictures='^MediaEngineTests\.(Look|Accent|HLG|SDR|Preview|Source|Still|Effect)'
    playback='^MediaEngineTests\.(Player|OpenGOP|FrameTimes|Color|Face|AudioRender)'
    # A small machine renders one thing at a time: the tests block a thread
    # while they read and write video, and with three threads they all wait.
    small=(); if (($(sysctl -n hw.ncpu) < ${BOMBILLA_SMALL:-6})); then small=(--no-parallel); fi
    turn() { if ((${#small[@]})); then wait; fi; }
    part core EditorCoreTests --filter '^EditorCoreTests\.' --skip "$timed" &
    part kit EditorKitTests --filter '^EditorKitTests\.' --skip "$timed" &
    part posting PostingTests --filter '^PostingTests\.' --skip "$timed" &
    part mcp MCPServerTests --filter '^MCPServerTests\.' --skip "$timed" &
    turn; part sweep MediaEngineTests --filter "$sweep" --skip "$timed" ${small[@]+"${small[@]}"} &
    turn; part pictures MediaEngineTests --filter "$pictures" --skip "$sweep" --skip "$timed" ${small[@]+"${small[@]}"} &
    turn; part playback MediaEngineTests --filter "$playback" --skip "$timed" ${small[@]+"${small[@]}"} &
    turn; part media MediaEngineTests --filter '^MediaEngineTests\.' --skip "$pictures" --skip "$playback" --skip "$timed" ${small[@]+"${small[@]}"} &
    wait
    # Wall-clock limits: beside other suites they would measure the queue.
    for m in EditorKitTests MediaEngineTests; do
        part "timed-$m" "$m" --filter "^$m\..*$timed" --no-parallel
    done
    # A filter that matches nothing passes: that would drop tests silently.
    for l in core kit posting mcp sweep pictures playback media timed-EditorKitTests timed-MediaEngineTests; do
        grep -qE 'Test run with [1-9]' "$logs/$l.log" || { echo "error: no test ran in $l" >&2; echo 1 >"$logs/$l.status"; }
    done
fi
if grep -qvx 0 "$logs"/*.status; then echo "tests failed; logs in $logs"; exit 1; fi
echo "all tests passed"
