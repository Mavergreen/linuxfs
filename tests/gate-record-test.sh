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
ok() {
  n=$((n + 1)); if [ "$1" = 0 ]; then set -- "$1" "ok $n - $2"; else set -- "$1" "not ok $n - $2"; bad=1; fi
  printf '%s\n' "$2" | tee -a "$T/self"
}
. "$ROOT/tests/lib/suite-tree.sh"
S=0123456789abcdef0123456789abcdef01234567 sha= shipyard= mf=
# spec: tests/lib/evidence.sh start -- the commit is the one checked out, as git says; here a git that says $FAKE_HEAD
mkdir -p "$T/bin"; printf '#!/bin/sh\n[ "$*" = "rev-parse HEAD" ] || exit 1\necho "$FAKE_HEAD"\n' > "$T/bin/git"; chmod 755 "$T/bin/git"
guest() {  # what the guest of the job begun last has installed
  rm -rf "${T:?}/g"
  for _p in macfuse:${mf:-5.5.0-m.1} recaulk:7 clang22:22.1; do
    mkdir -p "$T/g/usr/local/mavergreen/${_p%%:*}"
    printf '<dict>\n  <key>name</key>\n  <string>x</string>\n  <key>version</key>\n  <string>%s</string>\n' "${_p#*:}" > "$T/g/usr/local/mavergreen/${_p%%:*}/mavergreen.plist"
  done
  sh "$ROOT/tests/lib/evidence.sh" guest "$E" "$T/g" > "$T/ran" 2>&1
}

begin() {  # JOB [ATTEMPT]: the job's evidence begins, in $E
  E=$T/ev/suite-evidence-$1-a${2:-1}
  rm -rf "${E:?}"
  (cd "$T/r" && PATH="$T/bin:$PATH" FAKE_HEAD=${sha:-$S} GITHUB_SHA=$S GITHUB_RUN_ATTEMPT=${2:-1} SHIPYARD_VERSION=${shipyard:-1.0.5} sh "$ROOT/tests/lib/evidence.sh" start "$1" "$E") || echo "# start $1 failed"
  case $1 in mac-*) guest ;; esac
}
ran() {  # NAME RC LINE...: NAME ran in the job begun last, printed the LINEs and exited RC
  _n=$1 _r=$2; shift 2
  mkdir -p "$T/stub/tests"; : > "$T/stub/says"; for _l; do printf '%s\n' "$_l" >> "$T/stub/says"; done
  printf 'cat says; exit %s\n' "$_r" > "$T/stub/tests/stub.sh"
  case $_n in step:*|mutant:*) set -- sh tests/stub.sh ;; *) cp "$T/stub/tests/stub.sh" "$T/stub/$_n"; set -- ;; esac
  (cd "$T/stub" && sh "$ROOT/tests/lib/evidence.sh" run "$E" "$_n" "$@") > "$T/ran" 2>&1
}
END='2026-12-01T00:00:09.0Z Cleaning up orphan processes'
green() {  # a run in which everything passed; the build job is the last begun
  rm -rf "${T:?}/ev" "${T:?}/at"; mkdir -p "$T/ev" "$T/at"
  echo '{"build": {"result": "success"}, "mac": {"result": "success"}}' > "$T/needs.json"
  echo '[]' > "$T/at/jobs.json"; echo '{"total": 1, "this": 9, "runs": []}' > "$T/at/runs.json"
  tree; mkdir -p "$T/r/components/macfuse"; echo 5.5.0-m.1 > "$T/r/components/macfuse/version"
  begin mac-one; ran tests/b-test.sh 0 'ok 1 - one' '# note' 1..1
  begin mac-two; ran tests/b-test.sh 0 'ok 1 - two' 1..1
  begin late-three; ran step:look-again 0 'ok - later'
  begin build; ran tests/a-test.sh 0 'ok 1 - x' 'ok 2 - y' 1..2; ran step:look-again 0 'ok - clean'
}
a_says() { green; begin build; ran tests/a-test.sh "$@"; ran step:look-again 0 'ok - clean'; }
b_says() { green; begin mac-one; ran tests/b-test.sh "$@"; }
record() {  # [OPTION...]
  rm -f "${T:?}/gate-record.json" "${T:?}/summary"
  "$PY" "$ROOT/tests/lib/suite.py" record --root "$T/r" --evidence "$T/ev" --out "$T/gate-record.json" --sha $S --shipyard 1.0.5 --macfuse 5.5.0-m.1 \
    --needs "$T/needs.json" --attempts "$T/at" --summary "$T/summary" "$@" > "$T/out" 2>&1
}
passes() { _w=$1; shift; record "$@"; _rc=$?; ok $_rc "$_w"; [ $_rc = 0 ] || sed 's/^/#   /' "$T/out"; }
refused() {  # PATTERN WHAT [OPTION...]: no pass, one line says why, and the record says it did not pass
  _p=$1 _w=$2; shift 2; record "$@"; _rc=$?; set -- "$_p" "$_w"
  [ $_rc = 1 ] && grep -q -- "$1" "$T/out" && grep -q '"passed": false' "$T/gate-record.json"; _ok=$?
  ok $_ok "$2"; [ $_ok = 0 ] || sed "s/^/#   exit $_rc: /" "$T/out"
}
holds() {
  "$PY" -c 'import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if eval(sys.argv[2]) else 1)' "$T/gate-record.json" "$1"
}

