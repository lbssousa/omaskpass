#!/usr/bin/env bash
# link-plugin.sh against a fake home and a fake store: bash link-plugin.test.sh <link-plugin.sh>
set -uo pipefail
script=$1
pass=0 failed=0

fail() { echo "    $*" >&2; exit 1; }

setup() {
  store=$T/store
  old=$store/aaaa-pkg-1/share/pkg/plugin
  new=$store/bbbb-pkg-2/share/pkg/plugin
  mkdir -p "$old" "$new" "$T/home/plugins"
  link=$T/home/plugins/id
  state=$T/state/link/id
}
run() { bash "$script" "$link" "$new" "$store" "$state" 2>/dev/null; }
points_to() { [[ $(readlink "$link") == "$1" ]] || fail "links to $(readlink "$link"), not $1"; }

test_creates_a_missing_link_and_records_it() {
  setup; rm -rf "${T:?}/home"
  run || fail "failed"
  points_to "$new"
  [[ $(cat "$state") == "$new" ]] || fail "not recorded"
}

test_moves_the_link_it_made() {
  setup; ln -s "$old" "$link"; mkdir -p "$(dirname "$state")"; echo "$old" >"$state"
  run || fail "failed"
  points_to "$new"
  no_leftovers
  [[ $(cat "$state") == "$new" ]] || fail "not recorded"
  [[ -d $old ]] || fail "touched the old target"
}

test_keeps_a_store_link_it_did_not_make() {
  setup; ln -s "$old" "$link"
  run || fail "failed"
  points_to "$old"
  [[ ! -e $state ]] || fail "recorded a link it didn't make"
}

test_keeps_a_pinned_link_when_another_is_recorded() {
  setup; mkdir -p "$store/cccc-pkg-0/share/pkg/plugin"; ln -s "$store/cccc-pkg-0/share/pkg/plugin" "$link"
  mkdir -p "$(dirname "$state")"; echo "$old" >"$state"
  run || fail "failed"
  points_to "$store/cccc-pkg-0/share/pkg/plugin"
}

test_moves_a_link_to_a_collected_package() {
  setup; ln -s "$store/gone-pkg-0/share/pkg/plugin" "$link"
  run || fail "failed"
  points_to "$new"
}

test_keeps_a_dangling_link_elsewhere() {
  setup; ln -s "$T/nowhere" "$link"
  run || fail "failed"
  points_to "$T/nowhere"
}

test_keeps_a_real_directory() {
  setup; mkdir "$link"; echo edit >"$link/Main.qml"
  run || fail "failed"
  [[ -d $link && ! -L $link && $(cat "$link/Main.qml") == edit ]] || fail "replaced the directory"
}

test_keeps_a_link_elsewhere() {
  setup; mkdir "$T/checkout"; ln -s "$T/checkout" "$link"
  run || fail "failed"
  points_to "$T/checkout"
}

test_keeps_a_store_link_to_another_path() {
  setup; mkdir -p "$store/cccc-other/share/other/plugin"; ln -s "$store/cccc-other/share/other/plugin" "$link"
  run || fail "failed"
  points_to "$store/cccc-other/share/other/plugin"
}

test_keeps_a_file() {
  setup; echo x >"$link"
  run || fail "failed"
  [[ ! -L $link && $(cat "$link") == x ]] || fail "replaced a file"
}

# Runs the script with command $1 stubbed, to change things under it: $2 is
# shell code run before each real call ($n counts the calls, from 1).
run_racing() {
  mkdir -p "$T/bin"
  {
    echo "#!$(command -v bash)"
    printf 'PATH=%q link=%q T=%q\n' "$PATH" "$link" "$T"
    echo 'n=$(( $(cat "$T/calls" 2>/dev/null || echo 0) + 1 )); echo $n >"$T/calls"'
    echo "$2"
    printf 'exec %q "$@"\n' "$(command -v "$1")"
  } >"$T/bin/$1"
  chmod +x "$T/bin/$1"
  PATH=$T/bin:$PATH run
}
made_link() { ln -s "$old" "$link"; mkdir -p "$(dirname "$state")"; echo "$old" >"$state"; }
no_leftovers() { [[ $(ls -A "$T/home/plugins") == id ]] || fail "left $(ls -A "$T/home/plugins")"; }

