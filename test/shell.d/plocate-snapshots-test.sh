#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# Both refreshes have to prune alike, or an AUR install would index every
# snapshot the scheduled run leaves out.
drop_in="$ROOT/default/systemd/system/plocate-updatedb.service.d/10-omarchy.conf"
scheduled=$(sed -n 's|^ExecStart=/usr/bin/updatedb ||p' "$drop_in")
on_install=$(sed -n 's|^ *sudo updatedb ||p' "$ROOT/bin/omarchy-pkg-aur-install")
[[ -n $scheduled && $scheduled == "$on_install" ]] ||
  fail "the scheduled and AUR locate refreshes use the same options" "scheduled: $scheduled
on install: $on_install"
pass "the scheduled and AUR locate refreshes use the same options"

if ! command -v updatedb >/dev/null || ! command -v plocate >/dev/null; then
  skip "locate leaves out the snapshots of every subvolume (plocate is not installed)"
  exit 0
fi

test_tmp=$(mktemp -d)
trap 'rm -rf "$test_tmp"' EXIT

# Snapper keeps a .snapshots at the top of every subvolume it covers.
tree="$test_tmp/tree"
for subvolume in "" /home /data/nested; do
  mkdir -p "$tree$subvolume/.snapshots/1/snapshot"
  touch "$tree$subvolume/.snapshots/1/snapshot/in-snapshot" "$tree$subvolume/kept"
done
touch "$tree/home/.snapshots-note.txt"

# The system's own config prunes /tmp, where the tree may be.
read -ra options <<<"$scheduled"
updatedb --config-file /dev/null --require-visibility no --database-root "$tree" --output "$test_tmp/db" "${options[@]}" ||
  fail "updatedb accepts the locate options"

# First, since an empty search below only means something in a database that
# plocate can read.
[[ $(plocate --database "$test_tmp/db" --count --basename '\kept') == 3 ]] ||
  fail "locate still finds the files next to a .snapshots directory"
[[ -n $(plocate --database "$test_tmp/db" --basename .snapshots-note.txt) ]] ||
  fail "locate still finds a file whose name only starts with .snapshots"
pass "locate still finds the files next to a .snapshots directory"

snapshots=$(plocate --database "$test_tmp/db" --basename in-snapshot || true)
[[ -z $snapshots ]] || fail "locate leaves out the snapshots of every subvolume" "$snapshots"
pass "locate leaves out the snapshots of every subvolume"
