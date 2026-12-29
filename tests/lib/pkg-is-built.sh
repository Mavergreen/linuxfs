#!/bin/sh
# platform: host-agnostic
#   usage: pkg-is-built.sh BUILT PKG
#          What the tests ran (BUILT, the build's output) is what PKG installs, byte for byte: each program in BUILT but the test-only ones is in
#          PKG, and each Mach-O in PKG but the updater's is one of BUILT's. PKG may be a directory, a payload already laid out.
#          Needs $SHIPYARD_SCRIPTS and cpio for a pkg.
set -eu
[ "$#" -eq 2 ] && [ -d "$1" ] && [ -e "$2" ] || { echo "usage: pkg-is-built.sh BUILT PKG" >&2; exit 2; }
B=$1 P=$2
T=$(mktemp -d "${TMPDIR:-/tmp}/pkg-is-built.XXXXXX")
trap 'rm -rf "${T:?}"' EXIT
if [ -d "$P" ]; then R=$P
else
  R=$T/root; mkdir "$R"
  "$(sh "$SHIPYARD_SCRIPTS/fetch_stevedore.sh")" expand "$P" "$T/x" > /dev/null
  for c in "$T"/x/*/Payload; do gzip -dc < "$c" > "$T/cpio"; (cd "$R" && cpio -id --quiet < "$T/cpio") || exit 1; done
fi
sums() { while IFS= read -r f; do cksum < "$f" | tr '\n' ' '; echo "$f"; done; }
macho() { while IFS= read -r f; do case $(od -An -tx1 -N4 "$f" | tr -d ' \n') in cffaedfe|cafebabe) echo "$f" ;; esac; done; }
# spec: build/build-lkl-darwin.sh -- tests/ and gate0-rw are for the tests alone, and are not shipped
find "$B" -type f -perm -100 ! -path "$B/tests/*" ! -name gate0-rw | sort | sums > "$T/built"
find "$R" -type f | sort > "$T/files"
grep -v '/linuxfs-updater\.app/' "$T/files" | macho | sums > "$T/machos"
sums < "$T/files" > "$T/shipped"
[ -s "$T/built" ] || { echo "not ok - no program in $B"; exit 1; }
rc=0
while read -r a b f; do
  if grep -q "^$a $b " "$T/shipped"; then echo "ok - ${f#"$B"/} is in the pkg as built"
  else echo "not ok - ${f#"$B"/}: the pkg has no such bytes"; rc=1; fi
done < "$T/built"
n=0
while read -r a b f; do
  n=$((n + 1)); grep -q "^$a $b " "$T/built" || { echo "not ok - ${f#"$R"/}: in the pkg, and not what the build left"; rc=1; }
done < "$T/machos"
[ $rc != 0 ] || echo "ok - and the pkg's $n Mach-O files, the updater's aside, are all the build's"
exit $rc
