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

# Something appears at the link after the check: a stubbed mkdir makes it.
test_never_overwrites_what_appears_meanwhile() {
  setup; mkdir -p "$T/bin"
  printf '#!%s\n%q "$@"\necho mine >%q\n' "$(command -v bash)" "$(command -v mkdir)" "$link" >"$T/bin/mkdir"
  chmod +x "$T/bin/mkdir"
  PATH=$T/bin:$PATH run || fail "failed"
  [[ ! -L $link && $(cat "$link") == mine ]] || fail "overwrote it"
  [[ ! -e $state ]] || fail "recorded a link it didn't make"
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
