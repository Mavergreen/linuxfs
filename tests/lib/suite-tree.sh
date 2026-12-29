# platform: host-agnostic
#   Sourced by tests/suite-test.sh and tests/gate-record-test.sh, which provide T: tree makes $T/r.
tree() {  # a repo with one test of each kind, and workflows whose jobs run them and publish
  rm -rf "${T:?}/r"; mkdir -p "$T/r/tests/lib" "$T/r/.github/workflows"
  printf '#!/bin/sh\n# platform: host-agnostic\ncc tests/a.c\n. tests/lib/a.sh\n' > "$T/r/tests/a-test.sh"
  printf '#!/bin/sh\n# platform: macOS-only -- a reason\n' > "$T/r/tests/b-test.sh"
  printf '#!/bin/sh\n# platform: macOS-only -- a reason\n' > "$T/r/tests/c-round.sh"
  : > "$T/r/tests/a.c"; printf 'echo "# RETRIED attach-stall: $1"\n' > "$T/r/tests/lib/a.sh"
  cat > "$T/r/.github/workflows/w.yml" <<'YML'
jobs:
  build:
    steps:
      - run: sh tests/lib/evidence.sh start build suite-evidence
      - run: ls
        shell: sh tests/lib/evidence.sh run suite-evidence step:look-again bash -e {0}
  mac:
    strategy:
      matrix:
        part: [one, two]
    steps:
      - run: sh tests/lib/evidence.sh start "mac-${{ matrix.part }}" suite-evidence
  later:
    strategy:
      matrix:
        part: [three]
    steps:
      - run: sh tests/lib/evidence.sh start "late-${{ matrix.part }}" suite-evidence
YML
  cat > "$T/r/.github/workflows/release.yml" <<'YML'
on:
  workflow_dispatch:
    inputs:
      gate_override:
        type: string
jobs:
  gate-record:
    needs: [build, mac]
    if: ${{ !cancelled() }}
    steps:
      - run: record
  gate-check:
    name: This commit has a gate record that passed
    needs: [gate-record]
    if: ${{ !cancelled() }}
    steps:
      - continue-on-error: true
        run: fetch
  publish:
    # always() here is only a comment
    needs: [build, gate-record, gate-check]
    if: needs.build.outputs.publish == 'yes'
    uses: Mavergreen/shipyard/.github/workflows/publish-release.yml@v1
YML
  cat > "$T/r/.github/workflows/reconcile.yml" <<'YML'
jobs:
  reconcile:
    uses: Mavergreen/shipyard/.github/workflows/reconcile.yml@v1
    with:
      dispatch-field: reconcile=true
YML
  cat > "$T/r/tests/SUITE" <<'SUITE'
# a comment
allow attach-stall 1
tests/a-test.sh  linux  push  build
tests/b-test.sh  guest  push  mac-one mac-two
step:look-again  linux  push  build late-three
tests/c-round.sh hand   a person has to press the button
SUITE
  cat > "$T/r/tests/FLOORS" <<'FLOORS'
# a comment
tests/a-test.sh build   1 2
tests/b-test.sh mac-one 1 1
tests/b-test.sh mac-two 1 1
step:look-again build   1 1
step:look-again late-three 1 1
FLOORS
}
mutant_tree() {  # and two mutants: one the build job must see, and one that waits for its fix
  tree
  for m in bad-a later; do
    mkdir -p "$T/r/tests/mutants/$m"; printf 'tests/a-test.sh\nthe a check\n' > "$T/r/tests/mutants/$m/expects"; echo linux > "$T/r/tests/mutants/$m/layer"
    echo A=1 > "$T/r/tests/mutants/$m/env"
  done
  echo 7 > "$T/r/tests/mutants/bad-a/row"; printf 'patches/fix\nthe fix on another branch\n' > "$T/r/tests/mutants/later/waits"
  echo 'build tests/a-test.sh' > "$T/r/tests/mutants/JOBS"
}
