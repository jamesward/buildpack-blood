#!/usr/bin/env bash
# Real end-to-end test with the `blood` and Clang already on PATH (a Nix shell,
# or the setup-blood GitHub Action), via BLOOD_SKIP_INSTALL=1. Set
# BLOOD_SKIP_APT=1 when blood supplies its own clang (the Nix package does). Builds both
# fixtures, runs the binaries, and runs the testpack flow.
#
# Skips (exit 0) when blood or clang is missing; REQUIRE_TOOLCHAIN=1 makes that
# a failure.
set -euo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"

skip() {
  echo "SKIP: $*"
  [[ ${REQUIRE_TOOLCHAIN:-0} == 1 ]] && { echo "REQUIRE_TOOLCHAIN=1, failing" >&2; exit 1; }
  exit 0
}
command -v blood >/dev/null 2>&1 || skip "no blood on PATH"
if [[ -z ${BLOOD_SKIP_APT:-} ]]; then
  command -v "${BLOOD_CC:-clang}" >/dev/null 2>&1 || skip "no clang on PATH (set BLOOD_CC, or BLOOD_SKIP_APT=1 when blood brings its own)"
fi

export BLOOD_SKIP_INSTALL=1
unset BLOOD_VERSION BLOOD_ENTRY BLOOD_BIN_NAME BLOOD_BUILD_FLAGS 2>/dev/null || true
# The fixtures pin a version; use whichever blood is on PATH.
export BLOOD_TOOLCHAIN=local

work=$(mktemp -d)
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT

echo "== package =="
build="$work/pkg"; cache="$work/cache"
stage_fixture hello-blood "$build"
"$buildpack/bin/compile" "$build" "$cache"
check "slug holds only bin and Procfile" "Procfile bin" "$(ls -A "$build" | sort | tr '\n' ' ' | sed 's/ $//')"
file_info=$(od -An -c -N4 "$build/bin/hello" | tr -d ' ')
check "bin/hello is an ELF or Mach-O executable" "1" "$([[ $file_info == 177ELF || $file_info == 317372355376 ]] && echo 1 || echo "$file_info")"
check "bin/hello runs" "hello from blood" "$("$build/bin/hello")"
check "release: no default process (hello doesn't listen)" "default_process_types: {}" "$("$buildpack/bin/release" "$build" | tail -1)"

echo "== workspace =="
build="$work/ws"
stage_fixture hello-workspace "$build"
BLOOD_ENTRY=greeter.main "$buildpack/bin/compile" "$build" "$cache"
check "slug holds only bin and Procfile" "Procfile bin" "$(ls -A "$build" | sort | tr '\n' ' ' | sed 's/ $//')"
check "bin/greeter runs" "hello from a blood workspace" "$("$build/bin/greeter")"

echo "== test-compile and test =="
build="$work/test"
stage_fixture hello-blood "$build"
"$buildpack/bin/test-compile" "$build" "$cache"
"$buildpack/bin/test" "$build" && ok "blood test passed" || bad "blood test failed"
printf 'namespace hello\n\ntest "fails" {\n    assert greet() == "nope"\n}\n' > "$build/fail_tests.blood"
"$buildpack/bin/test" "$build" >/dev/null 2>&1 && bad "failing test passed" || ok "failing test fails bin/test"
# Its locked packages have to reach the test dyno, which has only the slug: run offline.
build="$work/test-http"
stage_fixture hello-http "$build"
"$buildpack/bin/test-compile" "$build" "$cache"
rm -rf "$cache"
BLOOD_TEST_ARGS=--frozen "$buildpack/bin/test" "$build" && ok "blood test with locked packages passed" || bad "locked packages not in the test slug"

finish