green; passes "a run in which every listed test passed"
holds 'r["passed"] and r["sha"] == "'$S'" and r["shipyard"] == "1.0.5" and r["tiers"] == ["push"]'
ok $? "its record names the commit, the shipyard and the tier"
holds 'r["tests"]["tests/a-test.sh"]["jobs"]["build"]["ok"] == 2 and r["tests"]["tests/b-test.sh"]["jobs"]["mac-two"]["ok"] == 1'
ok $? "and counts each test's checks in each job"
holds 'r["by_hand"] == {"tests/c-round.sh": "a person has to press the button"}'; ok $? "and lists what only a person runs"
# platform: actions/download-artifact@v8 -- one artifact that matches the pattern is unpacked into the path itself, with no directory of its own (run 52070275264)
green; mkdir "$T/one"; mv "$T/ev/suite-evidence-build-a1"/* "$T/one/"; rm -rf "${T:?}/ev"; mv "$T/one" "$T/ev"; record
holds 'r["tests"]["tests/a-test.sh"]["jobs"]["build"]["ok"] == 2 and not [x for x in r["refused"] if "(build)" in x]'
ok $? "the evidence of a run's only job, unpacked with no directory of its own, is read"
grep -q '^tests/b-test.sh (mac-one): did not run' "$T/out"; ok $? "and the jobs that never ran are still missing"
green; mkdir "$T/two"; mv "$T/ev/suite-evidence-build-a1" "$T/two/"; E=$T/two/suite-evidence-build-a2; cp -R "$T/two/suite-evidence-build-a1" "$E"; sed 's/^attempt=.*/attempt=2/' "$T/two/suite-evidence-build-a1/meta" > "$E/meta"
rm -rf "${T:?}/ev"; mv "$T/two" "$T/ev"; refused '^build: tried again: attempt 1 had begun ' "two attempts of the only job stay two, and the first counts against it"

b_says 0 'ok 1 - one' 'ok 2 - # SKIP no second disk'
refused '^tests/b-test.sh (mac-one): 1 skip: .*no second disk' "a forced skip is refused by name"
green; begin build; ran tests/a-test.sh 77 'a-test.sh: needs Linux'; r77=$(grep '^suite: tests/a-test.sh exited 77' "$T/ran"); ran step:look-again 0 'ok - clean'
refused '^tests/a-test.sh (build): exit 77' "a test that skipped itself whole (exit 77) is refused"
[ -n "$r77" ]; ok $? "and says so in the job's log ($r77)"
sh "$ROOT/tests/lib/evidence.sh" run "$E" step:x sh -c 'exit 77' > /dev/null 2>&1; [ $? = 1 ]; ok $? "and the job's step fails on it (exit 1, never 77)"
a_says 0 'ok 1 - x' 'ok 2 - y' '# SKIP user return: no reboot'
refused '^tests/a-test.sh (build): 1 skip: # SKIP user return' "a skip said on a line of its own is refused"
a_says 0 'ok 1 - x # TODO passed this time' 'ok 2 - y' 'ok 3 - z'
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

