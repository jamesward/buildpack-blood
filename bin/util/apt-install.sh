# bin/util/apt-install.sh
# Sourced by bin/compile and bin/test-compile.
#
# Blood compiles through Clang 16+ and links with lld; the Heroku stack images
# ship neither. This downloads the packages (and missing dependencies) as
# non-root with a private apt state dir, extracts them with `dpkg -x` into a
# prefix, and exports PATH, LD_LIBRARY_PATH and BLOOD_CC so `blood` finds them.
# This is the heroku-community/apt technique, so apps need no Aptfile.
#
# Defines:
#   blood_apt_packages
#       Prints the package list, one per line, de-duplicated in order:
#       $BLOOD_APT_DEFAULTS (default "clang lld") + the app's Aptfile
#       ($BLOOD_APP_DIR/Aptfile) + $BLOOD_APT_PACKAGES.
#   blood_apt_install <APT_ROOT> <CACHE_DIR> [PROFILE_DIR]
#       <APT_ROOT>    where to extract packages
#       <CACHE_DIR>   persistent cache for downloaded .debs and apt state
#       [PROFILE_DIR] when given, writes a .profile.d script that puts
#                     $HOME/.apt on PATH (used for Heroku CI test dynos, so
#                     APT_ROOT must be $HOME/.apt there)
#
# BLOOD_SKIP_APT=1 skips the step. It is also skipped when apt-get is missing
# and clang is already on PATH (a Nix shell, for example).

# shellcheck shell=bash

BLOOD_APT_DEFAULT_PACKAGES="clang lld"
BLOOD_MIN_CLANG=16

_ba_status() { echo "-----> $*"; }
_ba_warn()   { echo " !     $*" >&2; }

blood_apt_packages() {
  local -a packages=()
  # shellcheck disable=SC2206
  packages+=(${BLOOD_APT_DEFAULTS:-$BLOOD_APT_DEFAULT_PACKAGES})

  local app_dir=${BLOOD_APP_DIR:-} line
  if [[ -n $app_dir && -f $app_dir/Aptfile ]]; then
    while IFS= read -r line || [[ -n $line ]]; do
      line=${line%%#*}
      line=$(echo "$line" | tr -d '[:space:]')
      [[ -n $line ]] || continue
      case "$line" in
        :repo:*|*.deb) _ba_warn "Aptfile: ignoring unsupported line '$line'"; continue ;;
      esac
      packages+=("$line")
    done < "$app_dir/Aptfile"
  fi

  # shellcheck disable=SC2206
  [[ -n ${BLOOD_APT_PACKAGES:-} ]] && packages+=(${BLOOD_APT_PACKAGES})

  local -a seen=()
  local p q dup
  for p in "${packages[@]}"; do
    dup=0
    for q in "${seen[@]}"; do [[ $q == "$p" ]] && { dup=1; break; }; done
    if [[ $dup -eq 0 ]]; then seen+=("$p"); printf '%s\n' "$p"; fi
  done
}

# blood_check_clang: fails unless `clang` (or $BLOOD_CC) is Clang 16+.
blood_check_clang() {
  local cc=${BLOOD_CC:-clang} line major
  if ! command -v "$cc" >/dev/null 2>&1; then
    _ba_warn "clang not found; Blood needs Clang $BLOOD_MIN_CLANG+ (set BLOOD_CC or provide clang on PATH)"
    return 1
  fi
  line=$("$cc" --version 2>/dev/null | head -1)
  major=$(printf '%s\n' "$line" | sed -nE 's/.*clang version ([0-9]+).*/\1/p')
  if [[ -z $major || $major -lt $BLOOD_MIN_CLANG ]]; then
    _ba_warn "Blood needs Clang $BLOOD_MIN_CLANG+, found: ${line:-unknown}"
    return 1
  fi
  _ba_status "Clang ready: $(command -v "$cc") ($line)"
}

