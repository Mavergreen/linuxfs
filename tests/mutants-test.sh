#!/bin/sh
# platform: host-agnostic
#   usage: mutants-test.sh
#          tests/lib/mutants.py on a made-up tree with one test and one mutant for each way a mutant can go: only one whose named
#          check passes on the tree and fails on the mutant is seen; any other ends its run with exit 1 and says why.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PY=$(command -v python3 || command -v python) || { echo "mutants-test.sh: no python" >&2; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/mutants-test.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
n=0 bad=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
unset LINUXFS_MUTANT_LKL LINUXFS_MUTANT_LOGS LINUXFS_MUTANT_KEEP
R=$T/r
mkdir -p "$R/tests/lib" "$R/tests/mutants" "$R/cli" "$R/components/macfuse"
echo 1 > "$R/components/macfuse/version"
cp "$ROOT/tests/lib/mutants.py" "$ROOT/tests/lib/evidence.sh" "$R/tests/lib/"
printf 'one=1\ntwo=2\nthree=3\nfour=4\nfive=5\nsix=6\nseven=7\n' > "$R/cli/tool"
cat > "$R/tests/tap-test.sh" <<'S'
. cli/tool
r() { if [ "$1" = 0 ]; then echo "ok - $2"; else echo "not ok - $2"; bad=1; fi; }
bad=0
[ "$one" = 1 ]; r $? "one is one"
[ "$one" = 1 ]; r $? "one → one"
[ "$two" = 2 ] || exit 3
r 0 "two is two"
r 0 "three is three"
[ "${FAR:-near}" = near ]; r $? "it is near"
if [ "$seven" = 8 ]; then sleep 30; fi
r 0 "seven is seven"
[ ! -e always-red ]; r $? "nothing is always red"
r 0 "a check # SKIP not today"
exit $bad
S
cat > "$R/tests/plain-test.sh" <<'S'
. cli/tool
[ "$one" = 1 ] || { echo "plain: one is not one"; exit 1; }
[ "$four" = 4 ] || { echo "plain: four is odd"; }
echo done
S
mutant() {  # NAME TEST CHECK LINE NEW: a mutant that puts NEW in LINE's place in cli/tool
  mkdir -p "$R/tests/mutants/$1"; printf '%s\n%s\n' "$2" "$3" > "$R/tests/mutants/$1/expects"; echo linux > "$R/tests/mutants/$1/layer"
  [ -n "$4" ] || return 0
  mkdir -p "$T/d/a/cli" "$T/d/b/cli"; cp "$R/cli/tool" "$T/d/a/cli/tool"; sed "s/^$4\$/$5/" "$R/cli/tool" > "$T/d/b/cli/tool"
  (cd "$T/d" && diff -u a/cli/tool b/cli/tool) > "$R/tests/mutants/$1/tree.patch"
}
one() { "$PY" "$R/tests/lib/mutants.py" one "$1" "$T/s" > "$T/out" 2>&1; rc=$?; }
seen() { one "$1"; [ $rc = 0 ] && grep -q "^ok - $1: .*$2" "$T/out"; _o=$?; ok $_o "$3"; [ $_o = 0 ] || sed "s/^/#   exit $rc: /" "$T/out"; }
unseen() { one "$1"; [ $rc = 1 ] && grep -q "$2" "$T/out" && ! grep -q '^ok' "$T/out"; _o=$?; ok $_o "$3"; [ $_o = 0 ] || sed "s/^/#   exit $rc: /" "$T/out"; }
t=tests/tap-test.sh
mutant seen $t "one is one" one=1 one=9; seen seen 'red - one is one' "a mutant whose named check fails, and passes without it, is seen"
cp "$R/$t" "$R/tests/utf8-test.sh"
mutant utf8 tests/utf8-test.sh "one → one" one=1 one=9
u=0
for interpreter in "$PY" $(command -v python2.7 2>/dev/null); do
  PYTHONIOENCODING=ascii "$interpreter" "$R/tests/lib/mutants.py" one utf8 "$T/utf8-scratch" > "$T/utf8-out" 2>&1
  rc=$?
  [ "$rc" = 0 ] && grep -q '^ok - utf8:.*one → one' "$T/utf8-out" || { u=1; echo "#   $interpreter exit $rc:"; sed 's/^/#   /' "$T/utf8-out"; }
done
ok "$u" "the mutant's Unicode test result prints under an ASCII locale"
printf 'm-utf8 tests/utf8-test.sh\n' > "$R/tests/mutants/JOBS"
u=0 i=0
for interpreter in "$PY" $(command -v python2.7 2>/dev/null); do
  i=$((i + 1))
  (cd "$R" && sh tests/lib/evidence.sh start m-utf8 "$T/utf8-ev-$i") || exit 1
  PYTHONIOENCODING=ascii "$interpreter" "$R/tests/lib/mutants.py" job m-utf8 "$T/utf8-ev-$i" "$T/utf8-job-$i" > "$T/utf8-job-out" 2>&1
  rc=$?
  [ "$rc" = 0 ] && grep -q '^ok - utf8:.*one → one' "$T/utf8-job-out" || { u=1; echo "#   $interpreter job exit $rc:"; sed 's/^/#   /' "$T/utf8-job-out"; }
