#!/bin/sh
# platform: host-agnostic
#   usage: evidence.sh start JOB DIR          at the repo's root: DIR is JOB's evidence (which commit, shipyard and macFUSE)
#          evidence.sh run DIR TEST [ARG...]  sh TEST ARG..., its output and exit status kept in DIR; for step:NAME or
#                                             mutant:NAME, the ARGs are the command. Exits as it did, but a skip (77) is a failure, 1
#          evidence.sh suite DIR RUNNER...    every test tests/SUITE lists for DIR's job, through RUNNER, shipyard's run-repo-tests.sh
#          tests/lib/suite.py record makes the gate record from the DIRs, uploaded as suite-evidence-JOB-aATTEMPT.
set -u
usage() { sed -n 's/^#   usage: /usage: /p; s/^#          evidence/       evidence/p' "$0" >&2; exit 2; }
[ "$#" -ge 2 ] || usage
what=$1; shift
case $what in
start)
  [ "$#" -eq 2 ] || usage
  mkdir -p "$2/tests" || exit 1
  { echo "job=$1"; echo "sha=${GITHUB_SHA:-}"; echo "attempt=${GITHUB_RUN_ATTEMPT:-1}"; echo "shipyard=${SHIPYARD_VERSION:-}"
    echo "macfuse=$(tr -d '[:space:]' < components/macfuse/version)"; } > "$2/meta" ;;
run)
  [ "$#" -ge 2 ] || usage
  [ -f "$1/meta" ] || { echo "evidence.sh: $1 is no job's evidence (evidence.sh start)" >&2; exit 2; }
  name=$2 d=$1/tests/$(printf '%s' "$2" | tr '/:' '__'); shift 2
  case $name in step:*|mutant:*) ;; *) set -- sh "$name" "$@" ;; esac
  # platform: a test called twice in one job keeps both runs' logs
  i=1; while [ -e "$d.$i" ]; do i=$((i + 1)); done; d=$d.$i
  mkdir -p "$d" || exit 1
  echo "$name" > "$d/name"
  echo "suite: begin $name"
  t0=$(date +%s)
  { "$@"; echo $? > "$d/rc"; } 2>&1 | tee "$d/log"
  echo $(($(date +%s) - t0)) > "$d/secs"
  rc=$(cat "$d/rc" 2> /dev/null) || rc=1
  [ "$rc" != 77 ] || { echo "suite: $name exited 77, a skip: a failure here"; rc=1; }
  echo "suite: end $name, exit $rc"
  exit "$rc" ;;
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
  cd "$D" && "$@" ;;
*) usage ;;
esac