# Something appears at the link after the check.
test_never_overwrites_what_appears_meanwhile() {
  setup
  run_racing ln 'echo mine >"$link"' || fail "failed"
  [[ ! -L $link && $(cat "$link") == mine ]] || fail "overwrote it"
  [[ ! -e $state ]] || fail "recorded a link it didn't make"
}

test_makes_no_link_inside_a_directory_that_appears_meanwhile() {
  setup
  run_racing ln 'mkdir "$link"' || fail "failed"
  [[ -d $link && ! -L $link && -z $(ls -A "$link") ]] || fail "touched the directory"
  [[ ! -e $state ]] || fail "recorded a link it didn't make"
}

test_puts_back_a_directory_that_replaced_the_link_meanwhile() {
  setup; made_link
  run_racing mv '[ $n = 1 ] && { rm "$link"; mkdir "$link"; echo edit >"$link/Main.qml"; }' || fail "failed"
  [[ ! -L $link && $(cat "$link/Main.qml") == edit ]] || fail "lost the directory"
  [[ $(cat "$state") == "$old" ]] || fail "recorded a link it didn't make"
  no_leftovers
}

test_puts_back_a_link_that_replaced_it_meanwhile() {
  setup; made_link; mkdir "$T/checkout"
  run_racing mv '[ $n = 1 ] && ln -sfT "$T/checkout" "$link"' || fail "failed"
  points_to "$T/checkout"
  no_leftovers
}

test_leaves_a_link_removed_meanwhile() {
  setup; made_link
  run_racing mv '[ $n = 1 ] && rm "$link"' || fail "failed"
  [[ ! -e $link && ! -L $link ]] || fail "made it again"
  [[ -z $(ls -A "$T/home/plugins") ]] || fail "left a temporary folder"
}

# Changed before the swap (a directory) and again before it's put back.
test_deletes_nothing_when_it_keeps_changing() {
  setup; made_link
  run_racing mv 'case $n in
    1) rm "$link"; mkdir "$link"; echo one >"$link/Main.qml";;
    2) rm "$link"; echo two >"$link";;
  esac' || fail "failed"
  [[ $(cat "$link/Main.qml") == one ]] || fail "lost the first"
  [[ $(cat "$T"/home/plugins/.id.*/link) == two ]] || fail "lost the second"
}

test_puts_it_back_when_the_new_link_is_gone() {
  setup; made_link
  run_racing mv 'case $n in
    1) rm "$link"; echo mine >"$link";;
    2) rm "$link";;
  esac' || fail "failed"
  [[ ! -L $link && $(cat "$link") == mine ]] || fail "lost it"
  no_leftovers
}

# An old mv, or a file system that can't swap.
test_leaves_the_link_when_it_cannot_swap() {
  setup; made_link
  run_racing mv '[ "$2" = --exchange ] && exit 1' || fail "failed"
  points_to "$old"
  [[ $(cat "$state") == "$old" ]] || fail "recorded a move it didn't make"
  no_leftovers
}

test_second_run_changes_nothing() {
  setup; run; before=$(stat -c %i "$link"); run || fail "failed"
  [[ $(stat -c %i "$link") == "$before" ]] || fail "relinked an up-to-date link"
  no_leftovers
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do
  if ( T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; "$t" ); then
    echo "ok   $t"; pass=$((pass + 1))
  else
    echo "FAIL $t"; failed=$((failed + 1))
  fi
done
echo "# link-plugin.test.sh: $pass passed, $failed failed"
(( failed == 0 ))
