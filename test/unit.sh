#!/usr/bin/env bash
# Unit tests for bin/detect, bin/release and bin/util/*.sh. Needs no blood,
# clang or network: releases come from a file:// mirror of fake archives.
set -euo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"
# shellcheck source=bin/util/blood-install.sh
. "$buildpack/bin/util/blood-install.sh"
# shellcheck source=bin/util/apt-install.sh
. "$buildpack/bin/util/apt-install.sh"
# shellcheck source=bin/util/common.sh
. "$buildpack/bin/util/common.sh"

work=$(mktemp -d)
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
unset BLOOD_VERSION BLOOD_APT_DEFAULTS BLOOD_APT_PACKAGES BLOOD_APP_DIR BLOOD_SKIP_APT BLOOD_CC 2>/dev/null || true

echo "== detect =="
app="$work/detect"; mkdir -p "$app"
"$buildpack/bin/detect" "$app" >/dev/null 2>&1 && bad "empty dir detected" || ok "empty dir not detected"
touch "$app/package.blood"
check "package.blood detected" "Blood" "$("$buildpack/bin/detect" "$app")"
rm "$app/package.blood"; touch "$app/workspace.blood"
check "workspace.blood detected" "Blood" "$("$buildpack/bin/detect" "$app")"

echo "== release =="
rel="$work/release"; mkdir -p "$rel/bin"
check "no binary -> no default process" "default_process_types: {}" "$("$buildpack/bin/release" "$rel" | tail -1)"
printf '#!/bin/sh\n' > "$rel/bin/hello"; chmod +x "$rel/bin/hello"
check "binary that doesn't listen -> no default process" "default_process_types: {}" "$("$buildpack/bin/release" "$rel" | tail -1)"
printf '#!/bin/sh\n#\0listen\0\n' > "$rel/bin/hello"
check "binary that listens -> default web" "  web: bin/hello" "$("$buildpack/bin/release" "$rel" | tail -1)"

echo "== blood_binary_listens =="
b="$work/bins"; mkdir -p "$b"
printf 'a\0listen\0b' > "$b/listens"
printf 'a\0listener\0b\0listen_on\0' > "$b/similar"
printf 'nothing here' > "$b/plain"
blood_binary_listens "$b/listens" && ok "NUL-delimited listen found" || bad "listen not found"
blood_binary_listens "$b/similar" && bad "listener/listen_on matched" || ok "only an exact listen matches"
blood_binary_listens "$b/plain" && bad "plain file matched" || ok "plain file doesn't listen"
blood_binary_listens "$b/missing" && bad "missing file matched" || ok "missing file doesn't listen"

echo "== manifest pin =="
m="$work/manifest"; mkdir -p "$m"
check "no manifest -> no pin" "" "$(blood_manifest_pin "$m")"
printf 'Package {\n    name: "a"\n}\n' > "$m/package.blood"
check "no toolchain field -> no pin" "" "$(blood_manifest_pin "$m")"
printf 'Package {\n    name: "a"\n    // toolchain: "9.9.9"\n    toolchain: "0.0.19"\n}\n' > "$m/package.blood"
check "package.blood pin (comment ignored)" "0.0.19" "$(blood_manifest_pin "$m")"
printf 'Package { name: "a", toolchain: "0.0.7" }\n' > "$m/package.blood"
check "single-line manifest pin" "0.0.7" "$(blood_manifest_pin "$m")"
printf 'Workspace {\n    members: ["a"]\n    toolchain: "0.0.18"\n}\n' > "$m/workspace.blood"
check "workspace.blood wins over package.blood" "0.0.18" "$(blood_manifest_pin "$m")"
check "package name (single line)" "a" "$(blood_package_name "$m")"
printf 'Package {\n    name: "b"\n    deps: [\n        Dep { name: "regex", source: .Blood }\n    ]\n}\n' > "$m/package.blood"
check "package name (deps ignored)" "b" "$(blood_package_name "$m")"

echo "== version resolution =="
check "pin used" "0.0.18" "$(blood_resolve_version "$m")"
check "BLOOD_VERSION overrides pin" "0.0.5" "$(BLOOD_VERSION=0.0.5 blood_resolve_version "$m")"
check "leading v stripped" "0.0.5" "$(BLOOD_VERSION=v0.0.5 blood_resolve_version "$m")"
BLOOD_VERSION=0.1 blood_resolve_version "$m" >/dev/null 2>&1 && bad "0.1 accepted" || ok "invalid version rejected"
printf 'Workspace { members: [], toolchain: "main" }\n' > "$m/workspace.blood"
blood_resolve_version "$m" >/dev/null 2>&1 && bad "pin 'main' accepted" || ok "invalid pin rejected"

