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
[ $rc = 0 ] || sed 's/^/#   /' "$T/out"

. "$ROOT/tests/lib/suite-tree.sh"
says() {  # PATTERN WHAT: check fails and one line of it matches
  check "$T/r"; _rc=$?
  [ $_rc = 1 ] && grep -q -- "$1" "$T/out"; _ok=$?
  ok $_ok "$2"
  [ $_ok = 0 ] || sed "s/^/#   exit $_rc: /" "$T/out"
}
edit() { sed "$1" "$T/r/tests/SUITE" > "$T/s" && cat "$T/s" > "$T/r/tests/SUITE"; }

tree; check "$T/r"; ok $? "a tree whose every test is listed passes"
tree; edit '/b-test/d'; says '^tests/b-test.sh: .*not in tests/SUITE' "a test whose line is taken away is named"
tree; cp "$T/r/tests/a-test.sh" "$T/r/tests/new-test.sh"; says '^tests/new-test.sh: .*not in tests/SUITE' "a new test nobody listed is named"
tree; : > "$T/r/tests/new.bats"; says '^tests/new.bats: .*not in tests/SUITE' "a new bats file too"
tree; : > "$T/r/tests/d.c"; says '^tests/d.c: .*no listed test' "a test program no listed test names is named"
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
