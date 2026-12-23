# test/lib.sh: helpers shared by the test scripts.
# shellcheck shell=bash

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
buildpack=$(cd "$here/.." && pwd)

export LC_ALL=C

pass=0
failed=0
ok()   { echo "  ok: $*"; pass=$((pass + 1)); }
bad()  { echo "  FAIL: $*"; failed=$((failed + 1)); }
check() { # <desc> <expected> <actual>
  if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1"; echo "    expected: [$2]"; echo "    actual:   [$3]"; fi
}
finish() {
  echo
  echo "results: $pass passed, $failed failed"
  [[ $failed -eq 0 ]] || exit 1
  echo "OK"
}

# stage_fixture <name> <dest>: copies test/fixtures/<name> without build output.
stage_fixture() {
  mkdir -p "$2"
  tar -C "$here/fixtures/$1" -cf - --exclude='./.blood' . | tar -C "$2" -xf -
}

# write_stub_blood <path>
#   A fake `blood` that logs its arguments to $STUB_LOG and fakes `build -o OUT`
#   by writing a small script to OUT (one that looks like a server when
#   STUB_LISTEN=1).
write_stub_blood() {
  # An absolute bash path: the Nix build sandbox has no /usr/bin/env.
  echo "#!$(command -v bash)" > "$1"
  cat >> "$1" <<'EOF'
printf '%s\n' "$*" >> "${STUB_LOG:-/dev/null}"
case "${1:-}" in
  --version) echo "blood 0.0.0-stub"; exit 0 ;;
  build)
    shift
    out=""
    while [[ $# -gt 0 ]]; do
      case "$1" in -o) out=$2; shift ;; esac
      shift
    done
    [[ -n $out ]] || out=./app
    mkdir -p "$(dirname "$out")"
    mkdir -p .blood/store && echo store > .blood/store/data
    printf '#!/bin/sh\necho stub-binary\n' > "$out"
    # STUB_LISTEN=1 fakes a server: a NUL-delimited `listen`, as in an ELF
    # dynamic symbol table.
    [[ -z ${STUB_LISTEN:-} ]] || printf '#\0listen\0\n' >> "$out"
    chmod +x "$out"
    echo "ok: built -> $out"
    ;;
  test) echo "ok passed=1" ;;
  pkg) echo "ok: pkg $*" ;;
esac
exit 0
EOF
  chmod +x "$1"
}

# write_stub_clang <dir>: a fake clang 18 in <dir>.
write_stub_clang() {
  mkdir -p "$1"
  printf '#!/bin/sh\necho "Ubuntu clang version 18.1.3 (1ubuntu1)"\n' > "$1/clang"
  chmod +x "$1/clang"
}

# make_fake_release <mirror_dir> <version>
#   Lays out <mirror_dir>/v<version>/{blood-<version>-<host>.tar.gz,SHA256SUMS.txt}
#   like a GitHub release, holding a stub blood and std-store/sysroot.k2.
make_fake_release() {
  local mirror=$1 ver=$2 host stage
  # shellcheck source=../bin/util/blood-install.sh
  . "$buildpack/bin/util/blood-install.sh"
  host=$(blood_host)
  stage=$(mktemp -d)
  write_stub_blood "$stage/blood"
  mkdir -p "$stage/std-store"
  echo sysroot > "$stage/std-store/sysroot.k2"
  chmod a-w "$stage/std-store"
  mkdir -p "$mirror/v$ver"
  tar -C "$stage" -czf "$mirror/v$ver/blood-$ver-$host.tar.gz" blood std-store
  (cd "$mirror/v$ver" && sha256sum "blood-$ver-$host.tar.gz" > SHA256SUMS.txt)
  chmod -R u+w "$stage"
  rm -rf "$stage"
}
