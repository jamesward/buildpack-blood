#!/usr/bin/env bash
# Runs test/smoke-heroku.sh in the heroku/heroku:<STACK>-build image, then runs
# the built slug's binary in the heroku/heroku:<STACK> runtime image (which has
# no compiler), the way a dyno would.
#
# Usage: STACK=24 test/smoke-docker.sh     (STACK: 24 or 26, default 24)
# Skips (exit 0) without docker; REQUIRE_TOOLCHAIN=1 makes that a failure.
# SMOKE_CACHE=DIR keeps the build cache between runs.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
buildpack=$(cd "$here/.." && pwd)
stack=${STACK:-24}

if ! command -v docker >/dev/null 2>&1; then
  echo "SKIP: no docker"
  [[ ${REQUIRE_TOOLCHAIN:-0} == 1 ]] && exit 1
  exit 0
fi

work=$(mktemp -d)
cache_mount="$work/cache"
# Files the container writes may belong to another host uid, so remove them
# from inside a container.
cleanup() {
  docker run --rm --user 0 -v "$work:/work" "heroku/heroku:$stack-build" \
    sh -c 'rm -rf /work/slug/* /work/slug/.[!.]* /work/cache/* 2>/dev/null; chmod -R a+rwX /work 2>/dev/null' || true
  rm -rf "$work"
  if [[ -n ${SMOKE_CACHE:-} ]]; then
    docker run --rm --user 0 -v "$cache_mount:/cache" "heroku/heroku:$stack-build" chmod -R a+rwX /cache 2>/dev/null || true
  fi
}
trap cleanup EXIT
mkdir -p "$work/slug" "$work/cache"
chmod 777 "$work/slug" "$work/cache"
if [[ -n ${SMOKE_CACHE:-} ]]; then
  mkdir -p "$SMOKE_CACHE"
  cache_mount=$(cd "$SMOKE_CACHE" && pwd)
fi
# The image builds as its own user, which may map to another host uid.
chmod 777 "$cache_mount"

echo "-----> Building in heroku/heroku:$stack-build"
docker run --rm \
  -v "$buildpack:/buildpack:ro" \
  -v "$work/slug:/slug" \
  -v "$cache_mount:/cache" \
  -e STACK="heroku-$stack" \
  -e SMOKE_CACHE=/cache \
  "heroku/heroku:$stack-build" \
  /buildpack/test/smoke-heroku.sh /slug

echo "-----> Running the slugs in heroku/heroku:$stack"
out=$(docker run --rm -v "$work/slug:/app:ro" -w /app "heroku/heroku:$stack" bin/hello)
echo "       $out"
[[ $out == "hello from blood" ]] || { echo "FAIL: unexpected output from bin/hello in the runtime image"; exit 1; }
out=$(docker run --rm -v "$work/slug/http:/app:ro" -w /app -e PORT=5000 "heroku/heroku:$stack" \
  bash -c 'bin/web & for i in $(seq 50); do curl -fsS http://127.0.0.1:5000/ && exit 0; sleep 0.2; done; exit 1')
echo "       $out"
[[ $out == "hello from blood" ]] || { echo "FAIL: bin/web did not answer in the runtime image"; exit 1; }
echo "OK"
