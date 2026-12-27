#!/bin/sh
# platform: host-agnostic
#   usage: gate-record-test.sh
#          The gate record (tests/lib/suite.py record, verify) over made-up runs whose evidence tests/lib/evidence.sh kept: a run is
#          passed only when every listed test ran in each of its jobs with nothing failed, skipped, left to do or tried again,
#          and each refusal names the test or the job.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PY=$(command -v python3 || command -v python) || { echo "gate-record-test.sh: no python" >&2; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/gate-record-test.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
n=0 bad=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
. "$ROOT/tests/lib/suite-tree.sh"
S=0123456789abcdef0123456789abcdef01234567 sha= shipyard=

begin() {  # JOB [ATTEMPT]: the job's evidence begins, in $E
  E=$T/ev/suite-evidence-$1-a${2:-1}
  rm -rf "${E:?}"
  (cd "$T/r" && GITHUB_SHA=${sha:-$S} GITHUB_RUN_ATTEMPT=${2:-1} SHIPYARD_VERSION=${shipyard:-1.0.5} sh "$ROOT/tests/lib/evidence.sh" start "$1" "$E") || echo "# start $1 failed"
}
ran() {  # NAME RC LINE...: NAME ran in the job begun last, printed the LINEs and exited RC
  _n=$1 _r=$2; shift 2
  mkdir -p "$T/stub/tests"; : > "$T/stub/says"; for _l; do printf '%s\n' "$_l" >> "$T/stub/says"; done
  printf 'cat says; exit %s\n' "$_r" > "$T/stub/tests/stub.sh"
  case $_n in step:*|mutant:*) set -- sh tests/stub.sh ;; *) cp "$T/stub/tests/stub.sh" "$T/stub/$_n"; set -- ;; esac
  (cd "$T/stub" && sh "$ROOT/tests/lib/evidence.sh" run "$E" "$_n" "$@") > "$T/ran" 2>&1
}
green() {  # a run in which everything passed; the build job is the last begun
  rm -rf "${T:?}/ev" "${T:?}/at" "${T:?}/needs.json"; mkdir -p "$T/ev"
  tree; mkdir -p "$T/r/components/macfuse"; echo 5.5.0-m.1 > "$T/r/components/macfuse/version"
  begin mac-one; ran tests/b-test.sh 0 'ok 1 - one' '# note' 1..1
  begin mac-two; ran tests/b-test.sh 0 'ok 1 - two' 1..1
  begin build; ran tests/a-test.sh 0 'ok 1 - x' 'ok 2 - y' 1..2; ran step:look-again 0 'ok - clean'
}
a_says() { green; ran tests/a-test.sh "$@"; }
b_says() { green; begin mac-one; ran tests/b-test.sh "$@"; }
record() {  # [OPTION...]
  set -- "$PY" "$ROOT/tests/lib/suite.py" record --root "$T/r" --evidence "$T/ev" --out "$T/gate-record.json" --sha $S --shipyard 1.0.5 --macfuse 5.5.0-m.1 "$@"
  [ ! -f "$T/needs.json" ] || set -- "$@" --needs "$T/needs.json"
  [ ! -d "$T/at" ] || set -- "$@" --attempts "$T/at"
  rm -f "${T:?}/gate-record.json"; "$@" > "$T/out" 2>&1
}
passes() { record; _rc=$?; ok $_rc "$1"; [ $_rc = 0 ] || sed 's/^/#   /' "$T/out"; }
refused() {  # PATTERN WHAT: no pass, one line says why, and the record says it did not pass
  record; _rc=$?
  [ $_rc = 1 ] && grep -q -- "$1" "$T/out" && grep -q '"passed": false' "$T/gate-record.json"; _ok=$?
  ok $_ok "$2"; [ $_ok = 0 ] || sed "s/^/#   exit $_rc: /" "$T/out"
}
holds() {
  "$PY" -c 'import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if eval(sys.argv[2]) else 1)' "$T/gate-record.json" "$1"
}

