#!/usr/bin/env bash
# Links an Omarchy shell plugin into ~/.config/omarchy/plugins for the NixOS
# module, at every login (a systemd user service):
#
#   link-plugin.sh <link> <target> <store dir> <state file>
#
# The service only ever changes a link it made itself: <state file> records
# the target of the last link it made, and only a link still pointing there is
# moved to <target>. Where nothing is, the link is made without replacing
# anything that appears in the meantime. Anything else at <link> is the
# user's (a checkout, a copy with local edits, a link of their own, a link
# pinned to some package in the store) and stays as it is, with one
# exception: a link into the store, to the same path inside a package as
# <target> (…/share/<name>/plugin), that no longer resolves. It points at a
# package that was garbage-collected, as the module's links before this
# service did, so it is moved too.
#
# Moving the link swaps the new one in atomically and looks at what came out:
# if it isn't the link that was checked, it goes back. Needs mv --exchange
# (coreutils 9.5) and a file system that can swap; otherwise the link stays.
set -euo pipefail

link=$1 target=$2 store=${3%/} state=$4

say() { echo "$link: $*" >&2; }

# <target> without the store and the package's own folder: share/<name>/plugin.
inside=${target#"$store"/}
inside=${inside#*/}

record() {
  local tmp
  mkdir -p -- "$(dirname -- "$state")"
  tmp=$(mktemp -- "$state.XXXXXX")
  printf '%s\n' "$target" >"$tmp"
  mv -Tf -- "$tmp" "$state"
}

# Puts a link to <target> in the place of the link to $1, or leaves what is
# there and ends the script. Nothing but those two links is ever deleted.
swap() {
  local dir out
  dir=$(mktemp -d -- "$(dirname -- "$link")/.${link##*/}.XXXXXX")
  out=$dir/link
  ln -sT -- "$target" "$out"
  if ! mv -T --exchange -- "$out" "$link" 2>/dev/null; then
    rm -f -- "$out"
    rmdir -- "$dir"
    say "couldn't be swapped, or is gone; leaving it."
    exit 0
  fi
  if [[ -L $out && $(readlink -- "$out") == "$1" ]]; then
    rm -f -- "$out"
    rmdir -- "$dir"
    return
  fi
  # Something else took the link's place after the check: put it back.
  mv -T --exchange -- "$out" "$link" 2>/dev/null ||
    mv -nT -- "$out" "$link" 2>/dev/null || true
  if [[ -L $out && $(readlink -- "$out") == "$target" ]]; then
    rm -f -- "$out"
  fi
  if rmdir -- "$dir" 2>/dev/null; then
    say "changed meanwhile; leaving it."
  else
    say "kept changing; what was there is in $out."
  fi
  exit 0
}

recorded=
[[ -f $state ]] && recorded=$(<"$state")

if [[ -L $link ]]; then
  current=$(readlink -- "$link")
  [[ $current == "$target" ]] && exit 0
  if [[ -n $recorded && $current == "$recorded" ]]; then
    : # the link this service made last
  elif [[ ! -e $link && $current == "$store"/*/"$inside" && ${current#"$store"/} != */*/"$inside" ]]; then
    say "points at a package that is gone; moving it."
  else
    say "is a link this service didn't make; leaving it (remove it to use the packaged plugin)."
    exit 0
  fi
  swap "$current"
elif [[ -e $link ]]; then
  say "is not a link; leaving it (remove it to use the packaged plugin)."
  exit 0
else
  mkdir -p -- "$(dirname -- "$link")"
  # No -f: whatever appeared at <link> since the check above stays. -T: if
  # that is a directory, the link isn't made inside it either.
  if ! ln -sT -- "$target" "$link" 2>/dev/null; then
    say "appeared meanwhile; leaving it."
    exit 0
  fi
fi
record
