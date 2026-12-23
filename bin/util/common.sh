# bin/util/common.sh
# Sourced by bin/compile, bin/test-compile and bin/test.

# shellcheck shell=bash

status() { echo "-----> $*"; }
warn()   { echo " !     $*" >&2; }
fail()   { echo " !     $*" >&2; exit 1; }

# export_env_dir <ENV_DIR>
#   Heroku passes config vars as a directory of files (name = var, content =
#   value). Export them so the build sees them, except vars that would let a
#   config var hijack the build environment.
export_env_dir() {
  local env_dir=${1:-}
  [[ -n $env_dir && -d $env_dir ]] || return 0
  local f name
  for f in "$env_dir"/*; do
    [[ -f $f ]] || continue
    name=$(basename "$f")
    [[ $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    case "$name" in
      PATH|GIT_DIR|LD_*|HOME|BASH_ENV|ENV|IFS) continue ;;
    esac
    export "$name=$(cat "$f")"
  done
}

# blood_binary_listens <FILE>
#   Succeeds when the executable imports libc's `listen`, i.e. it opens a
#   server socket. Blood programs link libc dynamically, so this holds for any
#   server, whichever library it listens through. Uses `nm` when it can read
#   the file, else looks for a NUL-delimited `listen` string (the dynamic
#   symbol table stores names that way).
blood_binary_listens() {
  local f=$1 syms
  [[ -f $f ]] || return 1
  if command -v nm >/dev/null 2>&1 && syms=$(nm -D --undefined-only "$f" 2>/dev/null); then
    printf '%s\n' "$syms" | awk '{print $NF}' | sed 's/@.*//' | grep -qx 'listen'
  else
    tr '\0' '\n' < "$f" | grep -qx 'listen'
  fi
}

# blood_package_name <APP_DIR>
#   Prints the `name:` of the root package.blood (empty when there is none).
blood_package_name() {
  local app_dir=$1
  [[ -f $app_dir/package.blood ]] || return 0
  sed -nE 's/^[[:space:]]*(Package[[:space:]]*\{[[:space:]]*)?name[[:space:]]*:[[:space:]]*"([^"]+)".*/\2/p' "$app_dir/package.blood" | head -1
}
