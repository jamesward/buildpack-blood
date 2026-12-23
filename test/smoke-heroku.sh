#!/usr/bin/env bash
# Real end-to-end test of the full Heroku build path, meant to run inside a
# heroku/heroku:<stack>-build image (test/smoke-docker.sh does that): it
# downloads the pinned Blood release from GitHub and installs clang/lld via
# apt exactly as a Heroku deploy does.
#
# Usage: test/smoke-heroku.sh [SLUG_OUT_DIR]
#   SLUG_OUT_DIR  when given, the hello-blood slug is copied there and the
#                 hello-http slug to SLUG_OUT_DIR/http, so the caller can run
#                 them in the runtime image.
# Env: SMOKE_CACHE  CACHE_DIR to use (default: a temp dir).
set -euo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"

out_dir=${1:-}
work=$(mktemp -d)
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
cache=${SMOKE_CACHE:-$work/cache}
mkdir -p "$cache"
export STACK=${STACK:-unknown}
unset BLOOD_VERSION BLOOD_ENTRY BLOOD_BIN_NAME BLOOD_BUILD_FLAGS BLOOD_SKIP_INSTALL BLOOD_SKIP_APT BLOOD_TOOLCHAIN BLOOD_CC 2>/dev/null || true

echo "== compile (stack $STACK) =="
build="$work/build"
stage_fixture hello-blood "$build"
check "detect" "Blood" "$("$buildpack/bin/detect" "$build")"
"$buildpack/bin/compile" "$build" "$cache"
check "slug holds only bin and Procfile" "Procfile bin" "$(ls -A "$build" | sort | tr '\n' ' ' | sed 's/ $//')"
check "bin/hello runs" "hello from blood" "$("$build/bin/hello")"
check "release: no default process (hello doesn't listen)" "default_process_types: {}" "$("$buildpack/bin/release" "$build" | tail -1)"
if [[ -n $out_dir ]]; then
  mkdir -p "$out_dir"
  cp -R "$build"/. "$out_dir"/
fi

echo "== pkg/http app (fetches its dependencies) =="
build="$work/http"
stage_fixture hello-http "$build"
"$buildpack/bin/compile" "$build" "$cache"
check "slug holds only bin and Procfile" "Procfile bin" "$(ls -A "$build" | sort | tr '\n' ' ' | sed 's/ $//')"
PORT=5055 "$build/bin/web" & server=$!
got=""
for _ in $(seq 50); do
  got=$(curl -fsS http://127.0.0.1:5055/ 2>/dev/null) && break
  sleep 0.2
done
kill "$server" 2>/dev/null || true
check "bin/web answers on \$PORT" "hello from blood" "$got"
check "release: bin/web listens, so it's the default web" "  web: bin/web" "$("$buildpack/bin/release" "$build" | tail -1)"
if [[ -n $out_dir ]]; then
  mkdir -p "$out_dir/http"
  cp -R "$build"/. "$out_dir/http"/
fi

echo "== second compile reuses the cache =="
rm -rf "$build"; stage_fixture hello-blood "$build"
log=$("$buildpack/bin/compile" "$build" "$cache" 2>&1) || { echo "$log"; bad "compile failed"; }
echo "$log" | grep -q "Using cached Blood" && ok "Blood from the cache" || bad "Blood downloaded again"
echo "$log" | grep -q "Reusing the cached toolchain" && ok "clang from the cache" || bad "clang downloaded again"

echo "== test-compile and test =="
# A test dyno runs from the slug with HOME at the build dir.
build="$work/app"
stage_fixture hello-blood "$build"
"$buildpack/bin/test-compile" "$build" "$cache"
HOME=$build "$buildpack/bin/test" "$build" && ok "blood test passed" || bad "blood test failed"

finish