green; passes "a run in which every listed test passed"
holds 'r["passed"] and r["sha"] == "'$S'" and r["shipyard"] == "1.0.5" and r["macfuse"] == "5.5.0-m.1" and r["tiers"] == ["push"]'
ok $? "its record names the commit, the shipyard, the macFUSE and the tier"
holds 'r["tests"]["tests/a-test.sh"]["jobs"]["build"]["ok"] == 2 and r["tests"]["tests/b-test.sh"]["jobs"]["mac-two"]["ok"] == 1'
ok $? "and counts each test's checks in each job"
holds 'r["by_hand"] == {"tests/c-round.sh": "a person has to press the button"}'; ok $? "and lists what only a person runs"

b_says 0 'ok 1 - one' 'ok 2 - # SKIP no second disk'
refused '^tests/b-test.sh (mac-one): 1 skip: .*no second disk' "a forced skip is refused by name"
a_says 77 'a-test.sh: needs Linux'; r77=$(grep '^suite: tests/a-test.sh exited 77' "$T/ran")
refused '^tests/a-test.sh (build): exit 77' "a test that skipped itself whole (exit 77) is refused"
[ -n "$r77" ]; ok $? "and says so in the job's log ($r77)"
sh "$ROOT/tests/lib/evidence.sh" run "$E" step:x sh -c 'exit 77' > /dev/null 2>&1; [ $? = 1 ]; ok $? "and the job's step fails on it (exit 1, never 77)"
a_says 0 'ok 1 - x' '# SKIP user return: no reboot'
refused '^tests/a-test.sh (build): 1 skip: # SKIP user return' "a skip said on a line of its own is refused"
a_says 0 'ok 1 - x # TODO passed this time'
refused '^tests/a-test.sh (build): 1 todo: .*passed this time' "a TODO is refused, even one that passed"
a_says 0 'not ok 1 - x'
refused '^tests/a-test.sh (build): 1 not ok: not ok 1 - x' "a failed check is refused though the test exited 0"
a_says 3 'ok 1 - x'
refused '^tests/a-test.sh (build): exit 3' "a test that exited 3 is refused though every check passed"
a_says 0
refused '^tests/a-test.sh (build): .*said nothing' "a test that said nothing is refused"
a_says 0 'ok 1 - x' 'tests/a-test.sh: line 9: nope: unbound variable'
refused '^tests/a-test.sh (build): its shell died' "a test whose shell died is refused though it exited 0"
green; find "${E:?}" -name rc -exec rm {} \;
refused '^tests/a-test.sh (build): never ended' "a test that never ended is refused"

green; ran tests/new-test.sh 0 'ok 1 - x'
refused '^tests/new-test.sh (build): .*not in tests/SUITE' "a test that ran unlisted is refused by name"
green; cp "$T/r/tests/a-test.sh" "$T/r/tests/new-test.sh"
refused '^tests/new-test.sh: not in tests/SUITE' "a test in the tree that nobody listed is refused by name"
green; rm -rf "${T:?}/ev/suite-evidence-mac-two-a1"
refused '^tests/b-test.sh (mac-two): did not run' "a listed test one of its jobs never ran is refused"
green; begin mac-one; ran tests/b-test.sh 0 'ok 1 - one'; ran tests/a-test.sh 0 'ok 1 - x'
refused '^tests/a-test.sh (mac-one): .*not listed for this job' "a test that ran in a job it is not listed for is refused"

b_says 0 'ok 1 - one' '# retrying the eject'
refused '^tests/b-test.sh (mac-one): 1 retried: # retrying the eject' "a forced retry is refused by name"
b_says 0 'ok 1 - one' '# unmount_clean: attempt 1 of 5 to unmount /Volumes/X was refused' '# busy; retry 1 in 1 s'
refused '^tests/b-test.sh (mac-one): 2 retried' "an unmount tried again is a retry"
stall='# retrying hdiutil attach: hdiutil: attach failed - no mountable file systems'
b_says 0 'ok 1 - one' "$stall"
passes "the one retry tests/SUITE allows a run is allowed"
holds 'r["allowed"]["attach-stall"]["used"] == 1 and r["allowed"]["attach-stall"]["allowed"] == 1 and r["tests"]["tests/b-test.sh"]["jobs"]["mac-one"]["retried"] == 1'
ok $? "and the record counts it"
begin mac-two; ran tests/b-test.sh 0 'ok 1 - two' "$stall"
refused '^attach-stall: 2 in this run, tests/SUITE allows 1: tests/b-test.sh (mac-one), tests/b-test.sh (mac-two)' "a second one in the run is refused, naming both"

