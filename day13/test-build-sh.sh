#!/usr/bin/env bash
# test-build-sh.sh: checks the exit-code contract of build.sh (Day 13, Exercise 3).
#   0 = success, 1 = a step failed, 2 = usage error or stack not detected.
# Usage: bash test-build-sh.sh [path/to/build.sh]        (default: tools/build.sh)
# From PowerShell, run it in a Linux container (see HOMEWORK-ANSWERS.md, Exercise 3).
set -u
BUILD_SH="${1:-tools/build.sh}"
[ -f "$BUILD_SH" ] || { echo "no build.sh at $BUILD_SH" >&2; exit 2; }

pass=0
fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/empty" "$tmp/py"                 # an empty dir (no stack) and a tiny "python project"
echo "flask==3.0.3" > "$tmp/py/requirements.txt"

# expect CODE "description" ARGS...: run build.sh with ARGS, compare its exit code with CODE
expect() {
  local want="$1" desc="$2"
  shift 2
  bash "$BUILD_SH" "$@" > "$tmp/out.txt" 2>&1
  local got=$?
  if [ "$got" -eq "$want" ]; then
    echo "PASS  $desc (exit $got)"
    pass=$((pass + 1))
  else
    echo "FAIL  $desc: expected exit $want, got $got. Output:"
    sed 's/^/      /' "$tmp/out.txt"
    fail=$((fail + 1))
  fi
}

expect 2 "unknown flag"         --no-such-flag
expect 2 "undetectable stack"   --dir "$tmp/empty" build
expect 0 "--help"               --help
expect 0 "dry run"              --dir "$tmp/py" --dry-run build test

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]