b_says 0 'ok 1 - one' '# RETRIED eject-busy: the eject'
refused '^tests/b-test.sh (mac-one): 1 retried: # RETRIED eject-busy: the eject' "a forced retry is refused by name"
b_says 0 'ok 1 - one' '# RETRIED unmount: attempt 1 of 5 to unmount /Volumes/X was refused' '# RETRIED unmount: 2'
refused '^tests/b-test.sh (mac-one): 2 retried' "an unmount tried again is a retry"
stall='# RETRIED attach-stall: hdiutil: attach failed - no mountable file systems'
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
  { echo '['; job '' 1 'on-mavericks / census-b' 1 2026-12-01T00:00:00Z failure; job , 2 build 1 2026-12-01T00:00:01Z success
    job , 3 'on-mavericks / census-b' 2 2026-12-01T01:00:00Z success; job , 4 build 2 2026-12-01T00:00:01Z success; echo ']'; } > "$T/at/jobs.json"
}
green; again; printf '%s\n' '2026-12-01T00:00:05.0Z suite: begin tests/b-test.sh' '2026-12-01T00:00:06.0Z not ok 1 - x' > "$T/at/1.log"
refused '^on-mavericks / census-b: tried again: attempt 1 had begun tests/b-test.sh' "GitHub's own list of a run's attempts gives a retried job away, its evidence lost"
for l in '##[error]The job has exceeded the maximum execution time' '    | suite: begin tests/b-test.sh'; do
  green; again; printf '%s\n' '2026-12-01T00:00:05.0Z PASS tests/a-test.sh [39s]' "2026-12-01T00:00:06.0Z $l" > "$T/at/1.log"
  refused '^on-mavericks / census-b: tried again: attempt 1' "and one whose log says only: $l"
done
green; again; printf '%s\n' 'pull access denied' "$END" > "$T/at/1.log"
passes "and excuses one that died before a test began, by its whole log"
holds 'r["reruns"] == [{"job": "on-mavericks / census-b", "attempt": 1, "log": "1.log"}]'; ok $? "though the record says where its first log is"
green; again
refused '^on-mavericks / census-b: tried again: attempt 1.s log cannot be read' "and refuses one whose first log cannot be read"

record --needs ""; [ $? = 2 ]; ok $? "there is no record without what GitHub says of each job"
record --attempts ""; [ $? = 2 ]; ok $? "nor without what it says of this commit's runs"
green; echo '{"build": {"result": "success"}, "on-mavericks": {"result": "failure"}}' > "$T/needs.json"
refused '^on-mavericks: this job ended failure' "a job that failed for any other reason is refused by name"
green; sha=fedcba9876543210fedcba9876543210fedcba98; begin build; sha=; ran tests/a-test.sh 0 'ok 1 - x' 'ok 2 - y'
refused '^build: its evidence is for commit fedcba98' "evidence of another commit's checkout is refused"
green; shipyard=1.0.4; begin build; shipyard=; ran tests/a-test.sh 0 'ok 1 - x'
refused '^build: its evidence is for shipyard 1.0.4' "and from another shipyard"

green; sed 's/^\(tests.b-test.sh .*\)push/\1gate/' "$T/r/tests/SUITE" > "$T/s"; cp "$T/s" "$T/r/tests/SUITE"
rm -rf "${T:?}/ev/suite-evidence-mac-one-a1" "${T:?}/ev/suite-evidence-mac-two-a1"
passes "the push tier does not wait for a test of the gate tier"
record --tier push --tier gate; [ $? = 1 ] && grep -q '^tests/b-test.sh (mac-one): did not run' "$T/out"; ok $? "the gate tier does"

