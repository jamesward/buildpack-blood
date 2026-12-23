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

# blood_package_name <APP_DIR>
#   Prints the `name:` of the root package.blood (empty when there is none).
blood_package_name() {
  local app_dir=$1
  [[ -f $app_dir/package.blood ]] || return 0
  sed -nE 's/^[[:space:]]*(Package[[:space:]]*\{[[:space:]]*)?name[[:space:]]*:[[:space:]]*"([^"]+)".*/\2/p' "$app_dir/package.blood" | head -1
}