echo "== blood_install =="
mirror="$work/mirror"
make_fake_release "$mirror" 0.0.19
make_fake_release "$mirror" 0.0.20
tc="$work/toolchains"
out=$( (BLOOD_DOWNLOAD_URL="file://$mirror" blood_install 0.0.19 "$tc" && command -v blood) 2>&1 )
echo "$out" | grep -q "Downloading Blood 0.0.19" && ok "downloads" || bad "no download: $out"
check "blood on PATH" "$tc/v0.0.19/blood" "$(echo "$out" | tail -1)"
[[ -s $tc/v0.0.19/std-store/sysroot.k2 ]] && ok "std-store installed" || bad "no std-store"
out=$(BLOOD_DOWNLOAD_URL="file:///nonexistent" blood_install 0.0.19 "$tc" 2>&1)
echo "$out" | grep -q "Using cached Blood 0.0.19" && ok "cache reused" || bad "cache not reused: $out"
BLOOD_DOWNLOAD_URL="file://$mirror" blood_install 0.0.20 "$tc" >/dev/null 2>&1
[[ -x $tc/v0.0.20/blood && ! -e $tc/v0.0.19 ]] && ok "new version replaces the old one" || bad "old toolchain kept: $(ls "$tc")"

host=$(blood_host)
cp -r "$mirror/v0.0.20" "$mirror/v0.0.21"
mv "$mirror/v0.0.21/blood-0.0.20-$host.tar.gz" "$mirror/v0.0.21/blood-0.0.21-$host.tar.gz"
printf '%064d  blood-0.0.21-%s.tar.gz\n' 0 "$host" > "$mirror/v0.0.21/SHA256SUMS.txt"
BLOOD_DOWNLOAD_URL="file://$mirror" blood_install 0.0.21 "$tc" >/dev/null 2>&1 \
  && bad "bad checksum accepted" || ok "bad checksum rejected"
[[ ! -e $tc/v0.0.21 && -x $tc/v0.0.20/blood ]] && ok "failed install leaves the cache alone" || bad "cache changed"
: > "$mirror/v0.0.21/SHA256SUMS.txt"
BLOOD_DOWNLOAD_URL="file://$mirror" blood_install 0.0.21 "$tc" >/dev/null 2>&1 \
  && bad "missing checksum accepted" || ok "missing checksum rejected"
BLOOD_DOWNLOAD_URL="file://$mirror" blood_install 0.0.99 "$tc" >/dev/null 2>&1 \
  && bad "missing release accepted" || ok "missing release rejected"

echo "== apt package list =="
check "defaults" "clang lld" "$(blood_apt_packages | tr '\n' ' ' | sed 's/ $//')"
a="$work/apt-app"; mkdir -p "$a"
printf '# extras\nlibssl-dev\nclang  # dup\n:repo:deb http://x y z\nhttp://x/y.deb\n' > "$a/Aptfile"
check "Aptfile extras, dedup, unsupported lines skipped" "clang lld libssl-dev" \
  "$(BLOOD_APP_DIR="$a" blood_apt_packages 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
check "BLOOD_APT_PACKAGES extras" "clang lld cmake" \
  "$(BLOOD_APT_PACKAGES=cmake blood_apt_packages | tr '\n' ' ' | sed 's/ $//')"
check "BLOOD_APT_DEFAULTS replaces defaults" "clang-19 lld-19" \
  "$(BLOOD_APT_DEFAULTS="clang-19 lld-19" blood_apt_packages | tr '\n' ' ' | sed 's/ $//')"

echo "== apt guards and clang check =="
out=$(BLOOD_SKIP_APT=1 blood_apt_install "$work/a" "$work/c" 2>&1) && ok "skip flag returns 0" || bad "skip flag failed"
echo "$out" | grep -q "BLOOD_SKIP_APT set" && ok "skip message" || bad "no skip message"
fake="$work/fakebin"
write_stub_clang "$fake"
PATH="$fake:$PATH" blood_check_clang >/dev/null && ok "clang 18 accepted" || bad "clang 18 rejected"
printf '#!/bin/sh\necho "clang version 14.0.0"\n' > "$work/clang14"; chmod +x "$work/clang14"
BLOOD_CC="$work/clang14" blood_check_clang >/dev/null 2>&1 && bad "clang 14 accepted" || ok "clang 14 rejected"
BLOOD_CC="$work/nope" blood_check_clang >/dev/null 2>&1 && bad "missing clang accepted" || ok "missing clang rejected"
if command -v apt-get >/dev/null 2>&1; then
  echo "  skip: apt-get present, can't exercise the no-apt paths"
else
  PATH="$fake:$PATH" blood_apt_install "$work/a" "$work/c" >/dev/null && ok "no apt + clang -> existing clang" || bad "no apt + clang failed"
  # shellcheck disable=SC2123 # an empty PATH is the point
  (PATH=/nonexistent; blood_apt_install "$work/a" "$work/c") >/dev/null 2>&1 && bad "no apt + no clang passed" || ok "no apt + no clang fails"
fi

echo "== export_env_dir =="
envd="$work/env"; mkdir -p "$envd"
echo "x.main" > "$envd/BLOOD_ENTRY"; echo "/evil" > "$envd/PATH"; echo "z" > "$envd/LD_PRELOAD"
got=$(unset BLOOD_ENTRY; export_env_dir "$envd"; echo "$BLOOD_ENTRY|$PATH|${LD_PRELOAD:-}")
check "config vars exported, PATH/LD_* skipped" "x.main|$PATH|" "$got"

finish
