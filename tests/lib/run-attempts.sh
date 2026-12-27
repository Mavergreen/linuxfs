#!/bin/sh
# platform: host-agnostic -- needs gh, with a token that may read the repo's Actions
#   usage: run-attempts.sh OWNER/REPO RUN_ID DIR
#          DIR/jobs.json: every job of every attempt of the run; DIR/ID.log: the log of each that a later attempt ran again, for
#          tests/lib/suite.py record --attempts, which refuses one whose log is missing (ID.part is what came of a failed fetch).
# platform: api.github.com -- a job an attempt carries over is listed again with a new id and its old started_at; one that ran again has a
#           new started_at (runs 51711932755 and 51709205947, 2026-12)
set -eu
[ "$#" -eq 3 ] || { echo "usage: run-attempts.sh OWNER/REPO RUN_ID DIR" >&2; exit 2; }
D=$3
mkdir -p "$D"
gh api --paginate "repos/$1/actions/runs/$2/jobs?filter=all&per_page=100" --jq '.jobs' > "$D/pages"
jq -s add "$D/pages" > "$D/jobs.json"
jq -r '[.[] | select(.conclusion != "skipped" and .started_at != null)] | group_by(.name)[] | unique_by(.started_at) | .[:-1][] | .id' "$D/jobs.json" > "$D/again"
# platform: gh 2.96 refuses a log with terminal escape sequences unless told not to; one without that option refuses the option
while read -r id; do
  if gh api --allow-escape-sequences "repos/$1/actions/jobs/$id/logs" > "$D/$id.part" || gh api "repos/$1/actions/jobs/$id/logs" > "$D/$id.part"; then
    mv "$D/$id.part" "$D/$id.log"
  fi
done < "$D/again"