green; begin mac-one 2; ran tests/b-test.sh 0 'ok 1 - one'
refused '^mac-one: tried again: attempt 1 had begun tests/b-test.sh' "a job run again after a test had begun is refused by name"
green; begin mac-one 1; begin mac-one 2; ran tests/b-test.sh 0 'ok 1 - one'
passes "a job that died before its first test may run again"

job() { printf '%s{"id": %s, "name": "%s", "run_attempt": %s, "started_at": "%s", "conclusion": "%s", "steps": [{"name": "x"}]}' "$1" "$2" "$3" "$4" "$5" "$6"; }
again() {  # job 1 failed in attempt 1 and ran again as 3; job 2 was carried over into attempt 2 as 4
  mkdir -p "$T/at"
  { echo '['; job '' 1 'on-mavericks / census-b' 1 2026-12-01T00:00:00Z failure; job , 2 build 1 2026-12-01T00:00:01Z success
    job , 3 'on-mavericks / census-b' 2 2026-12-01T01:00:00Z success; job , 4 build 2 2026-12-01T00:00:01Z success; echo ']'; } > "$T/at/jobs.json"
}
green; again; printf '%s\n' '2026-12-01T00:00:05.0Z suite: begin tests/b-test.sh' '2026-12-01T00:00:06.0Z not ok 1 - x' > "$T/at/1.log"
refused '^on-mavericks / census-b: tried again: attempt 1 had begun tests/b-test.sh' "GitHub's own list of a run's attempts gives a retried job away, its evidence lost"
green; again; echo 'pull access denied' > "$T/at/1.log"
passes "and excuses one that died before a test began"
holds 'r["reruns"] == [{"job": "on-mavericks / census-b", "attempt": 1, "log": "1.log"}]'; ok $? "though the record says where its first log is"
green; again
refused '^on-mavericks / census-b: tried again: attempt 1.s log cannot be read' "and refuses one whose first log cannot be read"

green; echo '{"build": {"result": "success"}, "on-mavericks": {"result": "failure"}}' > "$T/needs.json"
refused '^on-mavericks: this job ended failure' "a job that failed for any other reason is refused by name"
green; sha=fedcba9876543210fedcba9876543210fedcba98; begin build; sha=; ran tests/a-test.sh 0 'ok 1 - x'
refused '^build: its evidence is for commit fedcba98' "evidence from another commit is refused"
green; shipyard=1.0.4; begin build; shipyard=; ran tests/a-test.sh 0 'ok 1 - x'
refused '^build: its evidence is for shipyard 1.0.4' "and from another shipyard"

green; sed 's/^\(tests.b-test.sh .*\)push/\1gate/' "$T/r/tests/SUITE" > "$T/s"; cp "$T/s" "$T/r/tests/SUITE"
rm -rf "${T:?}/ev/suite-evidence-mac-one-a1" "${T:?}/ev/suite-evidence-mac-two-a1"
passes "the push tier does not wait for a test of the gate tier"
record --tier push --tier gate; [ $? = 1 ] && grep -q '^tests/b-test.sh (mac-one): did not run' "$T/out"; ok $? "the gate tier does"

