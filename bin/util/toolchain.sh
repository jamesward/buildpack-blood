# bin/util/toolchain.sh
# Sourced by bin/compile and bin/test-compile.
#
# Defines:
#   blood_setup_toolchain <APP_DIR> <BLOOD_TOOLCHAINS_DIR> <APT_ROOT> <APT_CACHE_DIR> [PROFILE_DIR]
#       Installs Blood (unless BLOOD_SKIP_INSTALL=1, which uses the `blood`
#       already on PATH) and Clang/lld (unless BLOOD_SKIP_APT=1), checks
#       Clang is 16+, and sets the
#       BLOOD_TOOLCHAIN* env so `blood` never downloads a second toolchain
#       behind the buildpack's back.

# shellcheck shell=bash

_tc_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=bin/util/blood-install.sh
. "$_tc_dir/blood-install.sh"
# shellcheck source=bin/util/apt-install.sh
. "$_tc_dir/apt-install.sh"

blood_setup_toolchain() {
  local app_dir=$1 toolchains=$2 apt_root=$3 apt_cache=$4 profile_dir=${5:-}

  if [[ -n ${BLOOD_SKIP_INSTALL:-} ]]; then
    command -v blood >/dev/null 2>&1 \
      || { _bi_warn "BLOOD_SKIP_INSTALL is set but there is no blood on PATH"; return 1; }
    _bi_status "BLOOD_SKIP_INSTALL set, using $(command -v blood) ($(blood --version 2>/dev/null | head -1))"
  else
    local ver
    ver=$(blood_resolve_version "$app_dir") || return 1
    if [[ -n ${BLOOD_VERSION:-} ]]; then
      _bi_status "Blood version $ver (from BLOOD_VERSION)"
      # BLOOD_VERSION overrides a manifest pin, so tell blood to use itself.
      export BLOOD_TOOLCHAIN=local
    elif [[ -n $(blood_manifest_pin "$app_dir") ]]; then
      _bi_status "Blood version $ver (from the manifest toolchain pin)"
    else
      _bi_status "Blood version $ver (latest release; pin one with toolchain: \"$ver\" in package.blood)"
    fi
    blood_install "$ver" "$toolchains" || return 1
  fi
  export BLOOD_TOOLCHAIN_AUTO=0

  BLOOD_APP_DIR="$app_dir" blood_apt_install "$apt_root" "$apt_cache" "$profile_dir" || return 1
  # With BLOOD_SKIP_APT the environment owns the toolchain; a wrapper such as
  # the Nix one may supply clang only inside blood's own process.
  [[ -n ${BLOOD_SKIP_APT:-} ]] || blood_check_clang
}
