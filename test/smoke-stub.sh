#!/usr/bin/env bash
# End-to-end detect -> compile -> release and test-compile -> test with a stub
# blood release (served from a file:// mirror) and a stub clang. Needs no
# toolchain or network, and exercises the install path bin/compile uses on
# Heroku.
set -euo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"

work=$(mktemp -d)
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT

mirror="$work/mirror"
make_fake_release "$mirror" 0.0.19
write_stub_clang "$work/fakebin"
export PATH="$work/fakebin:$PATH"
export BLOOD_DOWNLOAD_URL="file://$mirror"
export BLOOD_SKIP_APT=1
export STUB_LOG="$work/blood.log"
unset BLOOD_VERSION BLOOD_ENTRY BLOOD_BIN_NAME BLOOD_BUILD_FLAGS BLOOD_SKIP_INSTALL BLOOD_CC 2>/dev/null || true

echo "== package: compile =="
build="$work/build"; cache="$work/cache"; envd="$work/env"
mkdir -p "$cache" "$envd"
stage_fixture hello-blood "$build"
touch "$build/package.lock"
check "detect" "Blood" "$("$buildpack/bin/detect" "$build")"
echo "--release" > "$envd/BLOOD_BUILD_FLAGS"
out=$("$buildpack/bin/compile" "$build" "$cache" "$envd" 2>&1) || { echo "$out"; bad "compile failed"; finish; }
echo "$out" | grep -q "Blood version 0.0.19 (from the manifest toolchain pin)" && ok "pin installed" || bad "pin not used: $out"
check "slug holds only bin and Procfile" "Procfile bin" "$(ls -A "$build" | sort | tr '\n' ' ' | sed 's/ $//')"
check "bin holds only the executable" "hello" "$(ls -A "$build/bin")"
check "executable runs" "stub-binary" "$("$build/bin/hello")"
check "Procfile kept" "web: bin/hello" "$(cat "$build/Procfile")"
last=$(grep '^build' "$STUB_LOG" | tail -1)
[[ $last == "build -o "*"/bin/hello --no-color --release" ]] && ok "build args: $last" || bad "build args: $last"
check "pkg fetch ran before build" "pkg fetch --no-color|build" "$(grep -oE '^(pkg fetch --no-color|build)' "$STUB_LOG" | tr '\n' '|' | sed 's/|$//')"
[[ -x $cache/blood/toolchains/v0.0.19/blood ]] && ok "toolchain cached" || bad "toolchain not cached"
check "release: no default process for a non-server" "default_process_types: {}" "$("$buildpack/bin/release" "$build" | tail -1)"

echo "== package: second deploy reuses the cache =="
rm -rf "$build"; stage_fixture hello-blood "$build"
out=$(BLOOD_DOWNLOAD_URL=file:///nonexistent "$buildpack/bin/compile" "$build" "$cache" 2>&1) || { echo "$out"; bad "compile failed"; }
echo "$out" | grep -q "Using cached Blood 0.0.19" && ok "cached toolchain used" || bad "cache not used"

echo "== package: no Procfile, a server, BLOOD_BIN_NAME =="
rm -rf "$build"; stage_fixture hello-blood "$build"; rm "$build/Procfile"
out=$(STUB_LISTEN=1 BLOOD_BIN_NAME=server "$buildpack/bin/compile" "$build" "$cache" 2>&1) || { echo "$out"; bad "compile failed"; }
check "slug holds only bin" "bin" "$(ls -A "$build")"
echo "$out" | grep -q "so it's the web process" && ok "compile reports the web process" || bad "no web process message"
check "release defaults web" "  web: bin/server" "$("$buildpack/bin/release" "$build" | tail -1)"

echo "== package: no Procfile, not a server =="
rm -rf "$build"; stage_fixture hello-blood "$build"; rm "$build/Procfile"
out=$("$buildpack/bin/compile" "$build" "$cache" 2>&1) || { echo "$out"; bad "compile failed"; }
echo "$out" | grep -q "doesn't open a server socket" && ok "compile warns there's no web process" || bad "no warning"
check "release declares no process" "default_process_types: {}" "$("$buildpack/bin/release" "$build" | tail -1)"

echo "== workspace =="
rm -rf "$build"; stage_fixture hello-workspace "$build"
check "detect" "Blood" "$("$buildpack/bin/detect" "$build")"
out=$("$buildpack/bin/compile" "$build" "$cache" 2>&1) && bad "compile without BLOOD_ENTRY passed" || ok "compile without BLOOD_ENTRY fails"
echo "$out" | grep -q "set BLOOD_ENTRY" && ok "error names BLOOD_ENTRY" || bad "unhelpful error: $out"
: > "$STUB_LOG"
BLOOD_ENTRY=greeter.main "$buildpack/bin/compile" "$build" "$cache" >/dev/null 2>&1 || bad "compile failed"
check "binary named after the entry" "greeter" "$(ls -A "$build/bin")"
grep -q '^build greeter.main -o ' "$STUB_LOG" && ok "entry passed to blood build" || bad "entry not passed: $(cat "$STUB_LOG")"

echo "== BLOOD_VERSION override =="
make_fake_release "$mirror" 0.0.20
rm -rf "$build"; stage_fixture hello-blood "$build"
out=$(BLOOD_VERSION=0.0.20 "$buildpack/bin/compile" "$build" "$cache" 2>&1) || { echo "$out"; bad "compile failed"; }
echo "$out" | grep -q "Blood version 0.0.20 (from BLOOD_VERSION)" && ok "BLOOD_VERSION used" || bad "BLOOD_VERSION ignored"

echo "== build failure fails compile =="
rm -rf "$build"; stage_fixture hello-blood "$build"
printf '#!/bin/sh\necho "error: boom"; exit 1\n' > "$work/fakebin/blood"; chmod +x "$work/fakebin/blood"
out=$(BLOOD_SKIP_INSTALL=1 "$buildpack/bin/compile" "$build" "$cache" 2>&1) && bad "failed build passed" || ok "failed build fails compile"
echo "$out" | grep -q "error: boom" && ok "blood output shown" || bad "blood output hidden"
rm "$work/fakebin/blood"

echo "== test-compile and test =="
rm -rf "$build"; stage_fixture hello-blood "$build"
touch "$build/package.lock"
: > "$STUB_LOG"
out=$("$buildpack/bin/test-compile" "$build" "$cache" 2>&1) || { echo "$out"; bad "test-compile failed"; }
[[ -f $build/main.blood ]] && ok "source kept" || bad "source dropped"
[[ -x $build/.heroku-blood/toolchain/blood ]] && ok "blood in the test slug" || bad "blood not in the test slug"
grep -q 'heroku-blood/toolchain' "$build/.profile.d/001_blood.sh" && ok ".profile.d puts blood on PATH" || bad "no .profile.d"
grep -q '^pkg fetch' "$STUB_LOG" && ok "pkg fetch ran" || bad "pkg fetch did not run"
# A test dyno has no CACHE_DIR, and blood must come from the slug.
out=$(env -u BLOOD_DOWNLOAD_URL BLOOD_TEST_ARGS="-k greets" "$buildpack/bin/test" "$build" 2>&1) || { echo "$out"; bad "test failed"; }
grep -q '^test --no-color -k greets' "$STUB_LOG" && ok "blood test ran with BLOOD_TEST_ARGS" || bad "blood test args: $(cat "$STUB_LOG")"

finish