mutated() { green; mutant_tree; mkdir -p "$T/r/components/macfuse"; echo 5.5.0-m.1 > "$T/r/components/macfuse/version"; }
mutated; ran mutant:bad-a 0 'ok - bad-a: tests/a-test.sh sees it: not ok 3 - the a check'
passes "a run whose every mutant turned its test red"
holds 'r["mutants"] == {"bad-a": {"test": "tests/a-test.sh", "check": "the a check", "rows": ["7"], "seen": "tests/a-test.sh sees it: not ok 3 - the a check"}}'
ok $? "its record says which line went red for each mutant"
holds 'r["mutants_waiting"] == {"later": "the fix on another branch"}'; ok $? "and which mutants wait, and for what"
mutated; refused '^mutant:bad-a (build): did not run' "a mutant nobody ran is refused"
mutated; ran mutant:bad-a 1 'not ok - bad-a: stayed green in tests/a-test.sh: ok 3 - the a check'
refused '^mutant:bad-a (build): 1 not ok: .*stayed green' "one that stayed green is refused"
mutated; ran mutant:bad-a 0 'ok 1 - all is well'
refused '^mutant:bad-a: nothing shows tests/a-test.sh went red' "and one whose log does not show its test going red"

# spec: tests/lib/evidence.sh suite -- a job's tests go through shipyard's runner, each log kept, passed or not
. "$ROOT/build/msc.sh"
whole() {  # RC: a job of three tests, two of them passing and one that exits RC
  tree; mkdir -p "$T/r/components/macfuse"; echo 1 > "$T/r/components/macfuse/version"
  cp "$ROOT/tests/lib/evidence.sh" "$ROOT/tests/lib/suite.py" "$ROOT/tests/lib/mutants.py" "$T/r/tests/lib/"
  for w in p q; do printf '#!/bin/sh\n# platform: host-agnostic\necho "ok 1 - %s"; pwd\n' $w > "$T/r/tests/$w-test.sh"; echo "tests/$w-test.sh linux push build" >> "$T/r/tests/SUITE"; done
  printf '#!/bin/sh\n# platform: host-agnostic\necho "ok 1 - a"; exit %s\n' "$1" > "$T/r/tests/a-test.sh"
  begin build
  (cd / && sh "$T/r/tests/lib/evidence.sh" suite "$E" sh "$SHIPYARD_SCRIPTS/run-repo-tests.sh" --strict-host) > "$T/out" 2>&1
}
whole 0; rc=$?
ok $rc "evidence.sh suite runs a job's tests"; [ $rc = 0 ] || sed 's/^/#   /' "$T/out"
r=$(cat "$E"/tests/*/log | sort | tr '\n' ' ')
[ "$r" = "$(printf '%s\n' "$(cd "$T/r" && pwd)" "$(cd "$T/r" && pwd)" 'ok 1 - a' 'ok 1 - p' 'ok 1 - q' | sort | tr '\n' ' ')" ]; ok $? "each at the repo's root, its log kept though it passed ($r)"
whole 1; [ $? = 1 ] && grep -q '^FAIL tests/a-test.sh' "$T/out" && grep -q '^PASS tests/q-test.sh' "$T/out"; ok $? "one that fails fails the job, and the rest still run"
whole 77; [ $? = 1 ] && grep -q '^FAIL tests/a-test.sh' "$T/out"; ok $? "and so does one that skips itself"

verify() { "$PY" "$ROOT/tests/lib/suite.py" verify --record "$T/gate-record.json" --sha "${1:-$S}" --shipyard "${2:-1.0.5}" --macfuse "${3:-5.5.0-m.1}" > "$T/out" 2>&1; }
no() { [ "$1" = 1 ] && grep -q -- "$2" "$T/out"; _ok=$?; ok $_ok "$3"; [ $_ok = 0 ] || sed "s/^/#   exit $1: /" "$T/out"; }
green; record; verify; ok $? "publishing goes on with a passed record of this commit"
verify fedcba9876543210fedcba9876543210fedcba98; no $? 'is for commit 01234567' "but not with one of another commit"
verify "" 1.0.6; no $? 'shipyard 1.0.5' "nor of another shipyard"
verify "" "" 5.5.0-m.2; no $? 'macFUSE 5.5.0-m.1' "nor of another macFUSE"
rm -f "${T:?}/gate-record.json"; verify; no $? 'no gate record' "nor with none"
echo '{' > "$T/gate-record.json"; verify; no $? 'cannot read' "nor with one it cannot read"
a_says 1 'not ok 1 - x'; record; verify; no $? '^  tests/a-test.sh (build): exit 1' "nor with one that was refused, whose reasons it repeats"
echo "1..$n"
exit $bad
