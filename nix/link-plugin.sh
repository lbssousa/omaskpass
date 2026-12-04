#!/usr/bin/env bash
# Links an Omarchy shell plugin into ~/.config/omarchy/plugins for the NixOS
# module, at every login (a systemd user service):
#
#   link-plugin.sh <link> <target> <store dir>
#
# The link is only made where nothing is, or moved when it is one the module
# made before: a symlink into the store, to the same path inside a package as
# <target> (…/share/<name>/plugin). Anything else at <link> is the user's (a
# checkout, a copy with local edits, a link of their own) and stays as it is.
set -euo pipefail

link=$1 target=$2 store=${3%/}

# <target> without the store and the package's own folder: share/<name>/plugin.
inside=${target#"$store"/}
inside=${inside#*/}

managed() {
  local current
  current=$(readlink -- "$1") || return 1
  [[ $current == "$store"/*/"$inside" && ${current#"$store"/} != */*/"$inside" ]]
}

if [[ -L $link ]]; then
  [[ $(readlink -- "$link") == "$target" ]] && exit 0
  if ! managed "$link"; then
    echo "$link is a link of your own; leaving it." >&2
    exit 0
  fi
elif [[ -e $link ]]; then
  echo "$link is not a link; leaving it (remove it to use the packaged plugin)." >&2
  exit 0
fi

mkdir -p -- "$(dirname -- "$link")"
tmp=$(mktemp -u -- "$link.new.XXXXXX")
ln -s -- "$target" "$tmp"
# Replaces the old link (never a directory: -T) in one step.
mv -Tf -- "$tmp" "$link"