# spec: tests/FLOORS -- a test that checks nothing, or less than it did, has not passed
a_says 0 'starting up' 'nothing to do here'; refused '^tests/a-test.sh (build): .*0 checks passed, and tests/FLOORS wants 2' "a test that checked nothing is refused"
a_says 0 'ok 1 - x'; refused '^tests/a-test.sh (build): .*1 check passed, and tests/FLOORS wants 2' "and one that checked less than its floor"
a_says 0 'ok 1 - x' 'ok 2 - y' 'ok 3 - z'; passes "more than the floor passes"
a_says 0 'ok 1 - x' 'ok 2 - y' 1..50; refused '^tests/a-test.sh (build): planned 50 checks and made 2' "a plan that was not met is refused"
a_says 0 1..2 'ok 1 - x' 'ok 2 - y' 1..1 'ok 1 - z'; passes "a test of two parts, each with its plan, passes"
a_says 0 'ok 1 - x' 'ok 2 - y' 1..0; refused '^tests/a-test.sh (build): planned 0' "a plan of none is not met by two"
for l in '    not ok 3 - bad' '[guest] not ok 3 - bad'; do a_says 0 'ok 1 - x' 'ok 2 - y' "$l"; refused '^tests/a-test.sh (build): 1 not ok: ' "a failed check is seen anywhere on a line (after \"${l%%not*}\")"; done
a_says 0 'ok 1 - x' 'ok 2 - y' 'Bail out! disk gone'; refused '^tests/a-test.sh (build): .*Bail out! disk gone' "a test that bailed out is refused"
for l in 'Segmentation fault: 11 ./probe' 'Abort trap: 6' 'Bus error: 10' 'Illegal instruction: 4' 'Aborted (core dumped)' 'Killed: 9'; do
  a_says 0 'ok 1 - x' 'ok 2 - y' "tests/a-test.sh: line 40: 123 $l"; refused "^tests/a-test.sh (build): 1 crash: .*${l%%:*}" "a program that died in it is seen ($(printf %s "${l%%:*}" | tr ' ' -))"
done
a_says 0 'ok 1 - x' 'ok 2 - y' 't.sh: line 4: 99 Killed: 9  sleep 9'; echo 'crash tests/a-test.sh 1 it kills a sleep' >> "$T/r/tests/SUITE"; passes "but for as many as tests/SUITE allows it, with a reason"
holds 'r["crashes_allowed"] == {"tests/a-test.sh": {"allowed": 1, "why": "it kills a sleep"}}'; ok $? "which the record repeats"
a_says 0 'ok 1 - x' 'ok 2 - y' 't.sh: line 4: 99 Killed: 9  sleep 9' 't.sh: line 5: 98 Killed: 9  probe'; echo 'crash tests/a-test.sh 1 it kills a sleep' >> "$T/r/tests/SUITE"
refused '^tests/a-test.sh (build): 2 crashes, and tests/SUITE allows 1' "and no more"
green; ran tests/a-test.sh 0 'ok 1 - x' 'ok 2 - y'; refused '^tests/a-test.sh (build): ran 2 times, and tests/FLOORS says 1' "a test run more often than it is meant to is refused"
green; sed 's/^\(tests.a-test.sh build \).*/\12 2/' "$T/r/tests/FLOORS" > "$T/s"; cp "$T/s" "$T/r/tests/FLOORS"
refused '^tests/a-test.sh (build): ran 1 time, and tests/FLOORS says 2' "and one run less often"
green; sed 's/^\(tests.a-test.sh build  *1\).*/\1 ?/' "$T/r/tests/FLOORS" > "$T/s"; cp "$T/s" "$T/r/tests/FLOORS"
refused '^tests/a-test.sh (build): tests/FLOORS has no measured floor for it; 2 checks passed in this run' "a test whose floor nobody has measured is refused, and says what it passed"
a_says 0 'ok 1 - parser accepts "# skip" comments' 'ok 2 - y' '# TODO list of the volume: none' '# Dec 27 kernel: retrying, attempt 2 of 3'
passes "words that only look like a skip, a TODO or a retry are none"

