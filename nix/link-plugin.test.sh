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
}
run() { bash "$script" "$link" "$new" "$store" 2>/dev/null; }

test_creates_a_missing_link() {
  setup; rm -rf "${T:?}/home"
  run || fail "failed"
  [[ $(readlink "$link") == "$new" ]] || fail "not linked"
}

test_moves_its_own_older_link() {
  setup; ln -s "$old" "$link"
  run || fail "failed"
  [[ $(readlink "$link") == "$new" ]] || fail "not moved"
  [[ -d $old ]] || fail "touched the old target"
}

test_keeps_a_real_directory() {
  setup; mkdir "$link"; echo edit >"$link/Main.qml"
  run || fail "failed"
  [[ -d $link && ! -L $link && $(cat "$link/Main.qml") == edit ]] || fail "replaced the directory"
}

test_keeps_a_link_elsewhere() {
  setup; mkdir "$T/checkout"; ln -s "$T/checkout" "$link"
  run || fail "failed"
  [[ $(readlink "$link") == "$T/checkout" ]] || fail "moved a link of the user's"
}

test_keeps_a_store_link_to_another_path() {
  setup; mkdir -p "$store/cccc-other/share/other/plugin"; ln -s "$store/cccc-other/share/other/plugin" "$link"
  run || fail "failed"
  [[ $(readlink "$link") == "$store/cccc-other/share/other/plugin" ]] || fail "moved another package's link"
}

test_keeps_a_deeper_store_link() {
  setup; mkdir -p "$store/dddd-x/nested/share/pkg/plugin"; ln -s "$store/dddd-x/nested/share/pkg/plugin" "$link"
  run || fail "failed"
  [[ $(readlink "$link") == "$store/dddd-x/nested/share/pkg/plugin" ]] || fail "moved a link it didn't make"
}

test_keeps_a_file() {
  setup; echo x >"$link"
  run || fail "failed"
  [[ ! -L $link && $(cat "$link") == x ]] || fail "replaced a file"
}

test_second_run_changes_nothing() {
  setup; run; before=$(stat -c %i "$link"); run || fail "failed"
  [[ $(stat -c %i "$link") == "$before" ]] || fail "relinked an up-to-date link"
  [[ -z $(find "$T/home/plugins" -name 'id.new.*') ]] || fail "left a temporary link"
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
