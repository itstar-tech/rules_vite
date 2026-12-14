#!/usr/bin/env bash
# Starts a vitest_test's <name>.watch target on one test file, asserts the
# first run executes it and that a case appended to the file is run without a
# restart, then stops the watcher with SIGTERM and asserts the source tree is
# exactly as before (the driver links node_modules/overlays for its lifetime).
#
# usage: vitest_watch.sh <workspace_dir> <test_label> <package_dir> <test_file> <tests> [bazel flags...]
#   <package_dir>: directory of the test's package, relative to <workspace_dir>
#   <test_file>:   watched file, relative to <package_dir>
#   <tests>:       cases the file holds before the edit
set -euo pipefail

workspace=$1
test_label=$2
package=$3
watched=$4
tests=$5
shift 5

cd "$workspace"
log=$(mktemp)
original=$(mktemp)
cp "$package/$watched" "$original"
restore() { cp "$original" "$package/$watched"; }

# The whole tree, empty directories and gitignored paths included: git status
# alone misses an empty node_modules/@scope/ the watcher forgot to remove.
tree_snapshot() {
    find . \( -name .git -o -name 'bazel-*' \) -prune -o -print | LC_ALL=C sort
}
tree_before=$(tree_snapshot)

watch_pid() {
    # The driver records its pid (the process vitest renames) in the marker of
    # every link it owns: the node_modules tree, or the vitest link in deps mode.
    local marker="$package/node_modules.rules_vite"
    [ -f "$marker" ] || marker="$package/node_modules/vitest.rules_vite"
    python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["pids"][0])' "$marker"
}

stop_watch() {
    local pid
    pid=$(watch_pid 2> /dev/null) || return 0
    kill -TERM "$pid" 2> /dev/null || true
    for _ in $(seq 1 30); do
        kill -0 "$pid" 2> /dev/null || return 0
        sleep 1
    done
    echo "watch process $pid survived SIGTERM" >&2
    return 1
}

fail() {
    echo "FAIL $test_label.watch: $1" >&2
    echo "----- watch log -----" >&2
    tail -n 40 "$log" >&2
    exit 1
}

trap 'stop_watch || true; kill -TERM "$runner" 2> /dev/null || true; restore' EXIT

NO_COLOR=1 bazel run "$@" "$test_label.watch" -- "$watched" > "$log" 2>&1 &
runner=$!

wait_for_log() {
    for _ in $(seq 1 180); do
        grep -q "$1" "$log" && return 0
        kill -0 "$runner" 2> /dev/null || return 1
        sleep 1
    done
    return 1
}

wait_for_log "for file changes" || fail "the watcher never waited for file changes"
grep -q "$watched ($tests tests)" "$log" || fail "the first run did not execute $watched ($tests tests)"

printf '\nit("is picked up by the running watcher", () => {\n  expect(sum([4, 5])).toBe(9);\n});\n' >> "$package/$watched"
rerun=$((tests + 1))
wait_for_log "$watched ($rerun tests)" || fail "the edit was not picked up"

restore
stop_watch || fail "the watcher did not stop"
wait "$runner" 2> /dev/null || true
trap - EXIT

tree_after=$(tree_snapshot)
[ "$tree_before" = "$tree_after" ] || {
    echo "source tree changed after the watcher exited:" >&2
    diff <(echo "$tree_before") <(echo "$tree_after") >&2 || true
    exit 1
}
echo "OK $test_label.watch: first run $tests tests, rerun $rerun tests, source tree unchanged after SIGTERM"