# spec: tests/lib/evidence.sh guest -- what the guest has, by its own manifests
green; holds2() { record; holds "$1"; }
holds2 'r["guests"]["mac-one"] == {"macfuse": "5.5.0-m.1", "recaulk": "7", "clang22": "22.1"}'; ok $? "the record says what each guest had installed"
green; mf=5.5.0-m.0; begin mac-one; mf=; ran tests/b-test.sh 0 'ok 1 - one'
refused '^mac-one: its guest had macFUSE 5.5.0-m.0, not the pinned 5.5.0-m.1' "a guest with another macFUSE than the pin is refused"
green; rm "${T:?}/ev/suite-evidence-mac-one-a1/guest"; refused '^mac-one: nothing says what its guest had installed' "and one that does not say"

# spec: tests/lib/github-runs.py -- this commit's earlier runs: one that began a test and did not pass is a retry, however this run ended
earlier() {  # ID CONCLUSION GATE [LOG LINE...]: run ID of this commit came before; its gate-check job ended GATE; its one other job's log (none: no log)
  _id=$1 _c=$2 _g=$3; shift 3; mkdir -p "$T/at/run-$_id"
  printf '{"total": 2, "this": 9, "runs": [%s{"id": %s, "event": "push", "head_branch": "x", "status": "%s", "conclusion": "%s"}]}\n' "${more:-}" "$_id" "${status:-completed}" "$_c" > "$T/at/runs.json"
  { echo '['; job '' 5 'on-mavericks / smoke' 1 2026-12-01T00:00:00Z failure; job , 6 'This commit has a gate record that passed' 1 2026-12-01T01:00:00Z "$_g"; echo ']'; } > "$T/at/run-$_id/jobs.json"
  echo "$END" > "$T/at/run-$_id/6.log"
  [ $# = 0 ] || { for _l; do printf '%s\n' "$_l"; done > "$T/at/run-$_id/5.log"; }
}
begun='2026-12-01T00:00:05.0Z suite: begin tests/b-test.sh'
green; earlier 7 success success "$begun" "$END"; passes "an earlier run of this commit that passed is nothing against it"
green; earlier 7 failure failure "$begun" 'not ok 1 - x' "$END"
refused '^run 7 of this commit (push, x) had begun tests/b-test.sh and did not pass' "one that began a test and did not pass refuses this one, though all of it is green"
green; earlier 7 cancelled skipped "$begun" "$END"; refused '^run 7 of this commit' "so does one that was cancelled after a test began"
green; earlier 7 failure success "$begun" "$END"; passes "one whose own gate passed, and which failed at publishing, does not"
green; earlier 7 failure skipped 'no space left' "$END"; passes "nor one that ended before any test began"
holds 'r["earlier_runs"] == [{"run": 7, "event": "push", "branch": "x", "conclusion": "failure", "began": ""}]'; ok $? "though the record names it"
green; earlier 7 failure skipped 'no space left'; refused '^run 7 of this commit (push, x) did not pass, and its log is not whole' "one whose log stops short is refused"
green; earlier 7 failure skipped; refused '^run 7 of this commit (push, x) did not pass, and its log cannot be read' "and one whose log cannot be read"
green; earlier 7 failure skipped x "$END"; rm "${T:?}/at/run-7/jobs.json"; refused '^run 7 of this commit (push, x) did not pass, and its jobs cannot be read' "or whose jobs cannot"
green; status=in_progress; earlier 7 '' '' x "$END"; status=; refused '^run 7 of this commit (push, x) has not ended' "and one still running"
green; rm "${T:?}/at/runs.json"; refused "^this commit's runs cannot be read" "no list of this commit's runs refuses"
green; earlier 7 success success x "$END"; sed 's/"total": 2/"total": 3/' "$T/at/runs.json" > "$T/s"; cp "$T/s" "$T/at/runs.json"
refused "^this commit's runs cannot be read: 3 .*listed 2" "so does a list that is not whole"

red() { green; more=; earlier 6 failure failure "$begun" "$END"; more='{"id": 6, "event": "push", "head_branch": "x", "status": "completed", "conclusion": "failure"}, '; earlier 7 failure failure "$begun" "$END"; more=
  sed 's/"total": 2/"total": 3/' "$T/at/runs.json" > "$T/s"; cp "$T/s" "$T/at/runs.json"; }
over() { printf '%s\n' --by someone --event workflow_dispatch --override "$1"; }
o1='--by someone --event workflow_dispatch'
red; passes "a person's dispatch that names both earlier runs, and says why, passes" $o1 --override '6, 7: the runner lost its network'
holds 'r["override"] == {"runs": [6, 7], "reason": "the runner lost its network", "by": "someone"}'; ok $? "the record says who, which and why"
grep -q '6, 7.*someone.*the runner lost its network' "$T/summary"; ok $? "and so does the job's summary"
red; refused '^run 6 of this commit' "one that names only one of them does not" $o1 --override '7: x'
red; refused '^gate_override: run 5 ' "nor one that names a run that is not one of them" $o1 --override '5 6 7: x'
for v in '6 7' '6 7:' '6 7:  ' ': why' 'x: why'; do red; refused '^gate_override: ' "nor '$v', which lacks an ID or a reason" $o1 --override "$v"; done
red; refused '^gate_override: ' "nor the reconcile robot's" --by someone --event reconcile --override '6 7: x'
red; refused '^gate_override: ' "nor any robot's" --by 'github-actions[bot]' --event workflow_dispatch --override '6 7: x'
red; ran tests/a-test.sh 1 'not ok 1 - x'; refused '^tests/a-test.sh (build): exit 1' "and it excuses nothing in this run" $o1 --override '6 7: x'

# spec: tests/lib/github-runs.py -- it asks a gh that has this commit's runs 7 and 11, this one being 9: only the earlier counts, and a page of the list is not all of it
mkdir -p "$T/gh"; cat > "$T/bin/gh" <<'G'
#!/bin/sh
for a; do u=$a; done
echo "$u" >> "$GH/asked"
case $u in
*/runs/9) echo '{"id": 9, "run_number": 90, "head_sha": "abc", "workflow_id": 4}' ;;
*/workflows/4/runs*head_sha=abc*page=1*) printf '{"total_count": %s, "workflow_runs": [{"id": 11, "run_number": 92, "status": "queued", "conclusion": null, "event": "push", "head_branch": "x"}, {"id": 9, "run_number": 90, "status": "in_progress", "conclusion": null, "event": "push", "head_branch": "x"}, {"id": 7, "run_number": 70, "status": "completed", "conclusion": "failure", "event": "push", "head_branch": "x"}]}\n' "${TOTAL:-3}" ;;
*/runs/9/jobs*page=1*) echo '{"total_count": 1, "jobs": [{"id": 1, "name": "a", "run_attempt": 1, "started_at": "2026-12-01T00:00:00Z", "conclusion": "success", "steps": [{"name": "x"}]}]}' ;;
*/runs/7/jobs*page=1*) echo '{"total_count": 2, "jobs": [{"id": 5, "name": "a", "run_attempt": 1, "started_at": "2026-12-01T00:00:00Z", "conclusion": "failure", "steps": [{"name": "x"}]}, {"id": 6, "name": "b", "run_attempt": 1, "started_at": "2026-12-01T00:00:00Z", "conclusion": "skipped", "steps": []}]}' ;;
*/jobs/5/logs) echo 'suite: begin tests/b-test.sh' ;;
*workflow_runs*|*page=2*) echo '{"total_count": 3, "workflow_runs": [], "jobs": []}' ;;
*) echo "HTTP 404" >&2; exit 1 ;;
esac
G
chmod 755 "$T/bin/gh"
ask() { rm -rf "${T:?}/at" "${T:?}/gh/asked"; PATH="$T/bin:$PATH" GH=$T/gh TOTAL=${1:-3} LINUXFS_RUNS_WAIT=0 "$PY" "$ROOT/tests/lib/github-runs.py" o/r 9 "$T/at" > "$T/ran" 2>&1; }
green; ask; refused '^run 7 of this commit (push, x) had begun tests/b-test.sh' "github-runs.py fetches the earlier run, and its log"
[ "$(grep -c '/jobs/6/logs\|runs/11/' "$T/gh/asked")" = 0 ]; ok $? "and neither a later run nor the log of a job that was skipped"
green; ask 4; refused "^this commit's runs cannot be read" "a list with fewer runs than GitHub counts is refused"

