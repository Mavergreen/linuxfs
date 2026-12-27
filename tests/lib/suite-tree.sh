# platform: host-agnostic
#   Sourced by tests/suite-test.sh and tests/gate-record-test.sh, which provide T: tree makes $T/r.
tree() {  # a repo with one test of each kind, and a workflow whose jobs run them
  rm -rf "${T:?}/r"; mkdir -p "$T/r/tests/lib" "$T/r/.github/workflows"
  printf '#!/bin/sh\n# platform: host-agnostic\ncc tests/a.c\n. tests/lib/a.sh\n' > "$T/r/tests/a-test.sh"
  printf '#!/bin/sh\n# platform: macOS-only -- a reason\n' > "$T/r/tests/b-test.sh"
  printf '#!/bin/sh\n# platform: macOS-only -- a reason\n' > "$T/r/tests/c-round.sh"
  : > "$T/r/tests/a.c"; : > "$T/r/tests/lib/a.sh"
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
YML
  cat > "$T/r/tests/SUITE" <<'SUITE'
# a comment
allow attach-stall 1
tests/a-test.sh  linux  push  build
tests/b-test.sh  guest  push  mac-one mac-two
step:look-again  linux  push  build
tests/c-round.sh hand   a person has to press the button
SUITE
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
