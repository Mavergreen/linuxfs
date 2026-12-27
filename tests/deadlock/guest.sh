#!/bin/sh
# usage: guest.sh WHAT KEXT    in a throwaway 10.9 guest only. Every line is printed as it comes: a wedged guest gives nothing back later.
#   nothing this starts may hold the ssh session's pipes: a program stuck in the kernel never closes them
set -u
[ "${LINUXFS_DISPOSABLE_GUEST:-0}" = 1 ] || { echo "only in a throwaway guest"; exit 77; }
WHAT=$1 KEXT=$2 HERE=$(cd "$(dirname "$0")" && pwd) W=/private/tmp/dl PY="/usr/bin/python2.7 -B"
L=/usr/local/mavergreen/linuxfs/bin/linuxfs
mkdir -p $W; chmod 755 "$HERE/racefs"
say() { echo "[$(date -u +%H:%M:%S)] $*"; }
# within SECS CMD...: runs CMD aside, its words to $W/said; "after N s, exit S", or "STILL RUNNING", and it is left alone (its pid in $kept)
within() {
  wi_s=$1; shift; rm -f $W/rc; : > $W/said; wi_t=$(date +%s); kept=
  ( "$@" > $W/said 2>&1; echo $? > $W/rc ) < /dev/null > /dev/null 2>&1 & wi_p=$!
  while [ ! -s $W/rc ] && [ $(($(date +%s) - wi_t)) -lt "$wi_s" ]; do sleep 1; done
  if [ -s $W/rc ]; then say "after $(($(date +%s) - wi_t)) s, exit $(cat $W/rc): $*"; else kept=$wi_p; say "STILL RUNNING after $wi_s s: $*"; fi
  sed 's/^/    /' $W/said | tail -n 40
}
# stacks NAME PATTERN: every thread's kernel stack, of the programs whose spindump heading matches PATTERN, and where the kext is loaded
stacks() {
  kextstat 2> /dev/null | grep -i fuse
  sudo -n /usr/sbin/spindump -notarget 2 20 -file "$W/$1.spin" < /dev/null > $W/spin.log 2>&1 & st_p=$!
  st_i=0; while kill -0 $st_p 2> /dev/null && [ $st_i -lt 90 ]; do sleep 1; st_i=$((st_i + 1)); done
  [ -s "$W/$1.spin" ] || { say "spindump gave nothing in $st_i s"; cat $W/spin.log; return; }
  awk -v p="$2" '/^Process: /{ on = ($0 ~ p) } on' "$W/$1.spin" | head -n "${3:-160}"
}
n=0
racefs_mount() { # a new volume at $M, by racefs
  n=$((n + 1)); M=$W/m$n; mkdir -p $M $W/b$n
  "$HERE/racefs" $W/b$n $M -f -s -o nobrowse < /dev/null > $W/racefs$n.log 2>&1 &
  D=$!; i=0; while ! mount | grep -qF " on $M ("; do i=$((i + 1)); [ $i -lt 30 ] || { say "racefs did not mount"; cat $W/racefs$n.log; return 1; }; sleep 1; done
}
ext4_mount() { # a new volume at $M, by linuxfs
  n=$((n + 1)); M=$W/m$n; mkdir -p $M; gzip -dc "$HERE/../../images/ext4.img.gz" > $W/i$n.img
  "$L" mount $W/i$n.img $M < /dev/null > $W/mount$n.log 2>&1 || { say "linuxfs mount failed"; cat $W/mount$n.log; return 1; }
  D=$("$L" status | awk -F"$(printf '\t')" -v m="$M" '$3 == m { print $1; exit }'); say "ext4 on $M, lklfuse $D"
}
case_on() { # MOUNTER CASE ROUNDS [--busy]
  "$1"_mount || return 2
  $PY "$HERE/names.py" --rounds "$3" ${4:-} $M "$2" < /dev/null > $W/case.out 2>&1; co=$?
  say "[$KEXT $1${4:+ busy}] $(cat $W/case.out)"
  [ $co -ne 0 ] || umount $M < /dev/null > /dev/null 2>&1 || true
  return $co
}
all_cases() { # MOUNTER ROUNDS: each on a volume of its own, so one that hangs stops no other; the first two hangs' stacks
  shown=0
  for busy in "" --busy; do for c in $($PY "$HERE/names.py" --cases); do
    case_on "$1" "$c" "$2" $busy
    if [ $? -eq 3 ] && [ $shown -lt 2 ]; then
      shown=$((shown + 1)); pids=$(sed 's/.*pids //' $W/case.out | tr ' ' '|'); stacks "$c$busy" "[[]($pids)[]]"
    fi
  done; done
  say "the daemons alive: $(pgrep racefs lklfuse | wc -l)"
}
rate() { # MOUNTER CASE TIMES: how soon it hangs, volume after volume
  j=0; while [ $j -lt "$3" ]; do j=$((j + 1)); case_on "$1" "$2" 1000; done
}
trace() { # every take and let go of a node's lock, by the two programs, up to the hang
  racefs_mount || return
  sudo -n dtrace -q -x switchrate=20hz -x bufsize=32m -o $W/locks.txt -n '
    fbt::fuse_node_lock1:entry /execname == "Python" || execname == "python2.7"/ { self->n = arg0; self->g = 1; printf("%d %d wants %x parent %x type %d\n", timestamp, pid, arg0, *(uint64_t *)(arg0 + 0x18), *(uint32_t *)(arg0 + 0x268)); }
    fbt::fuse_node_lock1:return /self->g/ { printf("%d %d has %x says %d\n", timestamp, pid, self->n, (int)arg1); self->g = 0; }
    fbt::fuse_node_unlock1:entry /execname == "Python" || execname == "python2.7"/ { printf("%d %d drops %x\n", timestamp, pid, arg0); }
    fbt::fuse_biglock_vnop_link:entry, fbt::fuse_biglock_vnop_remove:entry { printf("%d %d %s\n", timestamp, pid, probefunc); }' < /dev/null > $W/dtrace.log 2>&1 &
  sleep 15; cat $W/dtrace.log
  $PY "$HERE/names.py" --rounds 1500 $M link-unlink < /dev/null; r=$?
  sleep 3; say "exit $r; the last calls and locks, by time:"; sort -n $W/locks.txt | grep . | tail -n 60; ls -l $W/locks.txt
  say "which of link's two locks came first, by address or by parent, in every round (type 1 a file, 2 a folder):"
  sort -n $W/locks.txt | awk '$3 == "fuse_biglock_vnop_link" { next1[$2] = 1; next } $3 == "wants" && next1[$2] { c[$8]++; last = $8; next1[$2] = 0 }
    END { for (t in c) print "    type " t " first: " c[t] " times"; print "    in the last: type " last }'
}
healthy() { # an ext4 disk of its own, mounted by DiskArbitration: $PART
  gzip -dc "$HERE/../../images/gpt-ext4.img.gz" > $W/healthy.img
  hdiutil attach $W/healthy.img < /dev/null > $W/att 2>&1; cat $W/att
  PART=$(awk '/^\/dev\/disk[0-9]*s[0-9]/ { sub("/dev/", "", $1); print $1 }' $W/att | tail -n 1); sleep 15; mount | grep "$PART\|macfuse"
}
fa() { say "First Aid on $PART: $1"; within "$2" diskutil verifyVolume "/dev/$PART"; }
firstaid() {
  healthy; fa "nothing else wrong" 240
  ext4_mount || return; echo x > $M/held; ( exec sleep 100000 < $M/held > /dev/null 2>&1 ) & sleep 1
  fa "a volume with a file held open, its lklfuse well" 240
  kill -STOP "$D"; say "lklfuse $D stopped by SIGSTOP"; sleep 5
  fa "that lklfuse stopped" 420
  [ -z "$kept" ] || stacks fa-stopped 'diskutil|diskmanagementd|fsck_|linuxfs-fs|storagekitd' 220
  kill -CONT "$D"; say "lklfuse $D goes on"; i=0
  while [ -n "$kept" ] && [ ! -s $W/rc ] && [ $i -lt 120 ]; do sleep 1; i=$((i + 1)); done
  say "First Aid, $i s after it went on: exit $(cat $W/rc 2> /dev/null || echo none)"; tail -n 20 $W/said; sleep 10; mount | grep macfuse
  ext4_mount || return; r=0; j=0
  while [ $r -ne 3 ] && [ $j -lt 8 ]; do
    j=$((j + 1)); mkdir $M/t$j; $PY "$HERE/names.py" --rounds 600 $M/t$j link-unlink < /dev/null > $W/case.out 2>&1; r=$?; say "$(cat $W/case.out)"
  done
  [ $r -eq 3 ] || { say "no deadlock to be had"; return; }
  fa "a deadlocked volume, no file open on it" 240
  ( exec ls $M/t$j/a > /dev/null 2>&1 < /dev/null ) & sleep 3
  fa "a deadlocked volume, and an ls stuck in its folder" 420
  [ -z "$kept" ] || stacks fa-deadlocked 'diskutil|diskmanagementd|fsck_|linuxfs-fs|/ls ' 220
}
forced() { # HOW...: a forced unmount with the filesystem's program stopped, idle and with a question in the air
  for state in idle asked; do
    ext4_mount || return; mkdir $M/d; echo x > $M/d/f; kill -STOP "$D"; say "$state: lklfuse $D stopped"
    if [ $state = asked ]; then ( ls -l $M/d > $W/ls.out 2>&1; date -u "+[%H:%M:%S] the ls came back: $?" >> $W/ls.out ) < /dev/null > /dev/null 2>&1 & sleep 3; fi
    within 700 "$@" $M
    [ -z "$kept" ] || stacks "forced-$state" 'umount|diskutil|diskarbitrationd|/ls ' 160
    mount | grep -F " on $M (" || say "$M is not in the mount table"
    [ $state = idle ] || cat $W/ls.out
    ps -o pid,stat,command -p "$D"
  done
}
sw_vers; sysctl -n hw.ncpu
case $WHAT in
  cases-*) all_cases "${WHAT#cases-}" "$3" ;;
  rate) for c in link-unlink linkout-unlink; do rate racefs $c 12; done; rate ext4 link-unlink 8 ;;
  trace) trace ;;
  firstaid) firstaid ;;
  forced-umount) forced umount -f ;;
  forced-diskutil) forced diskutil unmount force ;;
  calls) ext4_mount && $PY "$HERE/races.py" --rounds 400 --table --only "$($PY - "$HERE" <<'P'
import sys; sys.path.insert(0, sys.argv[1]); import races; print(','.join(p for p in races.PAIRS if p not in ('unlink-link', 'move-link')))
P
)" $M/races < /dev/null; "$L" unmount $M ;;
  listing) shift 2; for fs in "$@"; do t=$(date +%s); sh "$HERE/../listing-darwin.sh" "$HERE/../../images" "$fs" < /dev/null; say "listing-darwin.sh $fs: exit $?, $(($(date +%s) - t)) s, the HFS+ control in it"; done ;;
esac
say "done: $WHAT $KEXT"