# spec: tests/lib/evidence.sh run -- a test that leaves something holding its output does not hold up the job
cp "$T/r/tests/a-test.sh" "$T/s"; green; t0=$(date +%s)
(cd "$T/stub" && LINUXFS_OUTPUT_WAIT=2 sh "$ROOT/tests/lib/evidence.sh" run "$E" step:look-again sh -c 'echo "ok 1 - x"; sleep 20 & exit 0') > "$T/ran" 2>&1; rc=$?
[ $rc = 1 ] && [ $(($(date +%s) - t0)) -lt 15 ] && grep -q 'step:look-again ended, but .* still .* its output' "$T/ran"; ok $? "a test that leaves a program running on its output ends, and fails (exit $rc)"
refused '^step:look-again (build): exit 1' "and is refused"

mutated() { green; mutant_tree; mkdir -p "$T/r/components/macfuse"; echo 5.5.0-m.1 > "$T/r/components/macfuse/version"; }
mutated; ran mutant:bad-a 0 'ok - bad-a: tests/a-test.sh sees it: red 3 - the a check'
passes "a run whose every mutant turned its test red"
holds 'r["mutants"] == {"bad-a": {"test": "tests/a-test.sh", "check": "the a check", "rows": ["7"], "seen": "tests/a-test.sh sees it: red 3 - the a check"}}'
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
  only=host-agnostic; tree; mkdir -p "$T/r/components/macfuse"; echo 1 > "$T/r/components/macfuse/version"
  cp "$ROOT/tests/lib/evidence.sh" "$ROOT/tests/lib/suite.py" "$ROOT/tests/lib/mutants.py" "$T/r/tests/lib/"; rm -f "${T:?}/r/tests/lib/a.sh"; [ "${2:-}" != mac ] || only=macOS-only
  for w in p q; do printf '#!/bin/sh\n# platform: %s\necho "ok 1 - %s"; pwd\n' $only $w > "$T/r/tests/$w-test.sh"; echo "tests/$w-test.sh linux push build" >> "$T/r/tests/SUITE"; done
  printf '#!/bin/sh\n# platform: %s\necho "ok 1 - a"; exit %s\n' $only "$1" > "$T/r/tests/a-test.sh"
  begin build
  (cd / && sh "$T/r/tests/lib/evidence.sh" suite "$E" sh "$SHIPYARD_SCRIPTS/run-repo-tests.sh" ${strict---strict-host}) > "$T/out" 2>&1
}
whole 0; rc=$?
ok $rc "evidence.sh suite runs a job's tests"; [ $rc = 0 ] || sed 's/^/#   /' "$T/out"
r=$(cat "$E"/tests/*/log | sort | tr '\n' ' ')
[ "$r" = "$(printf '%s\n' "$(cd "$T/r" && pwd)" "$(cd "$T/r" && pwd)" 'ok 1 - a' 'ok 1 - p' 'ok 1 - q' | sort | tr '\n' ' ')" ]; ok $? "each at the repo's root, its log kept though it passed ($r)"
[ "$(grep -n '^suite: begin' "$T/out" | cut -d : -f 1 | head -n 1)" = 1 ]; ok $? "and says it began before the runner does, which prints only what fails"
# spec: .github/workflows/on-mavericks.yml on-mavericks-suites -- the guest's list is all macOS-only, which --strict-host takes for a run that tested nothing
printf '#!/bin/sh\necho Darwin\n' > "$T/bin/uname"; chmod 755 "$T/bin/uname"; was=$PATH PATH=$T/bin:$PATH
strict= ; whole 0 mac; rc=$?; ok $rc "a list with nothing but macOS-only tests passes, run as the guest's job runs it"; [ $rc = 0 ] || sed 's/^/#   /' "$T/out"
whole 77 mac; [ $? = 1 ] && grep -q '^FAIL tests/a-test.sh' "$T/out"; ok $? "and one of them that skips itself still fails it"
unset strict; PATH=$was
sed -n '/^ *suites) /p' "$ROOT/.github/workflows/on-mavericks.yml" | grep 'run-repo-tests.sh' | grep -vq -- --strict-host; ok $? "the guest's job runs it so"
whole 1; [ $? = 1 ] && grep -q '^FAIL tests/a-test.sh' "$T/out" && grep -q '^PASS tests/q-test.sh' "$T/out"; ok $? "one that fails fails the job, and the rest still run"
whole 77; [ $? = 1 ] && grep -q '^FAIL tests/a-test.sh' "$T/out"; ok $? "and so does one that skips itself"

verify() { "$PY" "$ROOT/tests/lib/suite.py" verify --record "$T/gate-record.json" --sha "${1:-$S}" --shipyard "${2:-1.0.5}" --macfuse "${3:-5.5.0-m.1}" > "$T/out" 2>&1; }
no() { [ "$1" = 1 ] && grep -q -- "$2" "$T/out"; _ok=$?; ok $_ok "$3"; [ $_ok = 0 ] || sed "s/^/#   exit $1: /" "$T/out"; }
verify_release() { "$PY" "$ROOT/tests/lib/suite.py" verify --record "$T/gate-record.json" --sha "$S" --shipyard 1.0.5 --macfuse 5.5.0-m.1 --tier push --tier gate > "$T/out" 2>&1; }
green; record --tier push --tier gate; [ $? = 1 ] && grep -q 'gate tier has no passing test job' "$T/out"; ok $? "a gate record cannot name a tier with no passing gate test job"
green; record; verify_release; no $? 'missing gate tier' "a push-only record cannot release"
"$PY" - "$T/gate-record.json" <<'PY'
import json, sys
p = sys.argv[1]
r = json.load(open(p))
r['tiers'] = ['push', 'gate']
open(p, 'w').write(json.dumps(r))
PY
verify_release; no $? 'gate tier has no passing test job' "a forged gate tier label without gate test evidence cannot release"
green; sed 's/^\(tests\/a-test.sh .*\)push/\1gate/' "$T/r/tests/SUITE" > "$T/s"; cp "$T/s" "$T/r/tests/SUITE"
record --tier push --tier gate; ok $? "a gate test with recorded passing checks can name the gate tier"
verify_release; ok $? "that gate record passes the bounded tier evidence check"
green; record; verify; ok $? "publishing goes on with a passed record of this commit"
verify fedcba9876543210fedcba9876543210fedcba98; no $? 'is for commit 01234567' "but not with one of another commit"
verify "" 1.0.6; no $? 'shipyard 1.0.5' "nor of another shipyard"
verify "" "" 5.5.0-m.2; no $? 'macFUSE 5.5.0-m.1' "nor of another macFUSE pin"
rm -f "${T:?}/gate-record.json"; verify; no $? 'no gate record' "nor with none"
echo '{' > "$T/gate-record.json"; verify; no $? 'cannot read' "nor with one it cannot read"
a_says 1 'not ok 1 - x'; record; verify; no $? '^  tests/a-test.sh (build): exit 1' "nor with one that was refused, whose reasons it repeats"
# spec: tests/lib/suite.py record -- the build job's gate record reads this test's own output too: seen in CI run 52076768169, refused for its cases' names
a_says 0 "$(cat "$T/self")"
passes "what this test prints is no failure, death, skip or retry to the gate"
echo "1..$n"
exit $bad
