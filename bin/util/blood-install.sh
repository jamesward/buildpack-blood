# bin/util/blood-install.sh
# Sourced by bin/compile and bin/test-compile.
#
# Installs a prebuilt Blood compiler release (the `blood` binary plus its
# precompiled `std-store`, which must stay side by side) from GitHub releases,
# verified against the release's SHA256SUMS.txt.
#
# Defines:
#   blood_manifest_pin <APP_DIR>
#       Prints the root `toolchain: "X.Y.Z"` pin from workspace.blood (else
#       package.blood), or nothing when there is no pin.
#   blood_resolve_version <APP_DIR>
#       Prints the version to install: $BLOOD_VERSION, else the manifest pin,
#       else the latest release.
#   blood_install <VERSION> <TOOLCHAINS_DIR>
#       Installs into <TOOLCHAINS_DIR>/v<VERSION> (reused when already there)
#       and puts it first on PATH. Sets BLOOD_INSTALL_DIR.
#
# Environment:
#   BLOOD_TOOLCHAIN_REPO  release repository (default anomalyco/blood)
#   BLOOD_DOWNLOAD_URL    release download base URL; the default is
#                         https://github.com/$BLOOD_TOOLCHAIN_REPO/releases/download.
#                         The tests point it at a file:// mirror.

# shellcheck shell=bash

BLOOD_DEFAULT_REPO=anomalyco/blood

_bi_status() { echo "-----> $*"; }
_bi_warn()   { echo " !     $*" >&2; }

blood_is_semver() {
  [[ ${1:-} =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
}

blood_manifest_pin() {
  local app_dir=$1 f
  for f in "$app_dir/workspace.blood" "$app_dir/package.blood"; do
    [[ -f $f ]] || continue
    # Manifests are flat records, so a line-oriented match on the first
    # `toolchain: "..."` (ignoring `//` comments) is enough.
    sed -e 's://.*$::' "$f" \
      | sed -nE 's/.*(^|[^A-Za-z0-9_])toolchain[[:space:]]*:[[:space:]]*"([^"]*)".*/\2/p' \
      | head -1
    return 0
  done
}

blood_latest_version() {
  local repo=${BLOOD_TOOLCHAIN_REPO:-$BLOOD_DEFAULT_REPO} url tag
  url=$(curl -fsSLI --proto '=https' --connect-timeout 30 --max-time 60 -o /dev/null \
          -w '%{url_effective}' "https://github.com/$repo/releases/latest" 2>/dev/null) || true
  tag=${url##*/releases/tag/}
  [[ -n $url && $tag != "$url" ]] || return 1
  printf '%s\n' "${tag#v}"
}

blood_resolve_version() {
  local app_dir=$1 ver
  if [[ -n ${BLOOD_VERSION:-} ]]; then
    ver=${BLOOD_VERSION#v}
    if [[ $ver == latest ]]; then
      ver=$(blood_latest_version) || { _bi_warn "could not resolve the latest Blood release"; return 1; }
    fi
  else
    ver=$(blood_manifest_pin "$app_dir")
    if [[ -z $ver ]]; then
      ver=$(blood_latest_version) || { _bi_warn "could not resolve the latest Blood release"; return 1; }
    fi
  fi
  if ! blood_is_semver "$ver"; then
    _bi_warn "invalid Blood version '$ver' (expected X.Y.Z)"
    return 1
  fi
  printf '%s\n' "$ver"
}

blood_host() {
  case "$(uname -sm)" in
    "Linux x86_64")  echo linux-x86_64 ;;
    "Linux aarch64") echo linux-arm64 ;;
    "Darwin arm64")  echo macos-arm64 ;;
    *) return 1 ;;
  esac
}

_blood_install_complete() {
  [[ -x $1/blood && -s $1/std-store/sysroot.k2 ]]
}

_blood_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  else shasum -a 256 "$1" | awk '{print $1}'
  fi
}

blood_install() {
  local ver=${1:-} toolchains=${2:-}
  if [[ -z $ver || -z $toolchains ]]; then
    _bi_warn "blood_install: <version> and <toolchains_dir> are required"
    return 1
  fi
  local dir="$toolchains/v$ver"

  if _blood_install_complete "$dir"; then
    _bi_status "Using cached Blood $ver"
  else
    local host repo base archive tmp want got
    host=$(blood_host) || { _bi_warn "no prebuilt Blood for $(uname -sm)"; return 1; }
    repo=${BLOOD_TOOLCHAIN_REPO:-$BLOOD_DEFAULT_REPO}
    base=${BLOOD_DOWNLOAD_URL:-https://github.com/$repo/releases/download}
    archive="blood-$ver-$host.tar.gz"

    _bi_status "Downloading Blood $ver ($host)"
    mkdir -p "$toolchains"
    tmp=$(mktemp -d "$toolchains/.download.XXXXXX")
    if ! curl -fsSL --retry 3 --connect-timeout 30 -o "$tmp/$archive" "$base/v$ver/$archive" \
       || ! curl -fsSL --retry 3 --connect-timeout 30 -o "$tmp/SHA256SUMS.txt" "$base/v$ver/SHA256SUMS.txt"; then
      rm -rf "$tmp"
      _bi_warn "could not download Blood $ver from $base/v$ver"
      return 1
    fi

    want=$(awk -v n="$archive" '$2 == n || $2 == "*" n || $2 == "./" n {print tolower($1)}' "$tmp/SHA256SUMS.txt" | sort -u)
    got=$(_blood_sha256 "$tmp/$archive")
    if [[ -z $want || $want == *$'\n'* || $want != "$got" ]]; then
      rm -rf "$tmp"
      _bi_warn "SHA-256 check failed for $archive"
      return 1
    fi

    mkdir "$tmp/install"
    if ! tar -xzf "$tmp/$archive" -C "$tmp/install" || ! _blood_install_complete "$tmp/install"; then
      rm -rf "$tmp"
      _bi_warn "$archive does not hold blood and std-store at its root"
      return 1
    fi

    # Keep one toolchain in the cache: each one is several hundred MB.
    _blood_rm_tree "$dir"
    local old
    for old in "$toolchains"/v*; do
      [[ -d $old ]] && _blood_rm_tree "$old"
    done
    mv "$tmp/install" "$dir"
    rm -rf "$tmp"
  fi

  # shellcheck disable=SC2034 # read by the callers
  BLOOD_INSTALL_DIR=$dir
  export PATH="$dir:$PATH"
  _bi_status "Blood ready: $("$dir/blood" --version 2>/dev/null | head -1)"
}

# std-store ships read-only directories; make them writable before removal.
_blood_rm_tree() {
  [[ -e $1 ]] || return 0
  chmod -R u+w "$1" 2>/dev/null || true
  rm -rf -- "$1"
}