blood_apt_install() {
  local apt_root=${1:-} cache_dir=${2:-} profile_dir=${3:-}
  if [[ -z $apt_root || -z $cache_dir ]]; then
    _ba_warn "blood_apt_install: <apt_root> and <cache_dir> are required"
    return 1
  fi

  if [[ -n ${BLOOD_SKIP_APT:-} ]]; then
    _ba_status "BLOOD_SKIP_APT set, skipping the clang/lld install"
    return 0
  fi
  if ! command -v apt-get >/dev/null 2>&1 || ! command -v dpkg >/dev/null 2>&1; then
    if command -v "${BLOOD_CC:-clang}" >/dev/null 2>&1; then
      _ba_status "apt-get not available, using the clang already on PATH"
      return 0
    fi
    _ba_warn "apt-get/dpkg not available and no clang on PATH, so the build"
    _ba_warn "toolchain can't be installed. On Heroku use an Ubuntu-based stack"
    _ba_warn "(heroku-24 or newer)."
    return 1
  fi

  local -a pkgs=()
  IFS=$'\n' read -r -d '' -a pkgs < <(blood_apt_packages; printf '\0')
  _ba_status "Installing the build toolchain via apt: ${pkgs[*]}"

  local apt_cache="$cache_dir/apt/cache"
  local apt_state="$cache_dir/apt/state"
  local apt_srcs="$cache_dir/apt/sources"
  local stack_file="$cache_dir/apt/STACK"
  local pkgs_file="$cache_dir/apt/Packages"

  # The cache holds only while the package set and the stack are unchanged.
  local cache_hit=0
  if [[ -f $pkgs_file && "$(cat "$pkgs_file")" == "${pkgs[*]}" \
        && -f $stack_file && "$(cat "$stack_file")" == "${STACK:-}" ]]; then
    cache_hit=1
  else
    rm -rf "$cache_dir/apt"
    mkdir -p "$apt_cache/archives/partial" "$apt_state/lists/partial" "$apt_srcs/sources.list.d"
    if [[ -f /etc/apt/sources.list ]]; then
      cat /etc/apt/sources.list > "$apt_srcs/sources.list"
    else
      : > "$apt_srcs/sources.list"
    fi
    [[ -d /etc/apt/sources.list.d ]] && cp -R /etc/apt/sources.list.d/. "$apt_srcs/sources.list.d/" 2>/dev/null
  fi
  echo "${STACK:-}" > "$stack_file"
  echo "${pkgs[*]}" > "$pkgs_file"

  # The root lives in the persistent cache on deploys, so a hit with the
  # toolchain already extracted needs no download at all.
  if [[ $cache_hit -eq 1 && -x $apt_root/usr/bin/clang ]]; then
    _ba_status "Reusing the cached toolchain"
  else
    local -a apt_opts=(
      -o debug::nolocking=true
      -o "dir::cache=$apt_cache"
      -o "dir::state=$apt_state"
      -o "dir::etc::sourcelist=$apt_srcs/sources.list"
      -o "dir::etc::sourceparts=$apt_srcs/sources.list.d"
    )
    _ba_status "Updating the apt package index"
    apt-get "${apt_opts[@]}" update 2>&1 | sed 's/^/       /'
    _ba_status "Downloading packages"
    apt-get "${apt_opts[@]}" -y --allow-downgrades --allow-remove-essential --allow-change-held-packages \
      -d install --reinstall "${pkgs[@]}" 2>&1 | sed 's/^/       /'
    [[ ${PIPESTATUS[0]} -eq 0 ]] || { _ba_warn "apt-get download failed"; return 1; }

    rm -rf "$apt_root"
    mkdir -p "$apt_root"
    local deb
    for deb in "$apt_cache/archives/"*.deb; do
      [[ -e $deb ]] || continue
      dpkg -x "$deb" "$apt_root/"
    done
  fi

  _blood_export_apt_env "$apt_root"
  if [[ -n $profile_dir ]]; then
    mkdir -p "$profile_dir"
    cat > "$profile_dir/000_blood-apt.sh" <<'PROFILE'
export PATH="$HOME/.apt/usr/bin:$PATH"
export LD_LIBRARY_PATH="$HOME/.apt/usr/lib/x86_64-linux-gnu:$HOME/.apt/usr/lib/aarch64-linux-gnu:$HOME/.apt/usr/lib:${LD_LIBRARY_PATH:-}"
if [ -z "${BLOOD_CC:-}" ] && [ -x "$HOME/.apt/usr/bin/clang" ]; then export BLOOD_CC="$HOME/.apt/usr/bin/clang"; fi
PROFILE
  fi
}

_blood_export_apt_env() {
  local apt_root=$1
  export PATH="$apt_root/usr/bin:$PATH"
  export LD_LIBRARY_PATH="$apt_root/usr/lib/x86_64-linux-gnu:$apt_root/usr/lib/aarch64-linux-gnu:$apt_root/usr/lib:${LD_LIBRARY_PATH:-}"
  # When the image already has clang installed, apt fetches only the `clang`
  # metapackage, whose symlink dangles in apt_root; the system clang is then
  # used from PATH.
  if [[ -z ${BLOOD_CC:-} && -x $apt_root/usr/bin/clang ]]; then
    export BLOOD_CC="$apt_root/usr/bin/clang"
  fi
}