done
ok "$u" "a mutant job preserves a Unicode red result under an ASCII locale"
rm -rf "$R/tests/mutants/utf8"
"$PY" "$R/tests/lib/mutants.py" one seen "$R/mutants-scratch" > "$T/in-tree" 2>&1
[ $? = 0 ] && grep -q '^ok - seen:' "$T/in-tree" &&
  [ ! -e "$R/mutants-scratch/unchanged-tap-test.sh/mutants-scratch" ];
ok $? "a guest's scratch inside the source tree is not copied into itself"
mutant green $t "three is three" three=3 three=9; unseen green 'stayed green .*three is three' "one that stays green is not"
mutant crash $t "three is three" two=2 two=9; unseen crash 'ended (3) without the check' "nor one whose test dies before the check"
mutant other $t "two is two" one=1 one=9; unseen other 'stayed green' "nor one that turns only another check red"
mutant nocheck $t "nobody says this" one=1 one=9; unseen nocheck 'no passing check named' "nor one whose check the test does not have"
mutant skipped $t "not today" one=1 one=9; unseen skipped 'no passing check named' "nor one whose check is a skip"
mutant stale $t "one is one" one=1 one=9; sed 's/two=2/two=22/' "$R/tests/mutants/stale/tree.patch" > "$T/p"; cat "$T/p" > "$R/tests/mutants/stale/tree.patch"
unseen stale 'patch .*exit 1' "nor one whose patch no longer applies"
mutant far $t "it is near" '' ''; echo 'FAR=${MUTANT}/far' > "$R/tests/mutants/far/env"; seen far 'red - it is near' "a mutant can be a setting"
mutant plain tests/plain-test.sh "says: one is not one" one=1 one=9; seen plain 'one is not one' "a test without ok lines is seen by its exit and what it says"
mutant talk tests/plain-test.sh "says: four is odd" four=4 four=9; unseen talk 'stayed green' "but not when it says so and exits 0"
mutant slow $t "seven is seven" seven=7 seven=8
LINUXFS_MUTANT_LIMIT=3 "$PY" "$R/tests/lib/mutants.py" one slow "$T/s" > "$T/out" 2>&1; [ $? = 1 ] && grep -q 'still running after 3 s' "$T/out"; ok $? "a mutant whose test never ends is not seen"
mutant later $t "one is one" one=1 one=9; printf 'cli/fix\nthe other branch\n' > "$R/tests/mutants/later/waits"; unseen later 'waits for the other branch' "a mutant can wait for the fix it takes out"
[ "$("$PY" "$R/tests/lib/mutants.py" waiting)" = "later: the other branch" ]; ok $? "and is listed as waiting"
: > "$R/cli/fix"; seen later 'one is one' "until the fix arrives"; rm "${R:?}/cli/fix"
cmp -s "$T/d/a/cli/tool" "$R/cli/tool"; ok $? "the tree itself is never changed"

rm -rf "${T:?}/s"; : > "$R/always-red"; mutant red $t "nothing is always red" one=1 one=9; sed 's/! -e always-red/! -e ..\/r\/always-red/' "$R/$t" > "$T/p"
unseen red 'fails without the mutant' "a check that fails without the mutant shows nothing"; rm "${R:?}/always-red"; rm -rf "${T:?}/s"

printf '# who runs what\nm-one 1/2 %s\nm-two 2/2 %s\nm-plain tests/plain-test.sh\n' $t $t > "$R/tests/mutants/JOBS"
for m in crash other nocheck skipped stale slow red talk; do rm -rf "${R:?}/tests/mutants/$m"; done
l1=$("$PY" "$R/tests/lib/mutants.py" list m-one) l2=$("$PY" "$R/tests/lib/mutants.py" list m-two)
[ "$l1" = "far
seen" ] && [ "$l2" = green ]; ok $? "jobs share out a test's mutants, each to one of them (got: $(echo $l1) / $(echo $l2))"
(cd "$R" && sh tests/lib/evidence.sh start m-one "$T/ev") || exit 1
"$PY" "$R/tests/lib/mutants.py" job m-one "$T/ev" "$T/s" 2 > "$T/out" 2>&1; rc=$?
[ $rc = 0 ] && [ "$(cat "$T"/ev/tests/mutant_seen.1/rc)" = 0 ] && grep -q '^ok - far' "$T"/ev/tests/mutant_far.1/log; ok $? "a job keeps each mutant's evidence (exit $rc)"
(cd "$R" && sh tests/lib/evidence.sh start m-two "$T/ev2") || exit 1
"$PY" "$R/tests/lib/mutants.py" job m-two "$T/ev2" "$T/s" > "$T/out" 2>&1; rc=$?
[ $rc = 1 ] && grep -q 'not seen: green' "$T/out"; ok $? "and fails for one that stayed green (exit $rc)"
"$PY" "$R/tests/lib/mutants.py" job nobody "$T/ev2" "$T/s" > "$T/out" 2>&1; [ $? = 1 ]; ok $? "a job with no mutant fails"
echo "1..$n"
exit $bad
