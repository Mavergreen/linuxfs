#!/bin/sh
# platform: host-agnostic
#   usage: suite-test.sh
#          tests/SUITE lists every test, and tests/lib/suite.py check says which file it misses and which line is stale; first
#          on this tree, then on made-up ones, each wrong in one way.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PY=$(command -v python3 || command -v python) || { echo "suite-test.sh: no python" >&2; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/suite-test.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
n=0 bad=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
check() { "$PY" "$ROOT/tests/lib/suite.py" check "$1" > "$T/out" 2>&1; }

check "$ROOT"; rc=$?
ok $rc "every test here is in tests/SUITE, once, with a job that runs it (exit $rc)"
sed 's/^\(# \)*/# /' "$T/out"

. "$ROOT/tests/lib/suite-tree.sh"
says() {  # PATTERN WHAT: check fails and one line of it matches
  check "$T/r"; _rc=$?
  [ $_rc = 1 ] && grep -q -- "$1" "$T/out"; _ok=$?
  ok $_ok "$2"
  [ $_ok = 0 ] || sed "s/^/#   exit $_rc: /" "$T/out"
}
edit() { sed "$1" "$T/r/${2:-tests/SUITE}" > "$T/s" && cat "$T/s" > "$T/r/${2:-tests/SUITE}"; }
F=tests/FLOORS W=.github/workflows/release.yml

tree; check "$T/r"; ok $? "a tree whose every test is listed passes"
tree; edit '/b-test/d'; says '^tests/b-test.sh: .*not in tests/SUITE' "a test whose line is taken away is named"
tree; cp "$T/r/tests/a-test.sh" "$T/r/tests/new-test.sh"; says '^tests/new-test.sh: .*not in tests/SUITE' "a new test nobody listed is named"
tree; : > "$T/r/tests/new.bats"; says '^tests/new.bats: .*not in tests/SUITE' "a new bats file too"
tree; : > "$T/r/tests/d.c"; says '^tests/d.c: .*no listed test' "a test program no listed test names is named"
tree; : > "$T/r/tests/h.h"; says '^tests/h.h: no listed test' "and a header no C test includes"
tree; : > "$T/r/tests/h.h"; echo '#include "h.h"' > "$T/r/tests/a.c"; check "$T/r"; ok $? "one a C test includes is used"
tree; : > "$T/r/tests/lib/d.sh"; says '^tests/lib/d.sh: .*nothing' "a helper nothing uses is named"
tree; rm "${T:?}/r/tests/b-test.sh"; says '^tests/SUITE:4: tests/b-test.sh: no such file' "a line whose file is gone is named"
tree; echo 'tests/a-test.sh linux push build' >> "$T/r/tests/SUITE"; says '^tests/SUITE:7: tests/a-test.sh: listed twice' "a test listed twice is named"
tree; edit 's/mac-two/mac-three/'; says 'mac-three: no workflow has this job' "a job no workflow has is named"
tree; edit 's/ mac-two//'; says '^mac-two: .*no line in tests/SUITE' "a job that keeps evidence of no listed test is named"
tree; edit 's/step:look-again/step:look-twice/'; says 'step:look-twice: no workflow' "a step no workflow has is named"
says '^step:look-again: .*not in tests/SUITE' "and a step nobody listed"
tree; edit 's/^\(tests.b-test.sh *\)guest/\1linux/'; says 'tests/b-test.sh: .*macOS-only' "a macOS-only test cannot be listed for Linux"
tree; edit 's/^\(tests.a-test.sh *\)linux/\1moon/'; says 'moon: ' "a layer that does not exist is named"
tree; edit 's/push  build/soon build/'; says 'soon: ' "a tier that does not exist is named"
tree; edit 's/^\(tests.c-round.sh *hand\).*/\1/'; says 'tests/c-round.sh: .*reason' "a test run only by hand needs a reason"
tree; edit 's/\(tests.a-test.sh .*\) build/\1/'; says 'tests/a-test.sh: .*job' "a test listed for no job is named"
tree; edit 's/attach-stall 1/attach-stall/'; says 'SUITE:2: ' "an allowance without its number is named"
tree; : > "$T/r/tests/SUITE"; says '^tests/a-test.sh: .*not in tests/SUITE' "an empty manifest fails"
tree; rm "${T:?}/r/tests/SUITE"; says 'no tests/SUITE' "no manifest at all fails"

tree; edit '/mac-two/d' $F; says '^tests/b-test.sh (mac-two): no line in tests/FLOORS' "a test's job without a floor is named"
tree; echo 'tests/a-test.sh mac-one 1 1' >> "$T/r/$F"; says '^tests/FLOORS:7: tests/a-test.sh (mac-one): not in tests/SUITE' "a floor of nothing is named"
tree; echo 'tests/a-test.sh build 1 9' >> "$T/r/$F"; says '^tests/FLOORS:7: .*twice' "a floor given twice is named"
for l in '1 0' '0 2' '1' '1 two' '1 -2'; do
  tree; edit "s/^tests.a-test.sh .*/tests\/a-test.sh build $l/" $F; says '^tests/FLOORS:2: ' "a floor of '$l' is no floor"
