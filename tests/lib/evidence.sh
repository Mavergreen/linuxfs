#!/bin/sh
# platform: host-agnostic
#   usage: evidence.sh start JOB DIR          at the repo's root: DIR is JOB's evidence (which commit is checked out, which shipyard)
#          evidence.sh guest DIR [ROOT]       in the 10.9 guest, before its tests: what it has installed, by its own manifests
#          evidence.sh run DIR TEST [ARG...]  sh TEST ARG..., its output and exit status kept in DIR; for step:NAME or
#                                             mutant:NAME, the ARGs are the command. Exits as it did, but a skip (77) is a failure, 1, and so is
#                                             leaving a program that holds its output (LINUXFS_OUTPUT_WAIT, 30 s)
#          evidence.sh suite DIR RUNNER...    every test tests/SUITE lists for DIR's job, through RUNNER, shipyard's run-repo-tests.sh
#          tests/lib/suite.py record makes the gate record from the DIRs, uploaded as suite-evidence-JOB-aATTEMPT. It takes the words
#          "suite: begin" anywhere in a job's log for a test having begun, so nothing else may print them.
set -u
usage() { sed -n 's/^#   usage: /usage: /p; s/^#          evidence/       evidence/p' "$0" >&2; exit 2; }
[ "$#" -ge 2 ] || usage
what=$1; shift
case $what in
start)
  [ "$#" -eq 2 ] || usage
  mkdir -p "$2/tests" || exit 1
  { echo "job=$1"; echo "sha=$(git rev-parse HEAD 2> /dev/null)"; echo "attempt=${GITHUB_RUN_ATTEMPT:-1}"; echo "shipyard=${SHIPYARD_VERSION:-}"; } > "$2/meta" ;;
guest)
  [ -f "$1/meta" ] || { echo "evidence.sh: $1 is no job's evidence (evidence.sh start)" >&2; exit 2; }
  R=${2:-}
  for p in macfuse recaulk clang22 linuxfs; do
    f=$R/usr/local/mavergreen/$p/mavergreen.plist
    [ ! -f "$f" ] || echo "$p=$(sed -n '/<key>version<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$f")"
  done > "$1/guest"
  if [ -z "$R" ] && [ "$(uname -s)" = Darwin ]; then
    # platform: guarded macOS-only call -- only when uname says Darwin. MIP comes from Wowfunhappy's own pkg, which has a receipt and no Mavergreen manifest
    v=$(pkgutil --pkg-info com.Wowfunhappy.MavMIP 2> /dev/null | sed -n 's/^version: //p'); [ -z "$v" ] || echo "mip=$v"
    # platform: guarded macOS-only call -- only when uname says Darwin
    echo "os=$(sw_vers -productVersion) $(sw_vers -buildVersion)"
  fi >> "$1/guest"
  sed 's/^/suite: guest has /' "$1/guest" ;;
run)
  [ "$#" -ge 2 ] || usage
  [ -f "$1/meta" ] || { echo "evidence.sh: $1 is no job's evidence (evidence.sh start)" >&2; exit 2; }
  name=$2 d=$1/tests/$(printf '%s' "$2" | tr '/:' '__'); shift 2
  case $name in step:*|mutant:*) ;; *) set -- sh "$name" "$@" ;; esac
  # platform: a test called twice in one job keeps both runs' logs
  i=1; while [ -e "$d.$i" ]; do i=$((i + 1)); done; d=$d.$i
  mkdir -p "$d" || exit 1
  P=$(mktemp -d "${TMPDIR:-/tmp}/evidence.XXXXXX") && mkfifo "$P/out" || exit 1
  trap 'rm -rf "${P:?}"' EXIT
  echo "$name" > "$d/name"
  echo "suite: begin $name"
  t0=$(date +%s)
  tee "$d/log" < "$P/out" &
  tee=$!
  rc=0; "$@" > "$P/out" 2>&1 || rc=$?
  echo $rc > "$d/rc"
  echo $(($(date +%s) - t0)) > "$d/secs"
  t0=$(date +%s)
  while kill -0 $tee 2> /dev/null; do
    if [ $(($(date +%s) - t0)) -gt "${LINUXFS_OUTPUT_WAIT:-30}" ]; then
      kill $tee
      echo "suite: $name ended, but something it started still holds its output: a failure here"
      [ $rc != 0 ] || { rc=1; echo 1 > "$d/rc"; }
      break
    fi
    sleep 0.1
  done
  wait $tee 2> /dev/null
  [ $rc != 77 ] || { echo "suite: $name exited 77, a skip: a failure here"; rc=1; }
  echo "suite: end $name, exit $rc"
  exit $rc ;;
suite)
  [ "$#" -ge 2 ] || usage
  ROOT=$(cd "$(dirname "$0")/../.." && pwd)
  E=$(cd "$1" && pwd) || exit 1
  shift
  job=$(sed -n 's/^job=//p' "$E/meta")
  PY=$(command -v python3 || command -v python) || { echo "evidence.sh: no python" >&2; exit 1; }
  D=$(mktemp -d "${TMPDIR:-/tmp}/suite.XXXXXX") || exit 1
  trap 'rm -rf "${D:?}"' EXIT
  mkdir "$D/tests"
  "$PY" "$ROOT/tests/lib/suite.py" list "$job" "$ROOT" > "$D/list" || exit 1
  # spec: shipyard scripts/run-repo-tests.sh header -- it runs every tests/*.sh it finds and drops the log of one that passed, so it is
  #       given a directory of stand-ins, one for each test listed here, with that test's own "# platform:" line
  while IFS= read -r t; do
    case $t in step:*|mutant:*) continue ;; esac
    { echo '#!/bin/sh'; grep -m 1 '^# platform:' "$ROOT/$t"
      printf 'cd "%s" && exec sh tests/lib/evidence.sh run "%s" "%s"\n' "$ROOT" "$E" "$t"; } > "$D/$t" || exit 1
  done < "$D/list"
  # spec: shipyard scripts/run-repo-tests.sh -- it prints a test's output only when it fails, so this line is what says that tests began
  echo "suite: begin the tests of $job"
  cd "$D" && "$@" ;;
*) usage ;;
esac