done
tree; edit 's/^\(tests.a-test.sh build *1\).*/\1 ?/' $F; check "$T/r"; ok $? "one still to be measured is told from a wrong one (the gate record refuses it)"
tree; edit 's/attach-stall 1/eject-busy 1/'; says 'SUITE:2: eject-busy: .*RETRIED eject-busy' "an allowance for a retry no test prints is named"
tree; echo 'crash tests/a-test.sh 1' >> "$T/r/tests/SUITE"; says 'SUITE:7: .*reason' "an allowed crash needs its reason"
tree; echo 'crash tests/z-test.sh 1 it kills itself' >> "$T/r/tests/SUITE"; says 'SUITE:7: tests/z-test.sh: ' "and a test"

# spec: .github/workflows/release.yml -- what makes the record matter: publishing waits for it, and nothing goes round
for j in gate-record gate-check; do
  tree; edit "/^  publish:/,\$s/, $j//" $W; says "^release.yml: publish does not need $j" "publishing without $j is named"
done
for f in 'always()' '!cancelled()' 'failure()' 'success ()'; do
  tree; edit "s/if: needs.build.*/if: \${{ $f \&\& true }}/" $W; says '^release.yml: publish: its if: has a status function' "publishing whatever became of the gate ($f) is named"
done
tree; edit '/^  publish:/,$s/^    if:.*/    if: >-\
      ${{ needs.x.outputs.y ||\
      always() }}/' $W; says '^release.yml: publish: its if: has a status function' "on a folded line too"
tree; edit 's/^    # always.*/    needs: [gate-check]/' $W; edit '/^  publish:/,$s/^    needs: .build.*/    # needs: [build, gate-record, gate-check]/' $W
says "^release.yml: publish does not need gate-record" "a need in a comment is none"
tree; printf '  also:\n    uses: Mavergreen/shipyard/.github/workflows/publish-release.yml@v1\n' >> "$T/r/.github/workflows/w.yml"
says '^w.yml: also publishes' "another job that publishes is named"
tree; edit 's/publish-release.yml/other.yml/' $W; says '^release.yml: .*publish-release.yml' "and none that does"
tree; edit 's/^    name: This commit.*/    name: Fine/' $W; says '^release.yml: gate-check' "gate-check renamed, by which earlier runs are judged, is named"
tree; edit 's/^\(    name: This commit.*\)/\1\
    continue-on-error: true/' $W; says '^release.yml: gate-check may fail' "a gate allowed to fail is named"
tree; edit 's/reconcile=true/gate_override=1/' .github/workflows/reconcile.yml; says '^reconcile.yml: ' "a robot that could excuse earlier runs is named"
tree; edit 's/^      - run: ls/      - run: gh workflow run release.yml -f gate_override=x/' .github/workflows/w.yml; says '^w.yml: .*gate_override' "and any other"

# spec: tests/lib/suite.py notes -- what a review should look at: what only a person runs, and what the last release had that this has not
if command -v git > /dev/null; then
  tree; g() { git -C "$T/r" -c user.name=t -c user.email=t@example.org -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
  g init -q; g add -A; g commit -qm one; g tag 6.1-mavericks.1; rm "${T:?}/r/tests/b-test.sh"; edit '/b-test/d'; edit '/b-test/d' $F; edit 's/^\(tests.a-test.sh\) .*/\1 hand too slow/'; edit '/a-test/d' $F
  edit '/^  mac:/,$d' .github/workflows/w.yml; check "$T/r"
  grep -q '^# only by hand, new since 6.1-mavericks.1: tests/a-test.sh: too slow' "$T/out" && grep -q '^# only by hand: tests/c-round.sh: a person' "$T/out"; ok $? "check says which tests only a person runs, and which of them are new since the last release"
  grep -q '^# gone since 6.1-mavericks.1: tests/b-test.sh' "$T/out"; ok $? "and which tests that release had and this has not"
else bad=1; echo "not ok - no git"; fi

M=tests/mutants/bad-a
mutant_tree; check "$T/r"; ok $? "a tree whose every mutant names a listed test and has a job passes"
mutant_tree; echo linux-fuse > "$T/r/$M/layer"; says "^$M: layer linux-fuse, but tests/SUITE has linux" "a mutant in another layer than its test is named"
mutant_tree; echo tests/a-test.sh > "$T/r/$M/expects"; says "^$M: expects names no test and check" "a mutant that names no check is named"
mutant_tree; sed 's/a-test/z-test/' "$T/r/$M/expects" > "$T/s"; cp "$T/s" "$T/r/$M/expects"; says "^$M: tests/z-test.sh: not a test in tests/SUITE" "a mutant whose test is not listed is named"
mutant_tree; : > "$T/r/tests/mutants/JOBS"; says "^$M: tests/a-test.sh is in 0 of the lines" "a mutant no job runs is named"
mutant_tree; echo 'mac-one tests/a-test.sh' >> "$T/r/tests/mutants/JOBS"; says "^$M: tests/a-test.sh is in 2 of the lines" "a mutant two jobs run is named"
mutant_tree; echo 'moon tests/a-test.sh' > "$T/r/tests/mutants/JOBS"; says "^$M: .*moon: no workflow has this job" "a mutant whose job no workflow has is named"
mutant_tree; rm "${T:?}/r/$M/env"; says "^$M: holds no fault" "a mutant without a fault is named"
mutant_tree; : > "$T/r/$M/tree.ptach"; says "^$M: tree.ptach: not a file a mutant has" "a file a mutant has no use for is named"
echo "1..$n"
exit $bad
