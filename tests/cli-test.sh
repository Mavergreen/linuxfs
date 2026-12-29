#!/bin/sh
# platform: host-agnostic -- runs cli/linuxfs against stand-ins for lklfuse, the prober, mount, diskutil and lsof
#   usage: cli-test.sh
#          What cli/linuxfs asks of lklfuse and the Mac, without macFUSE: the options it passes, the mount point
#          it picks, the dirty-NTFS fallback, refusals, unmount through diskutil, list and status.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/cli-test.XXXXXX"); T=$(cd "$T" && pwd -P); trap 'pkill -f "$T/bin/lklfuse" 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/Volumes"; : > "$T/mtab"
# platform: macOS -- hdiutil attach gives the attaching user /dev/diskN and /dev/rdiskN (lowest numbers first), and the CLI asks
#   the real /dev whether a raw node is readable and writable before it uses its prober or the opener. So every disk here is
#   disk9NN, a number no attach reaches: with disk3 and disk4, a test running beside this one (fs-test.sh attaches images) made
#   them real and readable, and the Fusion and da-mount cases took the other path and failed.
# spec: tools/fsrules.h fsrules_access -- the stand-in prober answers --access with the real one (tools/probe.c and fsrules.c),
#       so the rule the CLI follows here is the one the root mount program follows
if [ "$(uname -s)" = Linux ]; then
  cc -O2 -Wall -Werror -o "$T/realprobe" "$ROOT/tools/probe.c" "$ROOT/tools/fsrules.c" || exit 1
else
  . "$ROOT/build/msc.sh"
  CL=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$ROOT/components/clang22" 2>/dev/null) || exit 1
  SDK=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" 2>/dev/null) || exit 1
  "$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -O2 -Wall -Werror -fuse-ld=lld \
    -o "$T/realprobe" "$ROOT/tools/probe.c" "$ROOT/tools/fsrules.c" || exit 1
fi
cat > "$T/bin/mount" <<EOF
#!/bin/sh
cat "$T/mtab"
EOF
cat > "$T/bin/lklfuse" <<EOF
#!/bin/sh
LC_ALL=C; export LC_ALL   # (its own tr and grep take any byte, as lklfuse does)
case "\$*" in *hibercheck*) echo "\$*" >> "$T/hibercalls"; [ -z "\${FAKE_HIBER_LOG:-}" ] || echo "\$FAKE_HIBER_LOG"; [ "\${FAKE_HIBER:-}" != hang ] || exec sleep 30; exit "\${FAKE_HIBER:-0}" ;; esac
echo "\$*" >> "$T/calls"
mnt=\$(eval echo "\\\${\$#}")
case "\$mnt" in /dev/fd/*) fdn=\${mnt#/dev/fd/}; if { true >&"\$fdn"; } 2>/dev/null; then echo "fd \$fdn open" >> "$T/fdcalls"; else echo "fd \$fdn closed" >> "$T/fdcalls"; fi; mnt=\$FAKE_FD_MNT ;; esac
case "\${FAKE_MODE:-ok}" in
  dirty) case "\$*" in *,ro\ *|*,ro) ;; *) echo "ntfs3: volume is dirty and \"force\" flag is not set!"; exit 1 ;; esac ;;
  locked) echo "unable to exclusively lock /tmp/x.lock: Resource temporarily unavailable"; exit 2 ;;
  apfsro-*) case "\$*" in *,ro\ *) ;; *) echo "APFS (vda): \${FAKE_APFSRO:-no reason}"; echo "can't mount disk: Invalid argument"; exit 1 ;; esac ;;
  exit0) exit 0 ;;   # macFUSE refused the mount (its mount is asynchronous): lklfuse ends, status 0, and nothing is mounted
  exit3) echo "lklfuse: refused"; exit 3 ;;
esac
if [ -n "\${FAKE_ENCRYPTED:-}" ]; then
  case "\$*" in
    *passfd=5*) IFS= read -r got <&5 || got=; printf '%s\n' "\$got" > "$T/pwgot"
      [ "\$got" = "\$FAKE_ENCRYPTED" ] || { echo "APFS: wrong password for the encrypted volume (hint: test)"; echo "can't mount disk: Key was rejected by service"; exit 1; } ;;
    *) echo "APFS: volume is encrypted: mount it with its password (hint: test)"; echo "can't mount disk: Required key not available"; exit 1 ;;
  esac
  case "\$*" in *opts=readwrite*) echo "APFS: an encrypted volume can only be mounted read-only"; echo "can't mount disk: Read-only file system"; exit 1 ;; esac
fi
lock=\$(echo "\$*" | tr , "\\n" | sed -n "s/^lock=//p")
case "\$lock" in
  /dev/fd/*) ;;   # the opener holds it, as its own descriptor
  *) mkdir "\$lock.held" 2>/dev/null || { echo "unable to exclusively lock \$lock: Resource temporarily unavailable"; exit 2; }
     trap 'rmdir "\$lock.held"' EXIT ;;
esac
# the mount line macFUSE would make: named by fsname=, typed macfuse_<fstypename> (root's channel: root's, taken as ext4);
# exFAT and FAT have no fstypename, so their type is plain macfuse
fsn=\$(echo "\$*" | tr , "\\n" | sed -n "s/^fsname=//p" | tail -n 1); ft=\$(echo "\$*" | tr , "\\n" | sed -n "s/^fstypename=//p" | tail -n 1)
case \$* in *type=exfat,*|*type=vfat,*) mt=macfuse ;; *) mt=macfuse_\${ft:-ext4} ;; esac
# platform: MEASURED on 10.9 -- the table has the mount point as HFS+ keeps it, decomposed, whatever the caller wrote
[ "\$(uname -s)" != Darwin ] || { d=\$(printf %s "\$mnt" | /usr/bin/iconv -f UTF-8 -t UTF-8-MAC 2>/dev/null) && mnt=\$d; }
echo "\${fsn:-linuxfs@x} on \$mnt (\$mt, local, nodev, nosuid, synchronous, mounted by \$(id -un))" >> "$T/mtab"
while grep -qF " on \$mnt (" "$T/mtab"; do sleep 0.1; done
sleep "\${FAKE_LINGER:-0}"   # (writing what it still holds, its lock kept)
exit 0
EOF
cat > "$T/bin/probe" <<EOF
#!/bin/sh
# --mounts and --mount-at, as tools/probe.c answers them, from the stand-in table; test's -ef is the filesystem's own word on whether
# two names are one directory, and a mount point that is not there here is known by its exact name alone
if [ "\$1" = --mounts ]; then
  LC_ALL=C awk -v me="\$(/usr/bin/id -un 2> /dev/null)" -v uid="\$(/usr/bin/id -u)" 'BEGIN { for (i = 1; i < 256; i++) ord[sprintf("%c", i)] = i }
    { o = index(\$0, " on "); if (!o) next; r = substr(\$0, o + 4); for (i = length(r); i > 0; i--) if (substr(r, i, 2) == " (") break
      s = substr(\$0, 1, o - 1); m = substr(r, 1, i - 1); p = substr(r, i + 2); sub(/\)\$/, "", p); t = p; sub(/,.*\$/, "", t); u = 0
      if (match(p, /mounted by [^,]*/)) { u = substr(p, RSTART + 11, RLENGTH - 11); u = u == me ? uid : 99 }
      h = 7; k = s "\t" m; for (i = 1; i <= length(k); i++) h = (h * 31 + ord[substr(k, i, 1)]) % 16777213
      printf "%x:f\t%s\t%s\t%s\t%s\t%s\n", h, s, m, t, p ~ /read-only/ ? "ro" : "rw", u }' "$T/mtab"
  exit 0
fi
# --unmount, as umount does it here; FAKE_SILENT is a path whose filesystem does not answer; with FAKE_SILENT_FOR, a mount
# that answers after that many seconds
if [ "\$1" = --unmount ]; then exec umount \${4:+-f} "\$3"; fi
if [ "\$1" = --mount-at ] && [ "\$2" = "\${FAKE_SILENT:-}" ] && { [ -z "\${FAKE_SILENT_FOR:-}" ] || { [ "\${3:-2}" -lt "\$FAKE_SILENT_FOR" ] && grep -qF " on \$2 (" "$T/mtab"; }; }; then "\$0" --mounts | LC_ALL=C awk -F'	' -v m="\$2" '\$3 == m'; exit 3; fi
if [ "\$1" = --mount-at ]; then
  l=\$("\$0" --mounts | while IFS='	' read -r a b c d; do [ "\$c" = "\$2" ] || [ "\$c" -ef "\$2" ] || continue; printf '%s\t%s\t%s\t%s\n' "\$a" "\$b" "\$c" "\$d"; done | sed -n '\$p')
  [ -n "\$l" ] || exit 1; printf '%s\n' "\$l"; exit 0
fi
if [ "\$1" = --access ]; then echo "\$*" >> "$T/accesscalls"; exec "$T/realprobe" "\$@"; fi
# the process's own groups (linuxfs-probe --groups): FAKE_GROUPS, else 20 alone
if [ "\$1" = --groups ]; then echo "\${FAKE_GROUPS-20}"; exit 0; fi
if [ "\$1" = --uuid ]; then [ -n "\${FAKE_UUID:-}" ] || exit 1; echo "\$FAKE_UUID"; exit 0; fi
echo "\$1" >> "$T/probecalls"
case "\$1" in */rdisk903) echo unknown; exit 1 ;; esac
if [ -n "\${FAKE_FUSION:-}" ]; then
  case "\$1" in
    *ssd.img) printf 'apfs\tFused\tfusion-main 00112233445566778899aabbccddeeff\n'; exit 0 ;;
    *hdd.img) printf 'apfs\t\tfusion-tier2 00112233445566778899aabbccddeeff\n'; exit 0 ;;
  esac
fi
case "\${FAKE_PROBE:-ext4}" in
  none) echo unknown; exit 1 ;;
  unreadable) exit 2 ;;
  *) printf '%s\t%s%s\n' "\${FAKE_PROBE:-ext4}" "\${FAKE_LABEL-my data}" "\${FAKE_FLAGS:+\$(printf '\t\t%s' "\$FAKE_FLAGS")}" ;;
esac
EOF
cat > "$T/bin/diskutil" <<EOF
#!/bin/sh
LC_ALL=C; export LC_ALL
case "\$1" in
  unmount) echo "\$*" >> "$T/ucalls"
           if [ "\$2" = force ]; then echo "diskutil unmount force \$3" >> "$T/calls"; shift; else [ -z "\${FAKE_BUSY:-}" ] || exit 1; fi
           grep -vF " on \$2 (" "$T/mtab" > "$T/mtab.new"; mv "$T/mtab.new" "$T/mtab"; echo "Unmount successful for \$2" ;;
  mount) shift; echo "diskutil mount \$*" >> "$T/dcalls"
         if [ "\${FAKE_DISKUTIL:-}" = busy ]; then echo "Volume on disk905 failed to mount: resource busy" >&2; exit 1; fi
         if [ "\${FAKE_DISKUTIL:-}" = already ]; then echo "Volume on disk905 failed to mount; it is already mounted" >&2; exit 1; fi
         echo "Volume NAME on \${2:-\$1} mounted" ;;
  info) printf '%s\n' "   Device Identifier:         \$2"
        case "\${FAKE_INFO:-}" in none) echo "   Mount Point:" ;; space) echo "   Mount Point:               /Volumes/My Disk" ;; *) echo "   Mount Point:               /Volumes/Fresh" ;; esac ;;
  list) printf '%s\n' "/dev/disk903" "   #:  TYPE NAME  SIZE  IDENTIFIER" "   0:  GUID_partition_scheme  *16 GB  disk903" "   1:  Linux  data  8.0 GB  disk903s1" "   2:  Microsoft Basic Data  win  8.0 GB  disk903s2" "/dev/disk904" "   #:  TYPE NAME  SIZE  IDENTIFIER" "   0:  stick  *4.0 GB  disk904" ;;
esac
EOF
cat > "$T/bin/umount" <<EOF
#!/bin/sh
LC_ALL=C; export LC_ALL
echo "umount \$*" >> "$T/calls"
if [ "\$1" = -f ]; then shift; else [ -z "\${FAKE_BUSY:-}" ] || exit 1; fi
grep -vF " on \$1 (" "$T/mtab" > "$T/mtab.new"; mv "$T/mtab.new" "$T/mtab"
EOF
chmod 755 "$T/bin/umount"
cat > "$T/bin/hdiutil" <<EOF
#!/bin/sh
[ "\$1" = info ] || exit 1
[ -n "\${FAKE_HDIUTIL_IMAGE:-}" ] || { echo "framework       : 1"; exit 0; }
printf '%s\n' "framework       : 1" "================================================" "image-path      : /elsewhere/other.dmg" "/dev/disk906	GUID_partition_scheme" "/dev/disk906s1	Apple_HFS	/Volumes/Other" "================================================" "image-path      : \$FAKE_HDIUTIL_IMAGE" "/dev/disk907	GUID_partition_scheme	" "/dev/disk907s1	EFI	" "/dev/disk907s2	Linux	"
EOF
chmod 755 "$T/bin/hdiutil"
cat > "$T/bin/lsof" <<EOF
#!/bin/sh
echo "Finder 187 me cwd DIR 1,5 0 1 \$(LC_ALL=C sed -n '\$s/^.* on \(.*\) (.*/\1/p' "$T/mtab")/d" |
  if [ "\${LC_ALL:-}" = C ]; then sed 's/é/\\\\xc3\\\\xa9/g'; else cat; fi   # platform: 10.9 -- as lsof writes é in the C locale (measured)
EOF
cat > "$T/bin/agent" <<EOF
#!/bin/sh
echo "agent \$*" >> "$T/dcalls"
cat > "$T/agent.pw"
exit \${FAKE_AGENT_RC:-0}
EOF
cat > "$T/bin/sysctl" <<'EOF'
#!/bin/sh
# stand-in: FAKE_SYSCTL_RC (default 1: unreadable), FAKE_ALLOW_OTHER, FAKE_ADMIN_GROUP
[ "${FAKE_SYSCTL_RC:-1}" = 0 ] || exit "${FAKE_SYSCTL_RC:-1}"
case $2 in
  vfs.generic.macfuse.tunables.allow_other) echo "${FAKE_ALLOW_OTHER:-0}" ;;
  vfs.generic.macfuse.tunables.admin_group) echo "${FAKE_ADMIN_GROUP:-80}" ;;
  *) exit 1 ;;
esac
EOF
cat > "$T/bin/id" <<'EOF'
#!/bin/sh
[ "$1" = -G ] && [ -n "${FAKE_ID_G:-}" ] && { echo "$FAKE_ID_G"; exit 0; }
exec /usr/bin/id "$@"
EOF
chmod 755 "$T/bin"/*
# platform: cli/linuxfs is macOS-only and leans on two BSD behaviours GNU coreutils lacks: stat -f FORMAT, and cut -c
#           counting characters, not bytes, in a UTF-8 locale. Off macOS these stand-ins supply both (stat's three formats
#           as GNU's -c; cut -c 1-N through perl), so the suite also runs on the Linux CI host
if [ "$(uname)" != Darwin ]; then
  cat > "$T/bin/stat" <<'EOF2'
#!/bin/sh
[ "$1" = -f ] || exec /usr/bin/stat "$@"
case $2 in %d) f=%d ;; %Lp) f=%a ;; %u) f=%u ;; *) echo "stat stand-in: no GNU form for -f $2" >&2; exit 2 ;; esac
shift 2; exec /usr/bin/stat -c "$f" "$@"
EOF2
  cat > "$T/bin/cut" <<'EOF2'
#!/bin/sh
case $#:$1:$2 in 2:-c:1-*) N=${2#1-} LC_ALL=C exec perl -CS -ne 'chomp; print substr($_, 0, $ENV{N}), "\n"' ;; esac
exec /usr/bin/cut "$@"
EOF2
  # platform: Linux -- GNU ps works lstart out from the time since boot, so it can move by a second; the kernel's own number does not
  cat > "$T/bin/ps" <<'EOF2'
#!/bin/sh
[ "$1 $2 $3" = "-o lstart= -p" ] || exec /usr/bin/ps "$@"
[ -r "/proc/$4/stat" ] && sed 's/^.*) //' "/proc/$4/stat" | cut -d ' ' -f 20
EOF2
  chmod +x "$T/bin/stat" "$T/bin/cut" "$T/bin/ps"
fi
export PATH="$T/bin:$PATH" LINUXFS_LKLFUSE="$T/bin/lklfuse" LINUXFS_PROBE="$T/bin/probe" LINUXFS_OPEN="$T/none"
export LINUXFS_MACHINE_DOMAIN=test.machine LINUXFS_AGENT="$T/bin/agent"
# spec: cli/linuxfs FILESYSTEMS -- the bundles' volume icons are looked for here, never in this machine's /System (empty until a case below makes one)
mkdir -p "$T/Filesystems"; export LINUXFS_FILESYSTEMS="$T/Filesystems"
export LINUXFS_DOMAIN=test.linuxfs LINUXFS_STATE="$T/state" LINUXFS_LOGS="$T/logs" LINUXFS_VOLUMES="$T/Volumes" LINUXFS_LOCKS="$T/locks" LINUXFS_WAIT=50
L=$ROOT/cli/linuxfs
n=0 bad=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
last() { tail -n 1 "$T/calls"; }
: > "$T/img"; : > "$T/img2"

out=$(sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "$T/Volumes/my data" ]; ok $? "mounts an image at /Volumes/<label> (got '$out')"
c=$(last)
for o in type=ext4 "uid=$(id -u)" "gid=$(id -g)" owner=root local "volname=my data" "lock=$T/locks/linuxfs-image-"; do
  case $c in *"$o"*) r=0 ;; *) r=1 ;; esac; ok $r "lklfuse gets $o"
done
# spec: docs/DETAILS.md "Resource forks and other Mac metadata" -- 10.9 keeps a resource fork in a ._ file, which noappledouble refuses
case $c in *noappledouble*) r=1 ;; *) r=0 ;; esac; ok $r "lklfuse is not told noappledouble (got '$c')"
case $c in *" $T/img $T/Volumes/my data") r=0 ;; *) r=1 ;; esac; ok $r "lklfuse gets the image's absolute path and the mount point last"
case $c in -f\ *) r=0 ;; *) r=1 ;; esac; ok $r "lklfuse runs in the foreground (-f), since macFUSE does not fork"
sh "$L" status | grep -q "	$T/img	$T/Volumes/my data	ext4	rw\$"; ok $? "status lists the mount"
out=$(FAKE_LABEL="my data" sh "$L" mount "$T/img2" 2>&1)
[ "$out" = "$T/Volumes/my data 1" ]; ok $? "a second volume with the same label gets 'my data 1' (got '$out')"
out=$(sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -ne 0 ]; ok $? "mounting the same image twice is refused"
out=$(sh "$L" unmount "$T/Volumes/my data" 2>&1); rc=$?
[ $rc -eq 0 ] && ! grep -qF "on $T/Volumes/my data (" "$T/mtab"; ok $? "unmount by mount point goes through diskutil"
[ "$(sh "$L" status | grep -c "	$T/img	")" = 0 ]; ok $? "status forgets an unmounted volume"
sh "$L" unmount "$T/img2" > /dev/null 2>&1; ok $? "unmount by image path"

out=$(FAKE_LABEL="a/b" sh "$L" mount "$T/img" 2>&1)
[ "$out" = "$T/Volumes/a-b" ]; ok $? "a label with a slash makes a valid mount point (got '$out')"
out=$(FAKE_BUSY=1 sh "$L" unmount "$T/Volumes/a-b" 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "Finder (pid 187)"; ok $? "a busy unmount fails and names who holds it"
sh "$L" unmount "$T/Volumes/a-b" > /dev/null 2>&1
out=$(FAKE_LABEL="" sh "$L" mount "$T/img" 2>&1)
[ "$out" = "$T/Volumes/img" ]; ok $? "with no label the image's name is used (got '$out')"
sh "$L" unmount "$T/img" > /dev/null 2>&1

# spec: cli/linuxfs --
#       a long label is cut at a character, never inside one; a label the Mac cannot name a folder by
#       falls back to the image's (or device's) name
long="a$(printf 'é%.0s' $(seq 1 150))"
out=$(LC_ALL=C FAKE_LABEL="$long" sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && printf '%s' "$(basename "$out")" | iconv -f UTF-8 -t UTF-8 > /dev/null 2>&1; ok $? "a long label is cut at a character boundary, even in the C locale"
sh "$L" unmount "$T/img" > /dev/null 2>&1
out=$(FAKE_LABEL="$(printf 'bad\377name')" sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "$T/Volumes/img" ]; ok $? "a label that is not UTF-8 falls back to the image's name (got '$out')"
sh "$L" unmount "$T/img" > /dev/null 2>&1
out=$(FAKE_LABEL="$(perl -CO -e 'print "\x{1F600}" x 200')" sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "$T/Volumes/img" ]; ok $? "a label too long for a Mac folder name falls back to the image's name (got '$out')"
sh "$L" unmount "$T/img" > /dev/null 2>&1

: > "$T/a,b=c.img"
out=$(FAKE_LABEL='x,allow_other\' sh "$L" mount "$T/a,b=c.img" 2>&1)
c=$(last)
case $c in *allow_other,*|*,allow_other\ *|*'\'*) r=1 ;; *) r=0 ;; esac; ok $r "a label or file name cannot inject lklfuse options (got: $c)"
case $c in *"volname=x-allow_other-,"*) r=0 ;; *) r=1 ;; esac; ok $r "commas, equals signs and backslashes in the label become -"
case $c in *"fsname=linuxfs@a-b-c.img,"*) r=0 ;; *) r=1 ;; esac; ok $r "and in the image's name"
sh "$L" unmount "$T/a,b=c.img" > /dev/null 2>&1
out=$(FAKE_LABEL="$(printf 'a\033b\177c\rd')" sh "$L" mount "$T/img" 2>&1)
c=$(last)
case $c in *"volname=a-b-c-d,"*) r=0 ;; *) r=1 ;; esac; ok $r "control characters in the label become - (got: $c)"
sh "$L" unmount "$T/img" > /dev/null 2>&1
mkdir -p "$T/home"
LINUXFS_LOCKS= HOME=$T/home sh "$L" mount "$T/img" > /dev/null 2>&1
case $(last) in *"lock=$T/home/Library/Caches/dev.mavergreen.linuxfs/locks/linuxfs-image-"*) r=0 ;; *) r=1 ;; esac
ok $r "locks live in the user's own cache, not world-writable /tmp"
[ "$(stat -f %Lp "$T/home/Library/Caches/dev.mavergreen.linuxfs/locks" 2>/dev/null)" = 700 ]; ok $? "and that directory is the user's alone (700)"
LINUXFS_LOCKS= HOME=$T/home sh "$L" unmount "$T/img" > /dev/null 2>&1
sh "$L" mount --linux-ids "$T/img" > /dev/null 2>&1
case $(last) in *uid=*|*owner=*) r=1 ;; *) r=0 ;; esac; ok $r "--linux-ids passes no uid=, gid= or owner="
sh "$L" unmount "$T/img" > /dev/null 2>&1

out=$(FAKE_PROBE=ntfs3 FAKE_LABEL=Win FAKE_MODE=dirty sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && echo "$out" | grep -q "read-only" && sh "$L" status | grep -q "ntfs3	ro\$"
ok $? "a dirty NTFS volume mounts read-only, and says so"
case $(last) in *,ro\ *) r=0 ;; *) r=1 ;; esac; ok $r "the retry passes ro"
sh "$L" unmount "$T/img" > /dev/null 2>&1
# spec: tools/fsrules.h fsrules_access -- what the probe says (its fourth field) decides at once, by the root mount program's rule
: > "$T/calls"; : > "$T/accesscalls"
out=$(FAKE_PROBE=ntfs3 FAKE_LABEL=Win FAKE_FLAGS=dirty FAKE_MODE=dirty sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(grep -c . "$T/calls")" = 1 ] && echo "$out" | grep -q "dirty NTFS volume" && case $(last) in *,ro\ *) true ;; *) false ;; esac
ok $? "a volume the probe calls dirty mounts read-only at once: one lklfuse, with ro, and it says why (rc $rc: $(tr '\n' '|' < "$T/calls"))"
grep -qx -- "--access ntfs3  dirty" "$T/accesscalls"; ok $? "the CLI asks linuxfs-probe --access with the probe's type, Fusion role and flags ($(tr '\n' '|' < "$T/accesscalls"))"
sh "$L" unmount "$T/img" > /dev/null 2>&1

# spec: patches/lkl/0025-lklfuse-ntfs-hibercheck.patch -- before an NTFS volume is mounted read-write, lklfuse looks for a Windows session on
#       it (exit 10), read-only and in a process of its own; one that cannot be told is taken as hibernated
hib() { # WANT(rw|ro) WHAT PATTERN ENV...: one mount, after exactly one check
  hw=$1 hwhat=$2 hp=$3; shift 3; : > "$T/calls"; : > "$T/hibercalls"
  out=$(export FAKE_PROBE=ntfs3 FAKE_LABEL=Win "$@"; sh "$L" mount "$T/img" 2>&1); rc=$?
  [ $rc -eq 0 ] && [ "$(grep -c . "$T/hibercalls")" = 1 ] && [ "$(grep -c . "$T/calls")" = 1 ] && sh "$L" status | grep -q "ntfs3	$hw\$" &&
    case $hw,$(last) in ro,*,ro\ *) true ;; ro,*) false ;; rw,*,ro\ *) false ;; *) true ;; esac && { [ -n "$hp" ] || ! echo "$out" | grep -q read-only; } && echo "$out" | grep -q "$hp"
  ok $? "$hwhat (rc $rc: $(echo "$out" | tr '\n' '|'))"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
}
hib rw "NTFS with no Windows session on it mounts read-write, with nothing to say" "" FAKE_HIBER=0
grep -qx -- "-o type=ntfs3,hibercheck $T/img" "$T/hibercalls"; ok $? "the check is lklfuse's, on the image, with no mount point ($(cat "$T/hibercalls"))"
hib ro "a hibernated NTFS volume mounts read-only, and says so in the dirty volume's words" "is a dirty NTFS volume (Windows hibernated or was not shut down); mounting it read-only" FAKE_HIBER=10
hib ro "when the check fails the volume mounts read-only, and says so" "cannot tell whether Windows is hibernated on .*; mounting it read-only" FAKE_HIBER=1
hib ro "with lklfuse's own reason, not its kernel's last line" "can't mount disk: No such device" FAKE_HIBER=1 FAKE_HIBER_LOG="can't mount disk: No such device
[    0.1] reboot: Restarting system"
hib ro "and when it does not answer in time" "cannot tell whether Windows is hibernated on .*; mounting it read-only" FAKE_HIBER=hang LINUXFS_HIBER_WAIT=5
# spec: tools/probe.c ntfs_log -- Windows has not let go of the volume (inuse), or its journal does not tell (badlog): read-only. hiberfil.sys is
#       looked for only to say which disk it is
letgo="Windows did not let go of $T/img (it was unplugged without ejecting, or Windows is hibernated): connect it to Windows and eject it; mounting it read-only"
hib ro "a data disk Windows did not let go of mounts read-only, and says what to do" "$letgo" FAKE_FLAGS=inuse FAKE_HIBER=0
hib ro "and when it is dirty too" "$letgo" FAKE_FLAGS="dirty inuse" FAKE_HIBER=0
hib ro "and when the look for hiberfil.sys fails" "$letgo" FAKE_FLAGS=inuse FAKE_HIBER=1
hib ro "the disk Windows is installed on keeps the hibernated volume's words" "is a dirty NTFS volume (Windows hibernated or was not shut down); mounting it read-only" FAKE_FLAGS=inuse FAKE_HIBER=10
: > "$T/calls"
out=$(FAKE_PROBE=ntfs3 FAKE_FLAGS=badlog sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && echo "$out" | grep -q "cannot tell whether Windows let go of .* (its NTFS journal is damaged or cannot be read); mounting it read-only" && case $(last) in *,ro\ *) true ;; *) false ;; esac
ok $? "a volume whose journal does not tell mounts read-only, and says so (rc $rc: $out)"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
out=$(FAKE_PROBE=ntfs3 FAKE_HIBER=0 sh "$L" mount -o part=2 "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && echo "$out" | grep -q "cannot tell whether Windows let go of" && case $(last) in *,ro,*|*,ro\ *) true ;; *) false ;; esac
ok $? "the probe read no partition's journal, so -o part= mounts NTFS read-only (rc $rc: $out)"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"; : > "$T/hibercalls"
out=$(FAKE_PROBE=ntfs3 FAKE_HIBER=0 sh "$L" mount -o part=0 "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && ! echo "$out" | grep -q read-only && case $(last) in *,ro,*|*,ro\ *) false ;; *,part=0*) true ;; *) false ;; esac && grep -qx -- "-o type=ntfs3,hibercheck $T/img" "$T/hibercalls"
ok $? "part=0 is the whole image, which the probe did read: -o part=0 mounts NTFS read-write (rc $rc: $out: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
# spec: cli/linuxfs hibernated -- a CLI that is stopped while it looks takes its lklfuse with it
# platform: host-agnostic -- 10.9 has python and no python3, Linux (the build container) python3 and no python; with neither these fail
py=$(command -v python3 || command -v python)
for sig in INT TERM HUP; do
  : > "$T/hibercalls"
  FAKE_PROBE=ntfs3 FAKE_HIBER=hang "$py" - "$sig" "$L" "$T/img" <<'EOP' > /dev/null 2>&1 &
import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.execv('/bin/sh', ['sh', sys.argv[2], 'mount', sys.argv[3]])
EOP
  cp=$!; i=0; until [ -s "$T/hibercalls" ] || [ $i -gt 100 ]; do sleep 0.1; i=$((i + 1)); done
  sleep 0.3; hp=$(pgrep -P "$cp" | while read -r k; do ps -o pid=,command= -p "$k"; done | awk '/sleep 30/ { print $1 }')
  kill -"$sig" "$cp"; wait "$cp" 2>/dev/null; rc=$?
  i=0; while [ -n "$hp" ] && kill -0 "$hp" 2>/dev/null && [ $i -lt 20 ]; do sleep 0.1; i=$((i + 1)); done
  [ $rc -gt 128 ] && [ -n "$hp" ] && ! kill -0 "$hp" 2>/dev/null; r=$?; [ -z "$hp" ] || kill "$hp" 2>/dev/null
  ok $r "SIG$sig while it looks ends the CLI and the lklfuse it started (rc $rc, lklfuse ${hp:-not seen})"
done
: > "$T/hibercalls"
FAKE_PROBE=ntfs3 sh "$L" mount --ro "$T/img" > /dev/null 2>&1; sh "$L" unmount "$T/img" > /dev/null 2>&1
FAKE_PROBE=ntfs3 FAKE_FLAGS=dirty sh "$L" mount "$T/img" > /dev/null 2>&1; sh "$L" unmount "$T/img" > /dev/null 2>&1
FAKE_PROBE=ntfs3 FAKE_FLAGS=badlog sh "$L" mount "$T/img" > /dev/null 2>&1; sh "$L" unmount "$T/img" > /dev/null 2>&1
sh "$L" mount "$T/img" > /dev/null 2>&1; sh "$L" unmount "$T/img" > /dev/null 2>&1
[ ! -s "$T/hibercalls" ]; ok $? "nothing is checked for a read-only mount, a dirty volume or another filesystem"
FAKE_PROBE=ntfs3 FAKE_HIBER=10 sh "$L" mount -o opts=force,part=2 "$T/img" > /dev/null 2>&1
grep -qx -- "-o type=ntfs3,hibercheck,part=2 $T/img" "$T/hibercalls" && case $(last) in *,ro,*|*,ro\ *) true ;; *) false ;; esac
ok $? "a user's -o part= is the partition checked, and -o opts=force does not make a hibernated volume read-write, as it does not a dirty one ($(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
out=$(FAKE_PROBE=ntfs3 FAKE_HIBER=1 FAKE_HIBER_LOG="unable to exclusively lock $T/img: Resource temporarily unavailable" sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "already mounted by linuxfs" && [ ! -s "$T/calls" ]; ok $? "an image another lklfuse serves is refused as already mounted, not taken as hibernated (rc $rc: $out)"

# spec: tools/fsrules.h fsrules_access, linux-apfs-rw super.c -- an APFS volume linux-apfs-rw will not write (sealed, dataless snapshots, unknown
#       read-only-compatible features): read-only at once when the probe says rdonly, and by a retry when only the kernel says so
: > "$T/calls"
out=$(FAKE_PROBE=apfs FAKE_LABEL=Seal FAKE_FLAGS="nocase rdonly" FAKE_MODE=apfsro- sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(grep -c . "$T/calls")" = 1 ] && echo "$out" | grep -q "can only read.*read-only" && ! echo "$out" | grep -q experimental &&
  case $(last) in *readwrite*) false ;; *,ro\ *) true ;; *) false ;; esac
ok $? "an APFS volume the probe calls rdonly mounts read-only at once, and says so (rc $rc: $out)"
sh "$L" unmount "$T/img" > /dev/null 2>&1
for m in "writes to sealed volumes are not yet supported" "writes to volumes with dataless snapshots not yet supported" "volume can't be mounted read-write" "container can't be mounted read-write"; do
  : > "$T/calls"
  out=$(FAKE_PROBE=apfs FAKE_LABEL=Seal FAKE_MODE=apfsro- FAKE_APFSRO=$m sh "$L" mount "$T/img" 2>&1); rc=$?
  [ $rc -eq 0 ] && [ "$(grep -c . "$T/calls")" = 2 ] && echo "$out" | grep -q "can only read.*read-only" && sh "$L" status | grep -q "apfs	ro\$" &&
    case $(last) in *readwrite*) false ;; *,ro\ *) true ;; *) false ;; esac
  ok $? "when only the kernel refuses to write it ($m), it is mounted again read-only (rc $rc)"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
done
out=$(FAKE_PROBE=apfs FAKE_LABEL=Seal FAKE_MODE=apfsro- FAKE_APFSRO="bad superblock" sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "cannot mount"; ok $? "any other APFS failure is not retried (rc $rc)"

out=$(FAKE_MODE=locked sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "already mounted by linuxfs" && [ ! -e "$T/Volumes/my data" ]
ok $? "a locked source is refused as already mounted, and the made mount point is removed"
# spec: cli/linuxfs cmd_mount -- an image hdiutil has attached is that disk, which root mounts (served by _linuxfs): mounting the file
#       too would be a second writer, so it is refused before anything runs, by any path to the file, and the disk named
: > "$T/calls"; mkdir -p "$T/other"; ln -sf "$T/img" "$T/other/link.img"
out=$(FAKE_HDIUTIL_IMAGE="$T/img" sh "$L" mount "$T/img" 2>&1); rc=$?
test $rc -eq 1 && echo "$out" | grep -qF "$T/img is already attached as /dev/disk907 (hdiutil)" && test ! -s "$T/calls" && test ! -e "$T/Volumes/my data"
ok $? "an image hdiutil attached is refused, its disk named, no lklfuse run, no mount point made (rc $rc: $out)"
out=$(FAKE_HDIUTIL_IMAGE="$T/img" sh "$L" mount "$T/other/link.img" 2>&1); rc=$?
test $rc -eq 1 && echo "$out" | grep -q "already attached as /dev/disk907" && test ! -s "$T/calls"
ok $? "and so it is by another path to the same file (rc $rc: $out)"
out=$(FAKE_HDIUTIL_IMAGE="$T/img2" sh "$L" mount "$T/img" 2>&1); rc=$?
test $rc -eq 0 && test "$(grep -c . "$T/calls")" = 1; ok $? "an image that is not attached (another is) mounts (rc $rc: $out)"
sh "$L" unmount "$T/img" > /dev/null 2>&1; rm -rf "$T/other"
out=$(FAKE_PROBE=none sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "no filesystem linuxfs knows"; ok $? "an unknown filesystem is refused"
echo "/dev/disk903s2 on /Volumes/win (ntfs, local, read-only)" >> "$T/mtab"
out=$(LINUXFS_DA=1 sh "$L" mount disk903s2 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "mounted by the Mac at /Volumes/win"; ok $? "a device the Mac has mounted is refused"
out=$(LINUXFS_DA=1 sh "$L" mount /dev/disk903s1 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "helper"; ok $? "an unreadable device without the helper is refused, naming the helper"
cat > "$T/bin/open" <<EOF
#!/bin/sh
echo "open \$*" >> "$T/calls"
echo "\${LINUXFS_OPEN_INHERITED:-0}" >> "$T/openenv"
case "\$1:\$2" in --probe:*/rdisk904) [ -z "\${FAKE_OPEN_SLEEP:-}" ] || sleep "\$FAKE_OPEN_SLEEP" ;; esac
if [ "\$1" = --probe ] && [ -n "\${FAKE_FUSION:-}" ]; then
  case "\$2" in
    */rdisk903s1) printf 'apfs\tFused\tfusion-main 00112233445566778899aabbccddeeff\n'; exit 0 ;;
    */rdisk904) { [ "\$FAKE_FUSION" = notier2 ] && [ ! -e "$T/tier2here" ]; } || { printf 'apfs\t\tfusion-tier2 00112233445566778899aabbccddeeff\n'; exit 0; } ;;
  esac
  echo unknown; exit 1
fi
if [ "\$1" = --probe ] && [ -n "\${FAKE_OPEN_EAT:-}" ]; then cat > /dev/null; fi
if [ "\$1" = --probe ]; then t=\${FAKE_PROBE:-ext4}; [ "\$t" != unreadable ] || t=ext4; printf '%s\t%s%s\n' "\$t" "\${FAKE_OPEN_LABEL-helped}" "\${FAKE_FLAGS:+\$(printf '\t\t%s' "\$FAKE_FLAGS")}"; exit 0; fi
if [ "\$1" = --uuid ]; then [ -n "\${FAKE_UUID:-}" ] || { echo "linuxfs-open: \$2: this filesystem has no UUID" >&2; exit 1; }; echo "\$FAKE_UUID"; exit 0; fi
case "\$1" in --noauto-add|--noauto-remove)
  printf '%s\n' "\$*" >> "$T/noauto"
  [ -z "\${FAKE_NOAUTO_NO:-}" ] || { echo "linuxfs-open: \$FAKE_NOAUTO_NO" >&2; exit 1; }
  exit 0 ;;
esac
while :; do case "\$1" in --fuse-chan|--lock) shift 2 ;; --ro) shift ;; *) break ;; esac; done
shift
[ "\$1" != --also ] || shift 2
exec "\$@"
EOF
chmod 755 "$T/bin/open"
out=$(LINUXFS_OPEN="$T/bin/open" LINUXFS_DA=1 sh "$L" mount /dev/disk903s1 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "$T/Volumes/helped" ]; ok $? "a device mounts through the helper's linuxfs-open (got '$out')"
grep -q "^open /dev/rdisk903s1 $T/bin/lklfuse -f -o .* /dev/fd/3 $T/Volumes/helped\$" "$T/calls"
ok $? "lklfuse gets the raw device's descriptor as /dev/fd/3"
grep -q "lock=$T/locks/linuxfs-rdisk903s1.lock" "$T/calls"; ok $? "the lock is named for the raw device"
# spec: cli/linuxfs cmd_mount -- a DiskArbitration mount is named for its disk, as HFS+'s is; the CLI tells its own from the
#       Mac's by the mount's type (one of the six macfuse_<fs>) and mount point, never by the name
c=$(grep "^open /dev/rdisk903s1 " "$T/calls" | tail -n 1)
case $c in *",fsname=/dev/disk903s1,"*) r=0 ;; *) r=1 ;; esac; ok $r "a DiskArbitration mount (LINUXFS_DA=1) is fsname=/dev/disk903s1, the block node (got: $c)"
grep -qF "/dev/disk903s1 on $T/Volumes/helped (macfuse_ext4, " "$T/mtab"; ok $? "so its mount line is /dev/disk903s1 on MP (macfuse_ext4, ...)"
sh "$L" status | grep -q "	/dev/rdisk903s1	$T/Volumes/helped	ext4	rw\$"; ok $? "status lists it (a guard: status reads its records, not the name)"
out=$(LINUXFS_OPEN="$T/bin/open" LINUXFS_DA=1 sh "$L" mount /dev/disk903s1 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "already mounted by linuxfs" && ! echo "$out" | grep -q "mounted by the Mac"
ok $? "mounting it again is refused as linuxfs's own (its lock), not as the Mac's (got $rc: $(echo "$out" | tail -n 1))"
out=$(FAKE_PROBE=unreadable LINUXFS_OPEN="$T/bin/open" sh "$L" list 2>&1)
echo "$out" | grep -q "^/dev/disk903s1	ext4	helped	$T/Volumes/helped\$"; ok $? "list shows it mounted where linuxfs mounted it (got: $(echo "$out" | grep disk903s1 | tr '\t' ' '))"
LINUXFS_OPEN="$T/bin/open" sh "$L" unmount disk903s1 > /dev/null 2>&1; ok $? "unmount by device name"
# spec: cli/linuxfs cmd_unmount -- with no record (a mount made before login, as _linuxfs), unmount by mount point takes only one of the six types
mkdir -p "$T/Volumes/early" "$T/Volumes/hfsvol"
echo "/dev/disk905s1 on $T/Volumes/early (macfuse_xfs, local, nodev, nosuid, synchronous, mounted by _linuxfs)" >> "$T/mtab"
echo "/dev/disk905s2 on $T/Volumes/hfsvol (hfs, local, nodev, nosuid, journaled, noowners)" >> "$T/mtab"
out=$(sh "$L" unmount "$T/Volumes/early" 2>&1); rc=$?
[ $rc -eq 0 ] && ! grep -qF " on $T/Volumes/early (" "$T/mtab"; ok $? "unmount of a macfuse_xfs mount it has no record of goes through diskutil (got $rc: $out)"
out=$(sh "$L" unmount "$T/Volumes/hfsvol" 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "not mounted by linuxfs" && grep -qF " on $T/Volumes/hfsvol (" "$T/mtab"
ok $? "unmount of the Mac's HFS+ volume from a disk is refused, and it stays mounted (got $rc: $out)"
# spec: cli/linuxfs ours_on -- exFAT/FAT image mounts carry no fstypename (plain macfuse); linuxfs names them linuxfs@<image>, and that is what says ours
mkdir -p "$T/Volumes/img" "$T/Volumes/other"
echo "linuxfs@stick.img on $T/Volumes/img (macfuse, local, nodev, nosuid, synchronous, mounted by someone)" >> "$T/mtab"
echo "sshfs@host on $T/Volumes/other (macfuse, nodev, nosuid, synchronous, mounted by me)" >> "$T/mtab"
out=$(sh "$L" unmount "$T/Volumes/img" 2>&1); rc=$?
[ $rc -eq 0 ] && ! grep -qF " on $T/Volumes/img (" "$T/mtab"; ok $? "unmount of linuxfs's own exFAT/FAT image mount (macfuse, linuxfs@) it has no record of goes through (got $rc: $out)"
out=$(sh "$L" unmount "$T/Volumes/other" 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "not mounted by linuxfs" && grep -qF " on $T/Volumes/other (" "$T/mtab"
ok $? "unmount of another product's macFUSE mount is refused, and it stays mounted (got $rc: $out)"
grep -vF " on $T/Volumes/hfsvol (" "$T/mtab" | grep -vF " on $T/Volumes/other (" > "$T/mtab.new"; mv "$T/mtab.new" "$T/mtab"
rmdir "$T/Volumes/hfsvol" "$T/Volumes/early" "$T/Volumes/img" "$T/Volumes/other" 2>/dev/null
# spec: cli/linuxfs --
#       a whole disk being ejected (the agent, P3-2): what linuxfs mounted from its partitions is unmounted
mnt=$(LINUXFS_OPEN="$T/bin/open" LINUXFS_DA=1 sh "$L" mount /dev/disk903s1 2>/dev/null)
LINUXFS_OPEN="$T/bin/open" sh "$L" unmount --force disk903 > /dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && ! grep -qF "on $mnt (" "$T/mtab" && [ "$(sh "$L" status | grep -c "/dev/rdisk903s1")" = 0 ]
ok $? "unmount of a whole disk unmounts its partitions' volumes ($rc)"
sh "$L" unmount --force disk903 > /dev/null 2>&1; [ $? -ne 0 ]; ok $? "and with none mounted it says so, as before"
# spec: cli/linuxfs --
#       an image attached with hdiutil is the same disk as the image file, so both take the image's lock
imglock=image-$(ls -i "$T/img" | awk '{ print $1 }')-$(stat -f %d "$T/img")
: > "$T/calls"
out=$(FAKE_HDIUTIL_IMAGE="$T/img" LINUXFS_OPEN="$T/bin/open" LINUXFS_DA=1 sh "$L" mount /dev/disk907 2>&1)
grep -q "lock=$T/locks/linuxfs-$imglock.lock" "$T/calls"; ok $? "an attached image's device takes the image file's lock"
LINUXFS_OPEN="$T/bin/open" sh "$L" unmount disk907 > /dev/null 2>&1; : > "$T/calls"
out=$(FAKE_HDIUTIL_IMAGE="$T/img" LINUXFS_OPEN="$T/bin/open" LINUXFS_DA=1 sh "$L" mount /dev/disk907s2 2>&1)
grep -q "lock=$T/locks/linuxfs-$imglock-s2.lock" "$T/calls"; ok $? "and its partition, that lock with the partition's number"
LINUXFS_OPEN="$T/bin/open" sh "$L" unmount disk907s2 > /dev/null 2>&1
out=$(LINUXFS_OPEN="$T/bin/open" FAKE_PROBE=ntfs3 FAKE_MODE=dirty LINUXFS_DA=1 sh "$L" mount /dev/disk903s1 2>&1); rc=$?
[ $rc -eq 0 ] && grep -q "^open --ro /dev/rdisk903s1 " "$T/calls"; ok $? "a dirty NTFS device is opened read-only for the retry"
LINUXFS_OPEN="$T/bin/open" sh "$L" unmount /dev/rdisk903s1 > /dev/null 2>&1
out=$(FAKE_PROBE=unreadable LINUXFS_OPEN="$T/bin/open" sh "$L" list 2>&1)
echo "$out" | grep -q "^/dev/disk903s1	ext4	helped	-\$"; ok $? "list asks the helper for a partition it cannot read"
out=$(FAKE_PROBE=ext4 FAKE_LABEL=data sh "$L" list 2>&1)
echo "$out" | grep -q "^/dev/disk904	ext4	data	-\$" && ! echo "$out" | grep -q "^/dev/disk903	"
ok $? "list shows a disk with no partition table (a superfloppy, an attached image), not a partitioned one"
echo "$out" | grep -q "^/dev/disk903s1	ext4	data	-\$" && echo "$out" | grep -q "^/dev/disk903s2	ext4	data	/Volumes/win\$"
ok $? "list probes each partition and shows the Mac's mount (got: $(echo "$out" | tr '\n' '|'))"
out=$(FAKE_PROBE=ntfs3 FAKE_LABEL=data FAKE_FLAGS=dirty sh "$L" list 2>&1)
echo "$out" | grep -q "^/dev/disk903s1	ntfs3	data	-\$"; ok $? "list shows the type and label only, not the probe's flags (got: $(echo "$out" | grep disk903s1 | tr '\t' ' '))"
cat > "$T/bin/defaults" <<EOF
#!/bin/sh
f="$T/defaults.\$2"; touch "\$f"
case \$1 in
  read) if [ \$# -eq 2 ]; then echo "{"; awk -F'\t' '{ k = \$1; if (k ~ /[^A-Za-z0-9]/) k = "\\"" k "\\""; print "    " k " = " \$2 ";" }' "\$f"; echo "}"; exit 0; fi
        v=\$(awk -F'\t' -v k="\$3" '\$1 == k { v = \$2 } END { print v }' "\$f"); [ -n "\$v" ] || exit 1; echo "\$v" ;;
  write) grep -v "^\$3	" "\$f" > "\$f.n"; mv "\$f.n" "\$f"; case \$4 in -bool) v=\$5 ;; *) v=\$4 ;; esac
         case \$v in true|yes|YES|1) v=1 ;; false|no|NO|0) v=0 ;; esac; printf '%s\t%s\n' "\$3" "\$v" >> "\$f" ;;
  delete) grep -v "^\$3	" "\$f" > "\$f.n"; mv "\$f.n" "\$f" ;;
esac
EOF
chmod 755 "$T/bin/defaults"
out=$(sh "$L" prefs)
echo "$out" | grep -q "^ReadOnly	off\$" && echo "$out" | grep -q "^NTFSTakeover	on\$" && echo "$out" | grep -q "^APFSWrite	on\$" && ! echo "$out" | grep -q Automount
ok $? "prefs shows the defaults: ReadOnly off, NTFSTakeover and APFSWrite on, and no Automount (got: $(echo "$out" | tr '\n' '|'))"
# spec: cli/linuxfs -- the global Automount is gone; a volume is kept from mounting by itself with linuxfs ignore (/etc/fstab noauto)
for v in off on; do
  out=$(sh "$L" prefs Automount $v 2>&1); rc=$?
  [ $rc -eq 2 ] && [ "$out" = "linuxfs: Automount is gone: to keep one volume from mounting by itself, use linuxfs ignore" ]
  ok $? "prefs Automount $v exits 2, pointing at linuxfs ignore (got $rc: '$out')"
done
[ "$(sh "$L" prefs Automount 2>&1)" = "linuxfs: Automount is gone: to keep one volume from mounting by itself, use linuxfs ignore" ]; ok $? "so does prefs Automount alone"
! grep -q Automount "$T/defaults.test.linuxfs" 2>/dev/null || false; ok $? "and nothing is written"
sh "$L" prefs NTFSTakeover on && sh "$L" prefs | grep -q "^NTFSTakeover	on\$"; ok $? "prefs KEY on sets it"
sh "$L" prefs Frobs on > /dev/null 2>&1; [ $? -eq 2 ]; ok $? "an unknown preference is misuse"
sh "$L" prefs ReadOnly maybe > /dev/null 2>&1; [ $? -eq 2 ]; ok $? "a value other than on or off is misuse"
LO="$T/bin/open"
: > "$T/dcalls"
out=$(LINUXFS_OPEN=$LO FAKE_PROBE=ext4 sh "$L" automount disk903s1 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/dcalls")" = "diskutil mount disk903s1" ]; ok $? "automount asks diskutil to mount a Linux partition (got '$out')"
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
defaults write test.linuxfs Automount -bool false; defaults write test.linuxfs "Ignore:helped" -bool true; : > "$T/dcalls"
out=$(LINUXFS_OPEN=$LO sh "$L" automount disk903s1 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/dcalls")" = "diskutil mount disk903s1" ]; ok $? "automount reads no stale Automount or Ignore:<LABEL> (the agent's sweep checks /etc/fstab) (got $rc)"
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
defaults delete test.linuxfs Automount; defaults delete test.linuxfs "Ignore:helped"
for t in exfat vfat; do
  LINUXFS_OPEN=$LO FAKE_PROBE=$t sh "$L" automount disk903s1 > /dev/null 2>&1; [ $? -eq 3 ]; ok $? "automount leaves $t to the Mac"
done
sh "$L" prefs NTFSTakeover off
LINUXFS_OPEN=$LO FAKE_PROBE=ntfs3 sh "$L" automount disk903s1 > /dev/null 2>&1; [ $? -eq 3 ]; ok $? "automount leaves NTFS to the Mac unless NTFSTakeover is on"
sh "$L" prefs NTFSTakeover on
out=$(LINUXFS_OPEN=$LO FAKE_PROBE=ntfs3 sh "$L" automount disk903s1 2>&1); ok $? "with NTFSTakeover on, automount takes NTFS ($out)"
LINUXFS_OPEN=$LO sh "$L" automount "$T/img" > /dev/null 2>&1; [ $? -eq 2 ]; ok $? "automount takes only a disk"
LINUXFS_OPEN=$LO LINUXFS_DA=1 sh "$L" mount disk903s1 > /dev/null 2>&1
FAKE_BUSY=1 LINUXFS_OPEN=$LO sh "$L" unmount --force disk903s1 > /dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && grep -q "^umount -f $T/Volumes/helped\$" "$T/calls" && ! grep -q "^diskutil unmount force" "$T/calls" && [ ! -e "$T/Volumes/helped" ]
ok $? "unmount --force unmounts a busy volume (a yanked disk) with umount -f, not through DiskArbitration (P3-3)"
sh "$L" unmount --force disk903s1 > /dev/null 2>&1; [ $? -eq 1 ]; ok $? "unmount --force of what is not mounted fails"
sh "$L" prefs APFSWrite off
out=$(FAKE_PROBE=apfs FAKE_LABEL="Time Machine" sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "$T/Volumes/Time Machine" ]; ok $? "APFS mounts at /Volumes/<volume name> (got '$out')"
case $(last) in *type=apfs*,ro\ *) r=0 ;; *) r=1 ;; esac; ok $r "with APFSWrite off, APFS is mounted read-only, unasked"
sh "$L" status | grep -q "apfs	ro\$"; ok $? "and status says ro"
sh "$L" unmount "$T/img" > /dev/null 2>&1
# spec: cli/linuxfs --
#       APFS writing: linux-apfs-rw's experimental write support, unless the user turns it off (APFSWrite)
sh "$L" prefs | grep -q "^APFSWrite	off\$"; ok $? "APFSWrite is a preference, which the user can turn off"
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
defaults write test.linuxfs APFSWrite False
sh "$L" prefs | grep -q "^APFSWrite	off\$"; ok $? "APFSWrite as the string False is off, as root reads it (any case)"
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
defaults delete test.linuxfs APFSWrite
out=$(FAKE_PROBE=apfs FAKE_LABEL="Time Machine" sh "$L" mount "$T/img" 2> "$T/apfs.err"); rc=$?
case $(last) in *type=apfs*,ro\ *) r=1 ;; *opts=readwrite*) r=0 ;; *) r=1 ;; esac; ok $r "with APFSWrite unset (on by default), APFS mounts read-write through the driver's readwrite (got: $(last))"
grep -qi "experimental" "$T/apfs.err"; ok $? "and the mount warns that APFS writing is experimental"
sh "$L" status | grep -q "apfs	rw\$"; ok $? "status says rw"
sh "$L" unmount "$T/img" > /dev/null 2>&1
FAKE_PROBE=apfs sh "$L" mount --ro "$T/img" > /dev/null 2>&1
case $(last) in *opts=readwrite*) r=1 ;; *,ro\ *) r=0 ;; *) r=1 ;; esac; ok $r "--ro still mounts APFS read-only, without readwrite"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
out=$(printf 's3cret\n' | FAKE_PROBE=apfs FAKE_FLAGS=encrypted FAKE_ENCRYPTED=s3cret sh "$L" mount "$T/img" --password-stdin 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(grep -c . "$T/calls")" = 1 ] && ! grep -q readwrite "$T/calls" && echo "$out" | grep -q "encrypted APFS volume, which linuxfs mounts read-only" && ! echo "$out" | grep -qi experimental
ok $? "with APFSWrite on, a volume the probe calls encrypted mounts read-only at once, saying why (rc $rc: $(tr '\n' '|' < "$T/calls"))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
sh "$L" prefs APFSWrite off
LINUXFS_DA=1 LINUXFS_OPEN=$LO FAKE_PROBE=apfs sh "$L" mount disk903s1 > /dev/null 2>&1; ok $? "a device mount takes APFS"
grep "^open " "$T/calls" | grep -v -- "--probe" | tail -n 1 | grep -q "^open --ro /dev/rdisk903s1 "; ok $? "and asks the helper for a read-only descriptor"
LINUXFS_OPEN=$LO sh "$L" unmount disk903s1 > /dev/null 2>&1
# spec: cli/linuxfs cmd_mount -- an APFS volume the probe calls nocase (case-insensitive as a whole) gets lklfuse's nocase, so
#       macFUSE reports it case-insensitive; every other volume reports case-sensitive, so it never gets it
: > "$T/calls"
FAKE_PROBE=apfs FAKE_FLAGS=nocase sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
c=$(last); case $c in *" -o type=apfs,"*,nocase,*|*" -o type=apfs,"*,nocase" "*) r=0 ;; *) r=1 ;; esac
test $rc -eq 0; ok $(( $? | r )) "nocase_image: APFS the probe calls nocase: lklfuse gets -o ...,nocase (rc $rc: $c)"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
FAKE_PROBE=apfs FAKE_FLAGS="encrypted nocase" FAKE_ENCRYPTED=s3cret sh "$L" mount "$T/img" --password-stdin > /dev/null 2>&1 <<PW
s3cret
PW
rc=$?; c=$(last); case $c in *" -o type=apfs,"*,nocase,*|*" -o type=apfs,"*,nocase" "*) r=0 ;; *) r=1 ;; esac
test $rc -eq 0; ok $(( $? | r )) "nocase_beside_encrypted: nocase is a word among the flags (rc $rc: $c)"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
FAKE_PROBE=apfs sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
c=$(last); case $c in *nocase*) r=1 ;; *) r=0 ;; esac
test $rc -eq 0 && test -n "$c"; ok $(( $? | r )) "nocase_not_cs_apfs: a case-sensitive APFS volume (no nocase from the probe) gets no nocase (rc $rc: $c)"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
c=$(last); case $c in *nocase*) r=1 ;; *) r=0 ;; esac
test $rc -eq 0 && test -n "$c"; ok $(( $? | r )) "nocase_not_ext4: ext4 never gets nocase (rc $rc: $c)"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
LINUXFS_DA=1 LINUXFS_OPEN=$LO FAKE_PROBE=apfs FAKE_FLAGS=nocase sh "$L" mount disk903s1 > /dev/null 2>&1; rc=$?
c=$(grep "^open " "$T/calls" | grep -v -- "--probe" | tail -n 1); case $c in *" -o type=apfs,"*,nocase,*|*" -o type=apfs,"*,nocase" "*) r=0 ;; *) r=1 ;; esac
test $rc -eq 0; ok $(( $? | r )) "nocase_device: a device the helper's probe calls nocase: lklfuse gets nocase through the opener (rc $rc: $c)"
LINUXFS_OPEN=$LO sh "$L" unmount disk903s1 > /dev/null 2>&1
# spec: cli/linuxfs --
#       APFS Fusion: one container on two devices, mounted read-only from both
: > "$T/ssd.img"; : > "$T/hdd.img"
out=$(FAKE_FUSION=1 sh "$L" mount "$T/ssd.img" --tier2 "$T/hdd.img" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "$T/Volumes/Fused" ]; ok $? "a Fusion image mounts with --tier2 naming its second device (got '$out')"
case $(last) in *type=apfs*",tier2file=$T/hdd.img"*",ro "*|*type=apfs*",ro"*",tier2file=$T/hdd.img "*) r=0 ;; *) r=1 ;; esac; ok $r "lklfuse gets tier2file= and ro (got: $(last))"
sh "$L" unmount "$T/ssd.img" > /dev/null 2>&1
out=$(FAKE_FUSION=1 sh "$L" mount "$T/ssd.img" 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$out" | grep -q -- "--tier2"; ok $? "a Fusion image without its second device is refused, saying how (got '$out')"
out=$(FAKE_FUSION=1 sh "$L" mount "$T/hdd.img" 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$out" | grep -q "second device of an APFS Fusion container"; ok $? "the second device alone is refused, saying what it is"
: > "$T/calls"
out=$(FAKE_FUSION=1 LINUXFS_OPEN="$T/bin/open" LINUXFS_DA=1 sh "$L" mount /dev/disk903s1 2>&1); rc=$?
grep "^open " "$T/calls" | grep -v -- --probe | grep -q "^open --ro /dev/rdisk903s1 --also /dev/rdisk904 $T/bin/lklfuse -f -o .*tier2file=/dev/fd/4.* /dev/fd/3 "
ok $? "a Fusion disk finds its second device among the attached disks, and the helper opens both (got '$out')"
LINUXFS_OPEN="$T/bin/open" sh "$L" unmount disk903s1 > /dev/null 2>&1; : > "$T/calls"
: > "$T/dcalls"
FAKE_FUSION=1 LINUXFS_OPEN="$T/bin/open" sh "$L" automount disk904 > /dev/null 2>&1
[ "$(cat "$T/dcalls")" = "diskutil mount disk903s1" ]; ok $? "automount of the second device mounts the container from its main device"
LINUXFS_OPEN="$T/bin/open" sh "$L" unmount disk903s1 > /dev/null 2>&1
FAKE_FUSION=notier2 LINUXFS_OPEN="$T/bin/open" sh "$L" automount disk903s1 > /dev/null 2>&1; [ $? -eq 3 ]; ok $? "automount of a main device whose second is not attached yet waits (exit 3)"
# spec: cli/linuxfs --
#       encrypted APFS: the password comes from the terminal or stdin, reaches lklfuse on a descriptor, never argv
: > "$T/enc.img"; : > "$T/calls"
out=$(FAKE_PROBE=apfs FAKE_ENCRYPTED=s3cret sh "$L" mount "$T/enc.img" < /dev/null 2>&1); rc=$?
[ $rc -eq 4 ] && echo "$out" | grep -q -- "--password-stdin"; ok $? "an encrypted volume with no terminal to ask at exits 4, saying how to give the password (got $rc: '$out')"
echo "$out" | grep -q "(hint: test)\$"; ok $? "and the first exit 4 carries the volume's hint, as the wrong-password message does ('$out')"
out=$(printf 's3cret\n' | FAKE_PROBE=apfs FAKE_ENCRYPTED=s3cret sh "$L" mount "$T/enc.img" --password-stdin 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/pwgot")" = s3cret ] && last | grep -q 'passfd=5'; ok $? "--password-stdin: the password reaches lklfuse on fd 5 (got $rc: '$out')"
! grep -q s3cret "$T/calls" || false; ok $? "and is on no command line"
sh "$L" unmount "$T/enc.img" > /dev/null 2>&1
out=$(printf 'nope\n' | FAKE_PROBE=apfs FAKE_ENCRYPTED=s3cret sh "$L" mount "$T/enc.img" --password-stdin 2>&1); rc=$?
[ $rc -eq 4 ] && echo "$out" | grep -q "wrong password" && echo "$out" | grep -q "hint: test"; ok $? "a wrong password exits 4 with the volume's hint (got $rc: '$out')"
sh "$L" prefs APFSWrite on > /dev/null
out=$(printf 's3cret\n' | FAKE_PROBE=apfs FAKE_ENCRYPTED=s3cret sh "$L" mount "$T/enc.img" --password-stdin 2>&1); rc=$?
case $(last) in *opts=readwrite*) r=1 ;; *,ro" "*|*,ro,*) r=$rc ;; *) r=1 ;; esac
[ $r -eq 0 ] && echo "$out" | grep -q "read-only"; ok $? "with APFSWrite on, an encrypted volume mounts read-only, saying so (got $rc: '$out'; $(last))"
sh "$L" unmount "$T/enc.img" > /dev/null 2>&1; sh "$L" prefs APFSWrite off > /dev/null
out=$(echo x | FAKE_PROBE=ext4 sh "$L" mount "$T/enc.img" --password-stdin 2>&1); rc=$?
[ $rc -eq 2 ] || { [ $rc -eq 1 ] && echo "$out" | grep -q "encrypted APFS"; }; ok $? "--password-stdin on a volume that is not APFS is refused (got $rc: '$out')"
sh "$L" unmount "$T/enc.img" > /dev/null 2>&1
mkdir -p "$T/dam"
LINUXFS_DA=1 FAKE_PROBE=apfs FAKE_ENCRYPTED=s3cret LINUXFS_OPEN="$T/bin/open" sh "$L" da-mount /dev/disk902s1 "$T/dam" < /dev/null > /dev/null 2>&1; [ $? -eq 4 ]; ok $? "da-mount of an encrypted volume exits 4, for the bundle's mount program to ask"
# spec: tools/fs.c run_cli -- the mount program passes --password-stdin to da-mount, in any order with --ro
for order in "--password-stdin" "--ro --password-stdin" "--password-stdin --ro"; do
  rm -f "$T/pwgot"
  out=$(printf 's3cret\n' | LINUXFS_DA=1 FAKE_PROBE=apfs FAKE_ENCRYPTED=s3cret LINUXFS_OPEN="$T/bin/open" sh "$L" da-mount $order /dev/disk902s1 "$T/dam" 2>&1); rc=$?
  [ $rc -eq 0 ] && [ "$(cat "$T/pwgot" 2>/dev/null)" = s3cret ]; ok $? "da-mount $order mounts an encrypted volume with the password from stdin (got $rc: '$out')"
  sh "$L" unmount "$T/dam" > /dev/null 2>&1; sh "$L" unmount disk902s1 > /dev/null 2>&1
done
# spec: cli/linuxfs cmd_da_mount -- the password is read before any helper can inherit and drain stdin
rm -f "$T/pwgot"
out=$(printf 's3cret\n' | LINUXFS_DA=1 FAKE_OPEN_EAT=1 FAKE_PROBE=apfs FAKE_ENCRYPTED=s3cret LINUXFS_OPEN="$T/bin/open" sh "$L" da-mount --password-stdin /dev/disk902s1 "$T/dam" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/pwgot" 2>/dev/null)" = s3cret ]; ok $? "a probe that reads stdin does not eat the da-mount password (got $rc: '$out')"
sh "$L" unmount "$T/dam" > /dev/null 2>&1; sh "$L" unmount disk902s1 > /dev/null 2>&1
out=$(printf 'nope\n' | LINUXFS_DA=1 FAKE_PROBE=apfs FAKE_ENCRYPTED=s3cret LINUXFS_OPEN="$T/bin/open" sh "$L" da-mount --password-stdin /dev/disk902s1 "$T/dam" 2>&1); rc=$?
[ $rc -eq 4 ] && echo "$out" | grep -q "wrong password"; ok $? "da-mount --password-stdin with a wrong password exits 4 (got $rc: '$out')"
# spec: cli/linuxfs --
#       after a reboot, or an upgrade, a record's pid may belong to some other process; its mount is not in the table
sleep 60 & sp=$!
printf '%s\t%s\t%s\t%s\n' "$T/gone.img" "$T/Volumes/gone" ext4 rw > "$T/state/$sp"
! sh "$L" status | grep -q gone || false; ok $? "a record of no mount in the table is not listed, whatever its pid is"
[ ! -e "$T/state/$sp" ]; ok $? "and is forgotten"
kill $sp; wait $sp 2>/dev/null
# spec: cli/linuxfs --
#       a disk pulled out: lklfuse takes its mount down and exits, and its record goes stale; the empty folder linuxfs made
#       for it in /Volumes goes with the record, not a folder the user named, and not one with anything in it
sleep 60 & sp=$!; sleep 60 & sp2=$!; sleep 60 & sp3=$!
mkdir -p "$T/Volumes/pulled" "$T/mine" "$T/Volumes/full" && touch "$T/Volumes/full/keep"
printf '%s\t%s\t%s\t%s\n' /dev/rdisk907s1 "$T/Volumes/pulled" ext4 rw > "$T/state/$sp"
printf '%s\t%s\t%s\t%s\n' /dev/rdisk908s1 "$T/mine" ext4 rw > "$T/state/$sp2"
printf '%s\t%s\t%s\t%s\n' /dev/rdisk909s1 "$T/Volumes/full" ext4 rw > "$T/state/$sp3"
kill $sp $sp2 $sp3; wait $sp $sp2 $sp3 2>/dev/null
sh "$L" status > /dev/null
[ ! -e "$T/Volumes/pulled" ]; ok $? "a stale record's empty folder in /Volumes is removed with it (a pulled disk)"
[ -d "$T/mine" ] && [ -f "$T/Volumes/full/keep" ]; ok $? "but not a mount point the user chose, nor a folder with something in it"
rmdir "$T/mine"; rm -rf "$T/Volumes/full"
# spec: cli/linuxfs records -- a record goes only when the mount table, which was read, has no such mount: not when a program could not run
mkdir -p "$T/fail"; printf '#!/bin/sh\necho "fork: Resource temporarily unavailable" >&2; exit 1\n' > "$T/fail/ps"; chmod 755 "$T/fail/ps"
printf '#!/bin/sh\n[ "$1" != --mounts ] || exit ${FAKE_MOUNTS_RC:-2}\nexec "%s" "$@"\n' "$T/bin/probe" > "$T/fail/probe"; chmod 755 "$T/fail/probe"
a1=$(sh "$L" mount "$T/img" 2>/dev/null); rn=$(ls "$T/state"); before=$(cat "$T/state/$rn")
PATH="$T/fail:$PATH" sh "$L" status 2>/dev/null | grep -qF "	$T/img	$a1	"; r=$?; [ $r = 0 ] && [ "$(cat "$T/state/$rn" 2>&1)" = "$before" ]; ok $? "a ps that fails costs no record: status still lists the mount"
for rc in 2 126 127; do FAKE_MOUNTS_RC=$rc LINUXFS_PROBE="$T/fail/probe" sh "$L" status > /dev/null 2>&1; [ "$(cat "$T/state/$rn" 2>&1)" = "$before" ]; ok $? "nor does a mount table that cannot be read (status $rc)"; done
out=$(FAKE_MOUNTS_RC=2 LINUXFS_PROBE="$T/fail/probe" sh "$L" unmount "$T/img" 2>&1); rc=$?; [ $rc -ne 0 ] && [ -e "$T/state/$rn" ] && grep -qF " on $a1 (" "$T/mtab"; ok $? "and unmount then unmounts nothing (rc $rc: $out)"
pkill -f "$T/bin/lklfuse"; rmdir "$T/locks"/*.held; mv "$T/state/$rn" "$T/state/999999"; sh "$L" status | grep -qF "	$T/img	$a1	"; ok $? "a mount whose lklfuse is gone keeps its record while it is in the table"
out=$(PATH="$T/fail:$PATH" sh "$L" unmount "$T/img" 2>&1); rc=$?; [ $rc -eq 0 ] && ! grep -qF " on $a1 (" "$T/mtab" && [ -z "$(ls -A "$T/state")" ] && [ ! -e "$a1" ]; ok $? "and unmounts by its image, with no ps either; record and folder go (rc $rc: $out)"
# spec: cli/linuxfs unmount_id -- a lklfuse still writing when its mount is gone: unmount returns when it has ended, whether or not ps says when it started
for when in mount unmount neither; do
  case $when in mount) P=$T/fail:$PATH; Q=$PATH ;; unmount) P=$PATH; Q=$T/fail:$PATH ;; *) P=$PATH; Q=$PATH ;; esac
  PATH="$P" FAKE_LINGER=2 sh "$L" mount "$T/img" > /dev/null 2>&1; rn=$(ls "$T/state")
  out=$(PATH="$Q" sh "$L" unmount "$T/img" 2>&1); rc=$?; [ $rc -eq 0 ] && [ -n "$rn" ] && ! kill -0 "$rn" 2>/dev/null; r=$?
  sh "$L" mount "$T/img" > "$T/fail/out" 2>&1 && [ $r = 0 ]; ok $? "ps fails at $when: unmount waits for the lklfuse to end, and the image mounts again at once (rc $rc: $out$(cat "$T/fail/out"))"
  sh "$L" unmount "$T/img" > /dev/null 2>&1; i=0; while pgrep -f "$T/bin/lklfuse" > /dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
done
# spec: cli/linuxfs unmount_id -- the table's name for a mount leads to another volume, mounted there since: nothing is unmounted, and the record stays
a1=$(sh "$L" mount "$T/img" 2>/dev/null); rn=$(ls "$T/state"); echo "/dev/disk999s1 on $a1 (hfs, local, nodev, nosuid, mounted by root)" >> "$T/mtab"; : > "$T/calls"; : > "$T/ucalls"
for f in "" --force; do
  out=$(sh "$L" unmount $f "$T/img" 2>&1); rc=$?
  [ $rc -eq 1 ] && [ ! -s "$T/calls" ] && [ ! -s "$T/ucalls" ] && [ -e "$T/state/$rn" ] && case $out in *"/dev/disk999s1"*) true ;; *) false ;; esac; ok $? "covered: unmount $f IMAGE asks nobody to unmount, and names the volume in the way (rc $rc: $out)"
  out=$(sh "$L" unmount $f "$a1" 2>&1); rc=$?; [ $rc -eq 1 ] && [ ! -s "$T/calls" ] && [ ! -s "$T/ucalls" ]; ok $? "covered: nor does unmount $f MOUNTPOINT, where the Mac's volume is on top (rc $rc: $out)"
done
grep -v '^/dev/disk999s1 ' "$T/mtab" > "$T/mtab.new"; mv "$T/mtab.new" "$T/mtab"
# spec: cli/linuxfs unmount_id -- diskutil says it unmounted, and the mount is still in the table
mkdir -p "$T/liar"; printf '#!/bin/sh\nexit 0\n' > "$T/liar/diskutil"; chmod 755 "$T/liar/diskutil"
out=$(PATH="$T/liar:$PATH" sh "$L" unmount "$T/img" 2>&1); rc=$?; [ $rc -eq 1 ] && [ -e "$T/state/$rn" ] && case $out in *"still mounted"*"another volume"*) true ;; *) false ;; esac; ok $? "a mount still in the table after diskutil's success is an error, and keeps its record (rc $rc: $out)"
# spec: cli/linuxfs no_answer -- (tests/mount-names.sh stops a real lklfuse)
# platform: MEASURED on 10.9 -- over 2 s an idle lklfuse used at most 0.02 s of CPU, one writing 1.2 s, a stopped one none
mkdir -p "$T/busy"; realps=$(command -v ps); cat > "$T/busy/ps" <<EOF
#!/bin/sh
case "\$*" in *state=*) ;; *) exec "$realps" "\$@" ;; esac
echo x >> "$T/busy/n"; k=\$(grep -c x "$T/busy/n")
case \${FAKE_WORK:-idle} in cpu) echo "S 0:0\$((k / 10)).\$((k % 10))0" ;; disk) echo "U 0:01.00" ;; idle) echo "S 0:01.0\$((k % 2))" ;; esac
EOF
chmod 755 "$T/busy/ps"
for t in "$a1" "$T/img"; do for f in "" --force; do
  : > "$T/calls"; : > "$T/ucalls"; out=$(PATH="$T/busy:$PATH" FAKE_SILENT=$a1 sh "$L" unmount $f "$t" 2>&1); rc=$?
  [ $rc -eq 1 ] && [ ! -s "$T/calls" ] && [ ! -s "$T/ucalls" ] && [ -e "$T/state/$rn" ] && case $out in *kill*) false ;; *"does not answer"*"Try again shortly"*"Only if the disk is gone"*"process $rn;"*"loses"*) true ;; *) false ;; esac; ok $? "a volume that does not answer: unmount $f ${t##*/} says to try again, then what to do if its disk is gone, with no command to paste (rc $rc: $out)"
done; done
for w in cpu disk; do
  : > "$T/busy/n"; : > "$T/ucalls"; out=$(PATH="$T/busy:$PATH" FAKE_WORK=$w FAKE_SILENT=$a1 sh "$L" unmount "$T/img" 2>&1); rc=$?
  [ $rc -eq 1 ] && [ ! -s "$T/ucalls" ] && [ -e "$T/state/$rn" ] && case $out in *kill*|*gone*) false ;; *"still working"*"Try again shortly"*) true ;; *) false ;; esac; ok $? "silent, but its lklfuse is at work ($w): called busy, not gone (rc $rc: $out)"
done
: > "$T/busy/n"; out=$(PATH="$T/busy:$PATH" FAKE_WORK=disk FAKE_SILENT=$a1 FAKE_SILENT_FOR=30 sh "$L" unmount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && ! grep -qF " on $a1 (" "$T/mtab"; ok $? "a slow disk at work, which answers after 30 s: unmount waits for it, and unmounts (rc $rc: $out)"
[ $rc -eq 0 ] || sh "$L" unmount "$T/img" > /dev/null 2>&1; a1=$(sh "$L" mount "$T/img" 2>/dev/null); rn=$(ls "$T/state")
out=$(FAKE_SILENT=$a1 PATH="$T/fail:$PATH" sh "$L" unmount "$T/img" 2>&1); case $out in *"process $rn"*) r=1 ;; *"does not answer"*) r=0 ;; *) r=1 ;; esac; ok $r "no lklfuse is named when ps does not confirm it ($out)"
out=$(FAKE_SILENT=$T/img2 sh "$L" mount "$T/img2" 2>&1); rc=$?; [ $rc -eq 1 ] && case $out in *"does not answer"*) true ;; *) false ;; esac; ok $? "mount of an image on a volume that does not answer says so (rc $rc: $out)"
out=$(FAKE_SILENT=$T/Volumes sh "$L" mount "$T/img2" "$T/Volumes" 2>&1); rc=$?; [ $rc -eq 1 ] && case $out in *"does not answer"*) true ;; *) false ;; esac; ok $? "and on a mount point that does not (rc $rc: $out)"
sh "$L" unmount "$T/img" > /dev/null 2>&1; ! grep -qF " on $a1 (" "$T/mtab"; ok $? "answering again, it unmounts"
# spec: cli/linuxfs free_mountpoint -- a lookup that cannot run (no process to be had) ends the mount, stopped or not, and nothing is left asking
printf '#!/bin/sh\n[ "$1" != --mount-at ] || [ -e "%s" ] || { echo x >> "%s"; exit ${FAKE_AT:-2}; }\nexec "%s" "$@"\n' "$T/fail/enough" "$T/fail/asked" "$T/bin/probe" > "$T/fail/probe2"; chmod 755 "$T/fail/probe2"
asks() { grep -c x "$T/fail/asked"; }
for how in "2 label" "2 folder" "0 label"; do
  : > "$T/calls"; : > "$T/fail/asked"; set -- "$T/img"; case $how in *folder) set -- "$T/img" "$T/Volumes" ;; esac
  FAKE_AT=${how% *} LINUXFS_PROBE="$T/fail/probe2" sh "$L" mount "$@" > "$T/fail/out" 2>&1 & cp=$!
  i=0; while kill -0 $cp 2>/dev/null && [ $i -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
  rc=; ! kill $cp 2>/dev/null || rc=running; wait $cp 2>/dev/null; rc=${rc:-$?}; sleep 0.5; a=$(asks); sleep 1; b=$(asks)
  [ "$rc" != running ] && [ "$a" = "$b" ] && [ ! -s "$T/calls" ] && grep -q "^linuxfs: " "$T/fail/out"; ok $? "every mount lookup says $how: mount ends and says why, with nothing left asking (rc $rc, asked $a then $b times: $(cat "$T/fail/out"))"
done
: > "$T/fail/enough"; [ -z "$(ls "$T/state")" ]; ok $? "and there is no record"
# spec: tools/probe.c print_name, cli/linuxfs records -- a line cannot say a tab or a newline
for c in '\t' '\n' '\033'; do
  odd=$(printf "$T/od${c}d."); odd=${odd%.}; mkdir "$odd"; cp "$T/img" "$odd.img"; : > "$T/calls"
  out=$(sh "$L" mount "$T/img" "$odd" 2>&1); rc=$?; [ $rc -eq 1 ] && [ ! -s "$T/calls" ] && case $out in *"control character"*) true ;; *) false ;; esac; ok $? "a mount point with $c in its name is refused before anything mounts (rc $rc)"
  out=$(sh "$L" mount "$odd.img" 2>&1); rc=$?; [ $rc -eq 1 ] && [ ! -s "$T/calls" ] && case $out in *"control character"*) true ;; *) false ;; esac; ok $? "so is an image (rc $rc)"
  in=$(printf "$T/in${c}."); in=${in%.}; mkdir "$in"; cp "$T/img" "$in/i.img"; out=$(cd "$in" && sh "$L" mount i.img 2>&1); rc=$?; [ $rc -eq 1 ] && [ ! -s "$T/calls" ] && case $out in *"control character"*) true ;; *) false ;; esac; ok $? "and one given by its name alone, in such a folder (rc $rc: $out)"
  rmdir "$odd"; rm -f "$odd.img"
done
# spec: cli/linuxfs holders -- a volume whose name begins with this one's is another
a1=$(FAKE_LABEL=one sh "$L" mount "$T/img" 2>/dev/null); a2=$(FAKE_LABEL='one 1' sh "$L" mount "$T/img2" 2>/dev/null)
out=$(FAKE_BUSY=1 sh "$L" unmount "$a1" 2>&1); rc=$?; [ $rc -eq 1 ] && case $out in *Finder*) false ;; *busy*) true ;; *) false ;; esac; ok $? "busy: a program on 'one 1' is not named for 'one' (rc $rc: $out)"
sh "$L" unmount "$a1" > /dev/null 2>&1; sh "$L" unmount "$a2" > /dev/null 2>&1; ! grep -qF " on $a1 (" "$T/mtab" && ! grep -qF " on $a2 (" "$T/mtab"; ok $? "both unmount"
# spec: cli/linuxfs --
#       a device mounts through DiskArbitration (diskutil mount); the bundle's mount program calls back as da-mount
DU=$T/dcalls; : > "$DU"
out=$(sh "$L" mount /dev/disk905 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = /Volumes/Fresh ] && [ "$(cat "$DU")" = "diskutil mount disk905" ]; ok $? "mount DEVICE runs diskutil mount and prints the mount point (got '$out')"
: > "$DU"; sh "$L" mount --ro /dev/disk905 > /dev/null 2>&1
[ "$(cat "$DU")" = "diskutil mount readOnly disk905" ]; ok $? "mount --ro DEVICE runs diskutil mount readOnly"
for a in "-o x" --linux-ids "--tier2 $T/img" "$T/Volumes"; do
  : > "$DU"; out=$(sh "$L" mount /dev/disk905 $a 2>&1); rc=$?
  [ $rc -eq 2 ] && [ ! -s "$DU" ] && echo "$out" | grep -q "for a device, use linuxfs prefs; these options are for image files"; ok $? "mount DEVICE $a is misuse (exit 2)"
done
out=$(sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 0 ] && last | grep -q "$T/img "; ok $? "an image still mounts directly with lklfuse"
sh "$L" unmount "$T/img" > /dev/null 2>&1
out=$(FAKE_DISKUTIL=already sh "$L" mount /dev/disk905 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$out" | grep -q "already mounted"; ok $? "diskutil's 'already mounted' is passed through with a failure (got $rc: '$out')"
: > "$DU"; rm -f "$T/agent.pw"
out=$(printf 's3cret\n' | sh "$L" mount --password-stdin /dev/disk905 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(cat "$DU")" = "agent --offer disk905
diskutil mount disk905" ] && [ "$(cat "$T/agent.pw")" = s3cret ]; ok $? "--password-stdin offers the password to the agent, then mounts (got $rc)"
: > "$DU"
out=$(printf 's3cret\n' | FAKE_AGENT_RC=1 sh "$L" mount --password-stdin /dev/disk905 2>&1); rc=$?
[ $rc -eq 4 ] && echo "$out" | grep -q "no one is logged in at the console to unlock /dev/disk905" && ! grep -q diskutil "$DU"; ok $? "with no agent answering, --password-stdin exits 4 and diskutil never runs (got $rc: '$out')"
LINUXFS_OPEN=$LO sh "$L" da-mount /dev/disk903s1 "$T/dam" > /dev/null 2>&1; [ $? -eq 2 ]; ok $? "da-mount without LINUXFS_DA is misuse (exit 2)"
DA() { LINUXFS_DA=1 LINUXFS_OPEN=$LO sh "$L" da-mount "$@"; }
# spec: cli/linuxfs cmd_da_mount -- DiskArbitration runs the mount program alike for a plug-in and for diskutil mount, so
#       da-mount reads no Automount or Ignore:<LABEL>: /etc/fstab's noauto has kept the plug-in from ever calling it
for d in test.linuxfs test.machine; do
  # platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
  defaults write $d Automount -bool false; defaults write $d "Ignore:helped" -bool true
  DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1; ok $? "da-mount mounts with a stale Automount=false and Ignore:helped in $d"
  # platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
  sh "$L" unmount disk903s1 > /dev/null 2>&1; defaults delete $d Automount; defaults delete $d "Ignore:helped"
done
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
defaults write test.machine ReadOnly -bool true
DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1
case $(last) in *,ro\ *) r=0 ;; *) r=1 ;; esac; ok $r "ReadOnly set in the machine domain only mounts read-only"
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
sh "$L" unmount disk903s1 > /dev/null 2>&1; defaults delete test.machine ReadOnly
DA --ro /dev/disk903s1 "$T/dam" > /dev/null 2>&1
case $(last) in *,ro\ *) r=0 ;; *) r=1 ;; esac; ok $r "da-mount --ro mounts read-only"
sh "$L" unmount disk903s1 > /dev/null 2>&1
DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1
case $(last) in *,ro\ *|*,ro) r=1 ;; *) r=0 ;; esac; ok $r "and without either it is read-write"
sh "$L" unmount disk903s1 > /dev/null 2>&1
(FAKE_FUSION=1; export FAKE_FUSION; DA /dev/disk904 "$T/dam" > /dev/null 2>&1); [ $? -eq 3 ]; ok $? "da-mount of a Fusion tier2 device exits 3"
rm -f "$T/tier2here"; (sleep 1; touch "$T/tier2here") &
(FAKE_FUSION=notier2; export FAKE_FUSION; DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); ok $? "a Fusion main device waits for its partner, then mounts"
wait; sh "$L" unmount disk903s1 > /dev/null 2>&1; rm -f "$T/tier2here"
(FAKE_FUSION=notier2 LINUXFS_FUSION_WAIT=5; export FAKE_FUSION LINUXFS_FUSION_WAIT; DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); [ $? -eq 3 ]; ok $? "and without its partner it exits 3 after the wait"
LINUXFS_ALL_USERS=1 LINUXFS_DA=1 LINUXFS_OPEN=$LO sh "$L" da-mount /dev/disk903s1 "$T/dam" > /dev/null 2>&1
case $(last) in *allow_other,uid=99,gid=99*) r=0 ;; *) r=1 ;; esac; case $(last) in *owner=root*) r=1 ;; esac
ok $r "LINUXFS_ALL_USERS=1 mounts allow_other,uid=99,gid=99, without owner=root"
sh "$L" unmount disk903s1 > /dev/null 2>&1
# spec: cli/linuxfs cmd_da_mount -- da-mount --owners (DiskArbitration's owners, from an fstab or vsdb entry): Linux's own
#       ids, checked by the kernel (default_permissions); no uid= or gid= mapping, and what a user makes is that user's
#       (owner=caller, as on HFS+), never LKL's root
DA --owners /dev/disk903s1 "$T/dam" > /dev/null 2>&1; rc=$?
c=$(last); case $c in *default_permissions*,owner=caller*) r=0 ;; *) r=1 ;; esac; case $c in *uid=*|*gid=*|*owner=root*) r=1 ;; esac
[ $rc -eq 0 ]; ok $(( $? | r )) "da-mount --owners mounts with default_permissions and owner=caller, no uid= or gid= (got $rc: '$c')"
sh "$L" unmount disk903s1 > /dev/null 2>&1
DA --ro --owners /dev/disk903s1 "$T/dam" > /dev/null 2>&1; rc=$?
c=$(last); case $c in *default_permissions*,ro\ *) r=0 ;; *) r=1 ;; esac
[ $rc -eq 0 ]; ok $(( $? | r )) "--ro --owners: read-only too (got $rc: '$c')"
sh "$L" unmount disk903s1 > /dev/null 2>&1
DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1
case $(last) in *default_permissions*) r=1 ;; *uid=*,gid=*,owner=root*) r=0 ;; *) r=1 ;; esac; ok $r "without --owners (noowners): today's uid=,gid=,owner=root and no default_permissions"
sh "$L" unmount disk903s1 > /dev/null 2>&1
LINUXFS_ALL_USERS=1 LINUXFS_DA=1 LINUXFS_OPEN=$LO sh "$L" da-mount --owners /dev/disk903s1 "$T/dam" > /dev/null 2>&1
c=$(last); case $c in *allow_other*default_permissions*owner=caller*) r=0 ;; *) r=1 ;; esac; case $c in *uid=*|*gid=*|*owner=root*) r=1 ;; esac
ok $r "LINUXFS_ALL_USERS=1 with --owners: allow_other,default_permissions,owner=caller and no uid=99,gid=99 ('$c')"
sh "$L" unmount disk903s1 > /dev/null 2>&1
LINUXFS_OPEN=$LO sh "$L" mount --owners "$T/img" "$T/dam" > /dev/null 2>&1; [ $? -eq 2 ]; ok $? "linuxfs mount takes no --owners: only DiskArbitration's da-mount does (exit 2)"
sh "$L" unmount disk903s1 > /dev/null 2>&1
for t in exfat vfat; do
  (FAKE_PROBE=$t; export FAKE_PROBE; DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); [ $? -eq 3 ]; ok $? "da-mount leaves $t to the Mac"
done
sh "$L" prefs NTFSTakeover off
(FAKE_PROBE=ntfs3; export FAKE_PROBE; DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); [ $? -eq 3 ]; ok $? "da-mount leaves NTFS to the Mac unless NTFSTakeover is on"
(FAKE_PROBE=ntfs3; export FAKE_PROBE; DA --asked /dev/disk903s1 "$T/dam" > /dev/null 2>&1); [ $? -eq 2 ]; ok $? "da-mount takes no --asked: no mount is ever \"asked for\" by that name, so NTFS cannot bypass NTFSTakeover (exit 2)"
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
defaults delete test.linuxfs NTFSTakeover
(FAKE_PROBE=ntfs3; export FAKE_PROBE; DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); ok $? "with NTFSTakeover unset (on by default), da-mount takes NTFS"
sh "$L" unmount disk903s1 > /dev/null 2>&1; sh "$L" prefs NTFSTakeover off
(FAKE_DISKUTIL=busy; export FAKE_DISKUTIL; sh "$L" mount /dev/disk905 > "$T/out" 2>&1); rc=$?
[ $rc -ne 0 ] && grep -q "resource busy" "$T/out"; ok $? "a diskutil failure other than 'already mounted' passes its message through with a failure"
out=$(FAKE_INFO=space sh "$L" mount /dev/disk905 2>&1)
[ "$out" = "/Volumes/My Disk" ]; ok $? "a mount point with a space is printed whole (got '$out')"
out=$(FAKE_INFO=none sh "$L" mount /dev/disk905 2>&1); rc=$?
[ $rc -ne 0 ] && [ -n "$out" ] && ! echo "$out" | grep -q '^/Volumes'; ok $? "a mount with no Mount Point afterwards fails, saying so (got $rc: '$out')"
: > "$DU"
out=$(printf 'pw\n' | FAKE_AGENT_RC=127 sh "$L" mount --password-stdin /dev/disk905 2>&1); rc=$?
[ $rc -eq 1 ] && ! grep -q diskutil "$DU" && ! echo "$out" | grep -q "no one is logged in"; ok $? "an agent that cannot be run is exit 1, not 4 (got $rc: '$out')"
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
defaults write test.machine NTFSTakeover -bool true; sh "$L" prefs NTFSTakeover off
(FAKE_PROBE=ntfs3; export FAKE_PROBE; DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); [ $? -eq 3 ]; ok $? "a user-domain off overrides a machine-domain on"
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
defaults delete test.machine NTFSTakeover
: > "$T/probecalls"; : > "$T/openenv"
(LINUXFS_OPEN_INHERITED=1; export LINUXFS_OPEN_INHERITED; DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); ok $? "LINUXFS_OPEN_INHERITED=1 still mounts through the opener"
[ ! -s "$T/probecalls" ] && [ -s "$T/openenv" ] && ! grep -qv '^1$' "$T/openenv"; ok $? "and only through it: no direct probe, every opener call inherited"
sh "$L" unmount disk903s1 > /dev/null 2>&1
for f in 1 notier2; do
  s0=$(date +%s)
  (FAKE_FUSION=$f LINUXFS_OPEN_INHERITED=1; export FAKE_FUSION LINUXFS_OPEN_INHERITED; DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); rc=$?
  (FAKE_FUSION=$f LINUXFS_OPEN_INHERITED=1; export FAKE_FUSION LINUXFS_OPEN_INHERITED; DA /dev/disk904 "$T/dam" > /dev/null 2>&1); rc2=$?
  [ $rc -eq 3 ] && [ $rc2 -eq 3 ] && [ $(( $(date +%s) - s0 )) -lt 5 ]; ok $? "inherited, da-mount of a Fusion main or tier2 device exits 3 at once ($f)"
done
s0=$(date +%s)
(FAKE_FUSION=notier2 LINUXFS_FUSION_WAIT=5 FAKE_OPEN_SLEEP=3; export FAKE_FUSION LINUXFS_FUSION_WAIT FAKE_OPEN_SLEEP; DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); rc=$?
[ $rc -eq 3 ] && [ $(( $(date +%s) - s0 )) -lt 8 ]; ok $? "the Fusion wait is wall-clock time, not iterations (took $(( $(date +%s) - s0 )) s)"
# spec: tools/fs.c mount_as_root -- before login root mounts macFUSE and hands the device on as LINUXFS_FUSE_FD: da-mount
#       (inherited only) gives lklfuse /dev/fd/N as its mount point and leaves the kernel's options (allow_other) to root
: > "$T/fdcalls"
(LINUXFS_OPEN_INHERITED=1 LINUXFS_ALL_USERS=1 LINUXFS_FUSE_FD=4 FAKE_FD_MNT=$T/dam; export LINUXFS_OPEN_INHERITED LINUXFS_ALL_USERS LINUXFS_FUSE_FD FAKE_FD_MNT
 DA /dev/disk903s1 "$T/dam" 4</dev/null > "$T/out" 2>&1); rc=$?
c=$(last)
[ $rc -eq 0 ] && case $c in *" /dev/fd/3 /dev/fd/4") true ;; *) false ;; esac; ok $? "with LINUXFS_FUSE_FD=4, lklfuse's mount point is /dev/fd/4 (got $rc: '$c')"
grep -qx 'fd 4 open' "$T/fdcalls"; ok $? "and lklfuse holds fd 4 ($(cat "$T/fdcalls"))"
case $c in *uid=99,gid=99*) r=0 ;; *) r=1 ;; esac; case $c in *allow_other*|*volname=*) r=1 ;; esac
ok $r "lklfuse gets uid=99,gid=99 and none of the mount's own options (allow_other, volname): root gave them to mount_macfuse"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
: > "$T/calls"
(LINUXFS_FUSE_FD=4; export LINUXFS_FUSE_FD; DA /dev/disk903s1 "$T/dam" 4</dev/null > "$T/out" 2>&1); rc=$?
[ $rc -eq 2 ] && ! grep -q lklfuse "$T/calls"; ok $? "LINUXFS_FUSE_FD without LINUXFS_OPEN_INHERITED is refused, exit 2, no lklfuse (got $rc)"
for v in abc 3 5 2 04x; do
  : > "$T/calls"
  (LINUXFS_OPEN_INHERITED=1 LINUXFS_FUSE_FD=$v; export LINUXFS_OPEN_INHERITED LINUXFS_FUSE_FD; DA /dev/disk903s1 "$T/dam" 4</dev/null 5</dev/null > "$T/out" 2>&1); rc=$?
  [ $rc -eq 2 ] && ! grep -q lklfuse "$T/calls"; ok $? "LINUXFS_FUSE_FD='$v' is refused, exit 2 (got $rc)"
done
# spec: cli/linuxfs run_lklfuse -- with root's channel (LINUXFS_FUSE_CHAN=C, beside LINUXFS_FUSE_FD) the opener is told to check
#       the lock, say "ready" on C and put the device root sends on FUSE_FD: --fuse-chan C:FD --lock FILE, before the device
: > "$T/calls"; : > "$T/fdcalls"
(LINUXFS_OPEN_INHERITED=1 LINUXFS_ALL_USERS=1 LINUXFS_FUSE_FD=4 LINUXFS_FUSE_CHAN=6 FAKE_FD_MNT=$T/dam; export LINUXFS_OPEN_INHERITED LINUXFS_ALL_USERS LINUXFS_FUSE_FD LINUXFS_FUSE_CHAN FAKE_FD_MNT
 DA /dev/disk903s1 "$T/dam" 4</dev/null 6</dev/null > "$T/out" 2>&1); rc=$?
grep -q "^open --fuse-chan 6:4 --lock $T/locks/linuxfs-rdisk903s1.lock /dev/rdisk903s1 $T/bin/lklfuse .* /dev/fd/3 /dev/fd/4\$" "$T/calls"
ok $? "with LINUXFS_FUSE_CHAN=6 the opener gets --fuse-chan 6:4 and the lock file, and lklfuse still serves /dev/fd/4 (got $rc: $(grep '^open ' "$T/calls" | tail -n 1))"
grep -q "^open --fuse-chan .*lock=/dev/fd/7[, ]" "$T/calls"; ok $? "and lklfuse's lock= is /dev/fd/7, the lock the opener holds"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
sh "$L" prefs NTFSTakeover on   # (the dirty NTFS cases below)
# spec: cli/linuxfs cmd_mount -- before login no second try is possible (root's one device went to the lklfuse that failed): what the
#       probe's flags cannot show (a dirty NTFS volume ntfs3 refuses for its own reason) ends with "mount it again read-only"
: > "$T/calls"
(LINUXFS_OPEN_INHERITED=1 LINUXFS_ALL_USERS=1 LINUXFS_FUSE_FD=4 LINUXFS_FUSE_CHAN=6 FAKE_PROBE=ntfs3 FAKE_MODE=dirty FAKE_FD_MNT=$T/dam
 export LINUXFS_OPEN_INHERITED LINUXFS_ALL_USERS LINUXFS_FUSE_FD LINUXFS_FUSE_CHAN FAKE_PROBE FAKE_MODE FAKE_FD_MNT
 DA /dev/disk903s1 "$T/dam" 4</dev/null 6</dev/null > "$T/out" 2>&1); rc=$?
[ $rc -eq 1 ] && grep -q "dirty NTFS volume the check did not see; mount it again read-only (linuxfs mount --ro /dev/disk903s1)" "$T/out" && [ "$(grep -c '^open .*bin/lklfuse' "$T/calls")" = 1 ]
ok $? "with root's channel, a dirty NTFS volume the probe missed is not retried: one lklfuse, and it says to mount it again read-only (rc $rc: $(tail -n 2 "$T/out" | tr '\n' '|'))"
chanrun_apfsro() {
  : > "$T/calls"
  (LINUXFS_OPEN_INHERITED=1 LINUXFS_ALL_USERS=1 LINUXFS_FUSE_FD=4 LINUXFS_FUSE_CHAN=6 FAKE_PROBE=apfs FAKE_MODE=apfsro- FAKE_APFSRO="writes to sealed volumes are not yet supported" FAKE_FD_MNT=$T/dam
   export LINUXFS_OPEN_INHERITED LINUXFS_ALL_USERS LINUXFS_FUSE_FD LINUXFS_FUSE_CHAN FAKE_PROBE FAKE_MODE FAKE_APFSRO FAKE_FD_MNT
   DA /dev/disk903s1 "$T/dam" 4</dev/null 6</dev/null > "$T/out" 2>&1)
}
chanrun_apfsro; rc=$?
[ $rc -eq 1 ] && grep -q "can only read this APFS volume; mount it again read-only (linuxfs mount --ro /dev/disk903s1)" "$T/out" && [ "$(grep -c '^open .*bin/lklfuse' "$T/calls")" = 1 ]
ok $? "with root's channel, an APFS volume only the kernel refuses to write is not retried: it says to mount it again read-only (rc $rc: $(tail -n 2 "$T/out" | tr '\n' '|'))"
# spec: tools/probe.c apfs_label -- a lookup that fails leaves an encrypted volume's flag unset: the mount fails, and says why
: > "$T/calls"
(LINUXFS_OPEN_INHERITED=1 LINUXFS_ALL_USERS=1 LINUXFS_FUSE_FD=4 LINUXFS_FUSE_CHAN=6 FAKE_PROBE=apfs FAKE_ENCRYPTED=s3cret FAKE_FD_MNT=$T/dam
 export LINUXFS_OPEN_INHERITED LINUXFS_ALL_USERS LINUXFS_FUSE_FD LINUXFS_FUSE_CHAN FAKE_PROBE FAKE_ENCRYPTED FAKE_FD_MNT
 DA /dev/disk903s1 "$T/dam" 4</dev/null 6</dev/null > "$T/out" 2>&1); rc=$?
[ $rc -eq 1 ] && grep -q "volume is encrypted: mount it with its password" "$T/out" && grep -q "^linuxfs: cannot mount /dev/disk903s1" "$T/out" && [ "$(grep -c '^open .*bin/lklfuse' "$T/calls")" = 1 ]
ok $? "root's channel: an encrypted APFS volume the probe did not call encrypted is not mounted, and the reason is said once (got $rc: $(tr '\n' '|' < "$T/out"))"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
# spec: cli/linuxfs cmd_mount -- with root's channel root is authoritative on read-only: ro only from --ro, no preference read, never ro
#       under a rw mount; where root said rw and the CLI's facts say ro it refuses before the opener ("ready"), so no mount happens
chanrun() { # ENV... -- ARGS...: da-mount with root's channel and device descriptor
  : > "$T/calls"
  (LINUXFS_OPEN_INHERITED=1 LINUXFS_ALL_USERS=1 LINUXFS_FUSE_FD=4 LINUXFS_FUSE_CHAN=6 FAKE_FD_MNT=$T/dam; export LINUXFS_OPEN_INHERITED LINUXFS_ALL_USERS LINUXFS_FUSE_FD LINUXFS_FUSE_CHAN FAKE_FD_MNT
   while [ "$1" != -- ]; do export "$1"; shift; done; shift
   DA "$@" 4</dev/null 6</dev/null > "$T/out" 2>&1); rc=$?
}
# spec: cli/linuxfs cmd_da_mount -- with root's device, --owners drops the mapping; default_permissions is root's, given to
#       mount_macfuse (tools/fs.c mount_by_root), so lklfuse gets neither it nor allow_other; it does get owner=caller
chanrun -- --owners /dev/disk903s1 "$T/dam"
c=$(grep '^open --fuse-chan' "$T/calls" | tail -n 1); case $c in *uid=*|*gid=*|*owner=root*|*default_permissions*|*allow_other*) r=1 ;; *owner=caller*) r=0 ;; *) r=1 ;; esac
[ $rc -eq 0 ] && [ -n "$c" ]; ok $(( $? | r )) "with root's device and --owners: owner=caller, no uid=99,gid=99, and no kernel options (got $rc: '$c')"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
chanrun FAKE_PROBE=apfs -- /dev/disk903s1 "$T/dam"
[ $rc -eq 0 ] && grep -q "opts=readwrite" "$T/calls" && ! grep -q ",ro " "$T/calls"; ok $? "root said rw (no --ro) for APFS: the CLI mounts read-write though its own APFSWrite preference is off (rc $rc)"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
# spec: cli/linuxfs cmd_da_mount -- with root's device too: lklfuse answers macFUSE's FUSE_INIT, so nocase reaches it on this path as well
chanrun FAKE_PROBE=apfs FAKE_FLAGS=nocase -- --ro /dev/disk903s1 "$T/dam"
c=$(grep '^open --fuse-chan' "$T/calls" | tail -n 1); case $c in *" -o type=apfs,"*,nocase,*|*" -o type=apfs,"*,nocase" "*) r=0 ;; *) r=1 ;; esac
test $rc -eq 0; ok $(( $? | r )) "nocase_root_device: with root's device, an APFS volume the probe calls nocase: lklfuse gets nocase (rc $rc: $c)"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
defaults write test.linuxfs ReadOnly -bool true
chanrun FAKE_PROBE=ext4 -- /dev/disk903s1 "$T/dam"
# platform: guarded macOS-only call -- defaults here is the stand-in $T/bin/defaults, first on PATH (export PATH above)
defaults delete test.linuxfs ReadOnly
[ $rc -eq 0 ] && ! grep -q ",ro " "$T/calls"; ok $? "root said rw: the CLI's own ReadOnly preference is not read, so it never serves read-only under a rw mount (rc $rc)"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
chanrun FAKE_PROBE=ntfs3 FAKE_FLAGS=dirty -- /dev/disk903s1 "$T/dam"
[ $rc -eq 1 ] && grep -q "root mounted macFUSE read-write, but this volume would be read-only" "$T/out" && ! grep -q "fuse-chan" "$T/calls"
ok $? "root said rw but the volume probes dirty: the CLI refuses before the opener, so no mount (rc $rc: $(head -n 2 "$T/out" | tr '\n' '|'))"
for f in inuse badlog; do
  chanrun FAKE_PROBE=ntfs3 FAKE_FLAGS=$f -- /dev/disk903s1 "$T/dam"
  [ $rc -eq 1 ] && grep -q "root mounted macFUSE read-write, but this volume would be read-only (ro $f)" "$T/out" && ! grep -q "fuse-chan" "$T/calls"; ok $? "and so when it probes $f (rc $rc: $(head -n 2 "$T/out" | tr '\n' '|'))"
done
chanrun FAKE_PROBE=ntfs3 FAKE_FLAGS=dirty -- --ro /dev/disk903s1 "$T/dam"
[ $rc -eq 0 ] && grep -q "^open --fuse-chan .*,ro " "$T/calls"; ok $? "root said ro for the same dirty volume: it mounts read-only on the first try (rc $rc)"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
sh "$L" prefs NTFSTakeover off
(LINUXFS_OPEN_INHERITED=1 LINUXFS_FUSE_CHAN=6; export LINUXFS_OPEN_INHERITED LINUXFS_FUSE_CHAN; : > "$T/calls"; DA /dev/disk903s1 "$T/dam" 6</dev/null > "$T/out" 2>&1); rc=$?
[ $rc -eq 2 ] && ! grep -q lklfuse "$T/calls"; ok $? "LINUXFS_FUSE_CHAN without LINUXFS_FUSE_FD is refused, exit 2 (got $rc)"
for v in abc 3 5 4 04x; do
  : > "$T/calls"
  (LINUXFS_OPEN_INHERITED=1 LINUXFS_FUSE_FD=4 LINUXFS_FUSE_CHAN=$v; export LINUXFS_OPEN_INHERITED LINUXFS_FUSE_FD LINUXFS_FUSE_CHAN; DA /dev/disk903s1 "$T/dam" 4</dev/null > "$T/out" 2>&1); rc=$?
  [ $rc -eq 2 ] && ! grep -q lklfuse "$T/calls"; ok $? "LINUXFS_FUSE_CHAN='$v' is refused, exit 2 (got $rc)"
done
out=$(LINUXFS_FUSE_FD=4 LINUXFS_OPEN_INHERITED=1 sh "$L" mount "$T/img" 4</dev/null 2>&1); rc=$?
c=$(last)
[ $rc -eq 0 ] && case $c in *" $T/img $out") true ;; *) false ;; esac; ok $? "linuxfs mount IMAGE ignores LINUXFS_FUSE_FD: only da-mount honours it (got $rc: '$c')"
sh "$L" unmount "$T/img" > /dev/null 2>&1
# spec: cli/linuxfs volicon_opt -- lklfuse gets volicon=<bundle>/Contents/Resources/linuxfs.icns when the postinstall made
#       it: a regular file root owns (LINUXFS_ICON_OWNER stands in for root here) that no one else can write; otherwise no option, and the
#       volume shows macFUSE's icon. The probed filesystem's bundle; ext4's for what has none (exFAT, FAT images). Every mount path.
icon() { echo "$T/Filesystems/$1.fs/Contents/Resources/linuxfs.icns"; }
mkicon() { mkdir -p "$(dirname "$(icon "$1")")"; rm -f "$(icon "$1")"; printf 'icns' > "$(icon "$1")"; chmod "$2" "$(icon "$1")"; }
sh "$L" mount "$T/img" > /dev/null 2>&1
case $(last) in *volicon=*) r=1 ;; *) r=0 ;; esac; ok $r "no linuxfs.icns in the bundle: no volicon= ($(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
mkicon macfuse_ext4 644; mkicon macfuse_ntfs 644
LINUXFS_ICON_OWNER=$(id -u) sh "$L" mount "$T/img" > /dev/null 2>&1
case $(last) in *",volicon=$(icon macfuse_ext4),"*) r=0 ;; *) r=1 ;; esac; ok $r "linuxfs mount IMAGE: volicon= the ext4 bundle's linuxfs.icns ($(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
sh "$L" mount "$T/img" > /dev/null 2>&1
case $(last) in *volicon=*) r=1 ;; *) r=0 ;; esac; ok $r "one that is not root's: no volicon= ($(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
for m in 664 646 666; do
  mkicon macfuse_ext4 $m
  LINUXFS_ICON_OWNER=$(id -u) sh "$L" mount "$T/img" > /dev/null 2>&1
  case $(last) in *volicon=*) r=1 ;; *) r=0 ;; esac; ok $r "one that is mode $m, writable by others: no volicon= ($(last))"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
done
mkicon macfuse_ext4 644; mv "$(icon macfuse_ext4)" "$T/real.icns"; ln -s "$T/real.icns" "$(icon macfuse_ext4)"
LINUXFS_ICON_OWNER=$(id -u) sh "$L" mount "$T/img" > /dev/null 2>&1
case $(last) in *volicon=*) r=1 ;; *) r=0 ;; esac; ok $r "a symlink in its place: no volicon= ($(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
rm -f "$(icon macfuse_ext4)" "$T/real.icns"; mkicon macfuse_ext4 644
LINUXFS_ICON_OWNER=$(id -u) FAKE_PROBE=ntfs3 sh "$L" mount "$T/img" > /dev/null 2>&1
case $(last) in *",volicon=$(icon macfuse_ntfs),"*) r=0 ;; *) r=1 ;; esac; ok $r "an NTFS image: the NTFS bundle's ($(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
LINUXFS_ICON_OWNER=$(id -u) FAKE_PROBE=exfat sh "$L" mount "$T/img" > /dev/null 2>&1
case $(last) in *",volicon=$(icon macfuse_ext4),"*) r=0 ;; *) r=1 ;; esac; ok $r "an exFAT image, which no bundle mounts: ext4's ($(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
LINUXFS_ICON_OWNER=$(id -u) LINUXFS_DA=1 LINUXFS_OPEN=$LO sh "$L" da-mount /dev/disk903s1 "$T/dam" > /dev/null 2>&1
case $(last) in *",volicon=$(icon macfuse_ext4),"*) r=0 ;; *) r=1 ;; esac; ok $r "a DiskArbitration mount: volicon= too ($(last))"
sh "$L" unmount disk903s1 > /dev/null 2>&1
chanrun LINUXFS_ICON_OWNER=$(id -u) -- /dev/disk903s1 "$T/dam"
c=$(grep '^open --fuse-chan' "$T/calls" | tail -n 1)
case $c in *",volicon=$(icon macfuse_ext4),"*) r=0 ;; *) r=1 ;; esac; [ $rc -eq 0 ]; ok $(( $? | r )) "before login (root's device): volicon= too (got $rc: '$c')"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
rm -rf "$T/Filesystems"/*
# spec: cli/linuxfs cmd_ignore -- linuxfs ignore|unignore VOLUME: an /etc/fstab noauto entry, written by the root helper
#       (linuxfs-open --noauto-add SPEC BUNDLE | --noauto-remove SPEC). A device: UUID= when the probe has one, else LABEL= the
#       volume name DiskArbitration sees (the safe name); a label: LABEL= that safe name, with the bundle of the attached disk
#       of that name. linuxfs ignore alone lists linuxfs's entries.
U=0123ABCD-4567-89EF-0123-456789ABCDEF
NA() { : > "$T/noauto"; LINUXFS_OPEN=$LO sh "$L" "$@"; }
out=$(FAKE_UUID=$U NA ignore /dev/disk903s1 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/noauto")" = "--noauto-add UUID=$U macfuse_ext4" ]; ok $? "ignore DEVICE with a UUID asks the helper for UUID= and the probed bundle (got $rc: '$out' $(cat "$T/noauto"))"
out=$(FAKE_UUID=0123abcd-4567-89ef-0123-456789abcdef NA ignore disk903s1 2>&1)
[ "$(cat "$T/noauto")" = "--noauto-add UUID=$U macfuse_ext4" ]; ok $? "a bare diskNsM works too, and the UUID is uppercased ($(cat "$T/noauto"))"
out=$(FAKE_PROBE=ntfs3 NA ignore disk903s1 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/noauto")" = "--noauto-add LABEL=helped macfuse_ntfs" ]; ok $? "ignore DEVICE with no UUID (NTFS) asks for LABEL= (got $rc: $(cat "$T/noauto"))"
out=$(FAKE_PROBE=btrfs FAKE_OPEN_LABEL="a/b:c" NA ignore disk903s1 2>&1)
[ "$(cat "$T/noauto")" = "--noauto-add LABEL=a-b-c macfuse_btrfs" ]; ok $? "the label is the safe name DiskArbitration sees, not the raw one ($(cat "$T/noauto"))"
out=$(FAKE_OPEN_LABEL="" NA ignore disk903s1 2>&1); rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/noauto" ] && echo "$out" | grep -q "no UUID or label"; ok $? "a device with neither a UUID nor a label is refused (got $rc: '$out')"
for t in vfat exfat; do
  out=$(FAKE_PROBE=$t FAKE_UUID=$U NA ignore disk903s1 2>&1); rc=$?
  [ $rc -eq 1 ] && [ ! -s "$T/noauto" ] && echo "$out" | grep -q "the Mac mounts"; ok $? "ignore of $t is refused: the Mac mounts it (got $rc: '$out')"
done
out=$(FAKE_PROBE=none NA ignore disk903s1 2>&1); rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/noauto" ]; ok $? "ignore of a disk with no filesystem linuxfs knows is refused (got $rc: '$out')"
out=$(NA ignore helped 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/noauto")" = "--noauto-add LABEL=helped macfuse_ext4" ]; ok $? "ignore LABEL asks for LABEL= with the bundle of the attached disk of that name (got $rc: '$out' $(cat "$T/noauto"))"
out=$(FAKE_PROBE=f2fs FAKE_OPEN_LABEL="a/b" NA ignore "a/b" 2>&1)
[ "$(cat "$T/noauto")" = "--noauto-add LABEL=a-b macfuse_f2fs" ]; ok $? "a label given raw is matched and written as its safe name ($(cat "$T/noauto"))"
out=$(NA ignore "no such" 2>&1); rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/noauto" ] && echo "$out" | grep -q "linuxfs ignore /dev/diskNsM"; ok $? "ignore LABEL with no attached disk of that name is refused, asking for the device (got $rc: '$out')"
out=$(FAKE_UUID=$U FAKE_NOAUTO_NO="a label with # cannot be written to /etc/fstab" NA ignore disk903s1 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "cannot be written"; ok $? "the helper's refusal is passed through with exit 1 (got $rc: '$out')"
out=$(FAKE_UUID=$U NA unignore /dev/disk903s1 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/noauto")" = "--noauto-remove UUID=$U
--noauto-remove LABEL=helped" ]; ok $? "unignore DEVICE removes its UUID= and its LABEL= entries (got $rc: $(tr '\n' '|' < "$T/noauto"))"
out=$(FAKE_PROBE=ntfs3 NA unignore disk903s1 2>&1)
[ "$(cat "$T/noauto")" = "--noauto-remove LABEL=helped" ]; ok $? "with no UUID, its LABEL= entry ($(tr '\n' '|' < "$T/noauto"))"
out=$(NA unignore "my data" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/noauto")" = "--noauto-remove LABEL=my data" ]; ok $? "unignore LABEL removes LABEL=, with no disk attached (got $rc: $(cat "$T/noauto"))"
out=$(NA unignore "a/b" 2>&1)
[ "$(cat "$T/noauto")" = "--noauto-remove LABEL=a-b" ]; ok $? "by its safe name ($(cat "$T/noauto"))"
NA ignore a b > /dev/null 2>&1; [ $? -eq 2 ]; ok $? "ignore takes one volume"
NA unignore > /dev/null 2>&1; [ $? -eq 2 ]; ok $? "unignore takes one volume"
printf '%s\n' "# the Mac's" "UUID=$U none hfs rw,noauto" "UUID=$U none macfuse_ext4 rw,noauto # linuxfs" "LABEL=my\\040data none macfuse_ntfs rw,noauto # linuxfs" > "$T/fstab"
out=$(LINUXFS_FSTAB=$T/fstab sh "$L" ignore); rc=$?
[ $rc -eq 0 ] && [ "$out" = "UUID=$U	macfuse_ext4
LABEL=my data	macfuse_ntfs" ]; ok $? "ignore alone lists linuxfs's entries, labels unescaped, and no other (got $rc: '$(echo "$out" | tr '\n' '|')')"
# spec: cli/linuxfs cmd_ignore -- as the helper reads them: a linuxfs line ends in a space or tab, then "# linuxfs", then
#       perhaps a \r (an fstab edited on Windows); "X# linuxfs" is somebody else's
printf '%s\r\n' "LABEL=crlf none macfuse_xfs rw,noauto # linuxfs" > "$T/fstab"
printf '%s\n' "LABEL=glued none hfs rw,noauto,x# linuxfs" "LABEL=tabbed none macfuse_f2fs rw,noauto	# linuxfs" >> "$T/fstab"
out=$(LINUXFS_FSTAB=$T/fstab sh "$L" ignore); rc=$?
[ $rc -eq 0 ] && [ "$out" = "LABEL=crlf	macfuse_xfs
LABEL=tabbed	macfuse_f2fs" ]; ok $? "a CRLF line is listed, a line with # linuxfs glued on is not (got $rc: '$(echo "$out" | od -c | tr -s ' ' | tr '\n' '|')')"
out=$(LINUXFS_FSTAB=$T/no-fstab sh "$L" ignore); rc=$?
[ $rc -eq 0 ] && [ -z "$out" ]; ok $? "with no /etc/fstab it lists nothing (got $rc)"
# spec: cli/linuxfs fstype_opts, cmd_mount -- a mount the CLI makes itself (no root fusefd) names its type to the kernel for the
#       six filesystems with a table row: fstypename=<t>,fssubtype=<n> on lklfuse's -o; others (exFAT) get none; with root's channel
#       (root already ran mount_macfuse with them) none either
: > "$T/calls"
FAKE_PROBE=ext4 sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
case $(last) in *,fstypename=ext4,fssubtype=7[,\ ]*) r=0 ;; *) r=1 ;; esac; ok $r "an ext4 image mounts with fstypename=ext4,fssubtype=7 (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
FAKE_PROBE=ntfs3 sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
case $(last) in *,fstypename=ntfs,fssubtype=8[,\ ]*) r=0 ;; *) r=1 ;; esac; ok $r "an NTFS image mounts with fstypename=ntfs,fssubtype=8 (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
FAKE_PROBE=exfat sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
case $(last) in *fstypename*|*fssubtype*) r=1 ;; *type=exfat*) r=0 ;; *) r=1 ;; esac; ok $r "an exFAT image mounts with no fstypename (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
(LINUXFS_OPEN_INHERITED=1 LINUXFS_ALL_USERS=1 LINUXFS_FUSE_FD=4 LINUXFS_FUSE_CHAN=6 FAKE_FD_MNT=$T/dam; export LINUXFS_OPEN_INHERITED LINUXFS_ALL_USERS LINUXFS_FUSE_FD LINUXFS_FUSE_CHAN FAKE_FD_MNT
 DA /dev/disk903s1 "$T/dam" 4</dev/null 6</dev/null > "$T/out" 2>&1); rc=$?
case $(last) in *type=ext4*) case $(last) in *fstypename*|*fssubtype*) r=1 ;; *) r=0 ;; esac ;; *) r=1 ;; esac
ok $r "with root's channel there is no fstypename on lklfuse's -o (rc $rc: $(last))"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
# spec: cli/linuxfs cmd_mount -- a user's -o fstypename=/fssubtype= would repeat ours: ours wins, the user's is dropped
FAKE_PROBE=ext4 sh "$L" mount "$T/img" -o fstypename=zzz,fssubtype=99,sync > /dev/null 2>&1; rc=$?
case $(last) in *fstypename=ext4,fssubtype=7*) case $(last) in *zzz*|*=99*) r=1 ;; *,sync[,\ ]*) r=0 ;; *) r=1 ;; esac ;; *) r=1 ;; esac
ok $r "a user's -o fstypename/fssubtype is dropped, ours kept, other -o options kept (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
# spec: cli/linuxfs cmd_mount -- a mount the CLI makes itself (an image, a device, da-mount's fallback to the user's own) says
#       blocksize=4096 on lklfuse's -o, once, for every filesystem; with root's channel none (root gave it to mount_macfuse). A user's own
#       smaller one stands alone; a larger one corrupts files, so in every spelling libfuse and macFUSE take it is refused, exit 2, and nothing starts
for ft in ext4 exfat; do
  : > "$T/calls"
  FAKE_PROBE=$ft sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
  c=$(last); nb=$(printf '%s\n' "$c" | tr ', ' '\n\n' | grep -c '^blocksize=')
  case $c in *,blocksize=4096[,\ ]*) test "$nb" = 1; r=$? ;; *) r=1 ;; esac
  ok $r "blocksize_$ft: an $ft image mounts with blocksize=4096, once (rc $rc: $c)"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
done
: > "$T/calls"
(LINUXFS_OPEN_INHERITED=1 LINUXFS_ALL_USERS=1 LINUXFS_FUSE_FD=4 LINUXFS_FUSE_CHAN=6 FAKE_FD_MNT=$T/dam; export LINUXFS_OPEN_INHERITED LINUXFS_ALL_USERS LINUXFS_FUSE_FD LINUXFS_FUSE_CHAN FAKE_FD_MNT
 DA /dev/disk903s1 "$T/dam" 4</dev/null 6</dev/null > "$T/out" 2>&1); rc=$?
case $(last) in *type=ext4*) case $(last) in *blocksize=*) r=1 ;; *) r=0 ;; esac ;; *) r=1 ;; esac
ok $r "blocksize_root_channel: with root's channel there is no blocksize on lklfuse's -o (rc $rc: $(last))"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
opts_of() { last | sed -n 's/^.*-f -o //p' | sed "s| $T/img .*||"; }   # lklfuse's own -o
blocks() { opts_of | tr ',' '\n' | grep -ci blocksize; }   # split as mount_macfuse does: at every comma, escaped or not, in any case
for bv in 4096 2048 1024 512; do
  : > "$T/calls"
  FAKE_PROBE=ext4 sh "$L" mount "$T/img" -o sync,blocksize=$bv,noatime > /dev/null 2>&1; rc=$?
  case ,$(opts_of), in *,blocksize=$bv,*,sync,noatime,) test "$(blocks)" = 1; r=$? ;; *) r=1 ;; esac
  ok $r "blocksize_user_$bv: the user's -o blocksize=$bv is taken, once, and the options round it (rc $rc: $(opts_of))"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
done
no() { # MESSAGE WHAT ARGS...: refused, saying MESSAGE, with no lklfuse, no probe and no mount point made
  nm=$1 bw=$2; shift 2; : > "$T/calls"; : > "$T/probecalls"; out=$(FAKE_PROBE=ext4 sh "$L" mount "$T/img" "$@" 2>&1); rc=$?
  [ $rc -eq 2 ] && echo "$out" | grep -q -- "$nm" && [ ! -s "$T/calls" ] && [ ! -s "$T/probecalls" ] && [ ! -e "$T/Volumes/my data" ]
  ok $? "refused: $bw (rc $rc: $out)"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
}
big() { no 'blocksize can only be 512, 1024, 2048 or 4096.*corrupts files' "$@"; }
for bv in 65536 8192 4097 04096 +65536 ' 65536' -1 0 1 511 0x10000 64k 4096.5 4294971392 99999999999999999999 ''; do big "blocksize='$bv'" -o "blocksize=$bv"; done
big "a bare blocksize" -o blocksize
big "in a list" -o sync,blocksize=65536,noatime
big "after a good one" -o blocksize=4096,blocksize=65536
big "two good ones" -o blocksize=4096,blocksize=512
big "in the second -o" -o sync -o blocksize=65536
big "beside --ro" --ro -o blocksize=65536
big "in capitals" -o BLOCKSIZE=65536
big "an escaped letter" -o 'b\locksize=65536'
big "an escaped =" -o 'blocksize\=65536'
big "an octal digit" -o 'blocksize=\066\065536'
# platform: mount_macfuse (5.5.0-mavericks.33, disassembled) splits at every comma, escaped or not, and ignores case; libfuse does neither. So the
#       word is refused wherever it is, and so is every backslash that could make the two disagree
for o in fstypename= fssubtype=7 volname=x fsname=x uid=501 xyz; do
  big "a second option inside $o" -o "$o\\,blocksize=65536"
  big "in capitals inside $o" -o "$o\\,BlockSize=65536"
done
big "inside opts=" -o 'opts=a\,blocksize=65536'
big "in another option's name" -o xblocksize=65536
big "in a volume name" -o volname=blocksize
big "across two -o" -o 'opts=a\' -o blocksize=65536
esc() { no 'a backslash is only for a comma inside opts=' "$@"; }
esc "an octal letter" -o '\142locksize=65536'
esc "an octal comma" -o 'volname=x\054\142locksize=65536'
esc "an octal letter inside opts=" -o 'opts=a\,\142locksize=65536'
for o in allow_other ro owner=caller fstypename=ntfs part=2 type=ntfs3 lock=/x; do esc "$o inside another option" -o "volname=x\\,$o"; done
esc "part= with an escaped letter" -o 'p\art=2'
esc "a backslash at the end" -o 'sync\'
no 'one line' "a newline" -o "sync
noatime"
no 'one line' "a blocksize after a newline" -o "sync
blocksize=65536"
no 'one line' "a newline at the end" -o "sync,
"
# spec: cli/linuxfs user_opts -- opts= (Linux's own mount options, which lklfuse takes and macFUSE never sees) keeps its escaped commas, and
#       what is in it is not taken for an option of ours
: > "$T/calls"
FAKE_PROBE=ext4 FAKE_SYSCTL_RC=0 FAKE_ALLOW_OTHER=1 sh "$L" mount "$T/img" -o 'opts=noatime\,allow_other\,fstypename=z\,type=xfs,sync' > /dev/null 2>&1; rc=$?
case ,$(opts_of), in *,type=ext4,blocksize=4096,*,fstypename=ext4,*,allow_root,*,sync,'opts=noatime\,allow_other\,fstypename=z\,type=xfs,') r=0 ;; *) r=1 ;; esac
ok $r "opts_kept: opts=a\\,b reaches lklfuse whole, and is read as no option of ours (rc $rc: $(opts_of))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
# spec: cli/linuxfs safe_name -- a volume's own name is not the user's option: any of these mounts, and is one option
for lb in 'a,blocksize=65536' 'x\,BLOCKSIZE=65536' blocksize 'My, disk'; do
  : > "$T/calls"; out=$(FAKE_PROBE=ext4 FAKE_LABEL=$lb sh "$L" mount "$T/img" 2>&1); rc=$?
  w=$(printf '%s' "$lb" | tr ',=\\' '---')
  [ $rc -eq 0 ] && [ "$out" = "$T/Volumes/$w" ] && case ,$(opts_of), in *,type=ext4,blocksize=4096,*,"volname=$w",*) true ;; *) false ;; esac && [ "$(opts_of | tr , '\n' | grep -ci '^blocksize')" = 1 ]
  ok $? "label_mounts: a volume labelled '$lb' mounts, with blocksize 4096 alone (rc $rc: $out: $(opts_of))"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
done
: > "$T/calls"; cp "$T/img" "$T/a,blocksize=65536.img"
FAKE_PROBE=ext4 sh "$L" mount "$T/a,blocksize=65536.img" > /dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && last | sed "s| $T/a,.*||" | tr , '\n' | grep '^blocksize' | grep -qx 'blocksize=4096'; ok $? "an image so named mounts, with blocksize 4096 alone (rc $rc: $(last))"
sh "$L" unmount "$T/a,blocksize=65536.img" > /dev/null 2>&1; rm -f "$T/a,blocksize=65536.img"
# spec: cli/linuxfs user_opts, tr and the rest -- the CLI reads its own options and paths alike in every locale. platform: 10.9 -- in a UTF-8 one tr
#       stopped at a byte that is not UTF-8, so `volname=\377x,type=ntfs3,part=2` was mounted read-write as a type the CLI never saw
utf=en_US.UTF-8; [ "$(uname -s)" = Darwin ] || utf=C.UTF-8
xff=$(printf '\377') cut_=$(printf '\303') lc_was=${LC_ALL-unset}
kept() { if [ "$(uname -s)" = Darwin ] && k_=$(printf %s "$1" | /usr/bin/iconv -f UTF-8 -t UTF-8-MAC 2>/dev/null); then printf %s "$k_"; else printf %s "$1"; fi; }
sweep() { pkill -f "${T:?}/bin/lklfuse" 2>/dev/null; : > "$T/mtab"; rm -rf "${T:?}/state" "${T:?}/locks"; mkdir -p "$T/state" "$T/locks"; }
for lc in $utf C; do
  export LC_ALL=$lc
  no 'not UTF-8' "$lc: a bad byte before type= and part=" -o "volname=${xff}x,type=ntfs3,part=2"
  no 'not UTF-8' "$lc: a bad byte at the end" -o "part=2,volname=$xff"
  no 'not UTF-8' "$lc: half a character" -o "volname=$cut_,sync"
  no 'not UTF-8' "$lc: a bad byte inside opts=" -o "opts=$xff,ro"
  no 'not UTF-8' "$lc: a bad byte in the first of two -o" -o "volname=$xff" -o type=ntfs3
  : > "$T/calls"; : > "$T/hibercalls"
  out=$(FAKE_PROBE=exfat sh "$L" mount "$T/img" -o 'volname=é,type=ntfs3,part=2' 2>&1); rc=$?
  [ $rc -eq 0 ] && grep -q 'type=ntfs3,hibercheck,part=2' "$T/hibercalls" && case ,$(opts_of), in *,ro,volname=é,type=ntfs3,part=2,) true ;; *) false ;; esac
  ok $? "$lc: past an é, type= and part= are the CLI's to read: checked, and mounted read-only (rc $rc: $out: $(opts_of))"
  sh "$L" unmount "$T/img" > /dev/null 2>&1; : > "$T/calls"
  out=$(FAKE_PROBE=ext4 sh "$L" mount "$T/img" -o 'volname=é,sync,part=2,noatime' 2>&1); rc=$?
  [ $rc -eq 0 ] && case ,$(opts_of), in *,volname=é,sync,part=2,noatime,) true ;; *) false ;; esac; ok $? "$lc: and none after it is dropped (rc $rc: $out: $(opts_of))"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
  : > "$T/calls"; out=$(FAKE_PROBE=ext4 LINUXFS_LOCKS="$T/$xff,ro" sh "$L" mount "$T/img" 2>&1); rc=$?
  [ $rc -eq 1 ] && [ ! -s "$T/calls" ] && printf '%s\n' "$out" | LC_ALL=C grep -q comma; ok $? "$lc: a comma after a bad byte in the lock directory's path is still seen (rc $rc)"
  # platform: 10.9 -- ps writes each byte from 0x80 to 0x9f as M^A and the like, in any locale: é has none, Finder's own é (e and U+0301) and 日本 do
  for v in Café "V$xff" "$(printf 'Cafe\314\201')" 日本 "$(printf '\314\201[a]*?')"; do
    mkdir -p "$T/$v"; cp "$T/img" "$T/$v.img"
    out=$(FAKE_PROBE=ext4 LINUXFS_VOLUMES="$T/$v" LINUXFS_WAIT=20 sh "$L" mount "$T/$v.img" 2>&1); rc=$?
    [ $rc -eq 0 ] && [ "$out" = "$(kept "$T/$v/my data")" ]; ok $? "$lc: an image and a volumes directory named $v mount (rc $rc: $out)"
    st=$(sh "$L" status 2>&1); case $st in *"$T/$v.img$(printf '\t')$(kept "$T/$v/my data")$(printf '\t')ext4"*) r=0 ;; *) r=1 ;; esac
    ok $r "$lc: status lists it, and keeps its record ($st)"
    out=$(FAKE_BUSY=1 sh "$L" unmount "$T/$v.img" 2>&1); rc=$?
    [ $rc -eq 1 ] && printf '%s\n' "$out" | LC_ALL=C grep -q 'Finder (pid 187)'; ok $? "$lc: busy, it names the program that has it open (rc $rc: $out)"
    out=$(LINUXFS_VOLUMES="$T/$v" sh "$L" unmount "$T/$v.img" 2>&1); rc=$?
    [ $rc -eq 0 ] && [ ! -e "$T/$v/my data" ]; ok $? "$lc: it unmounts by the image, and its folder goes (rc $rc: $out)"
    pkill -f "$T/bin/lklfuse" 2>/dev/null; : > "$T/mtab"; rm -rf "$T/$v" "$T/$v.img" "$T/state"/* "$T/locks"/*.held
  done
done
# spec: cli/linuxfs mount_at, records -- a mount is told by its filesystem's ID and its record by its lklfuse's start, never by comparing names
nfd=$(printf 'Cafe\314\201') tb=$(printf '\t')
cp "$T/img" "$T/$nfd.img"
for lc in $utf C; do
  export LC_ALL=$lc
  sweep
  for v in Café "$nfd" 한글 ガぎ 'Ω豈'; do
    out=$(FAKE_LABEL=$v LINUXFS_WAIT=20 sh "$L" mount "$T/img" 2>&1); rc=$?; w=$(kept "$T/Volumes/$v")
    [ $rc -eq 0 ] && [ "$out" = "$w" ]; ok $? "$lc: a volume labelled $v mounts (rc $rc: $out)"
    [ "$(sh "$L" status | grep -cF "$T/img$tb$w${tb}ext4${tb}rw")" = 1 ] && [ "$(sh "$L" status | wc -l | tr -d ' ')" = 2 ]; ok $? "$lc: $v: status lists it, once"
    out=$(sh "$L" unmount "$T/Volumes/$v" 2>&1); rc=$?; [ $rc -eq 0 ] && [ ! -s "$T/mtab" ] && [ ! -e "$T/Volumes/$v" ] && [ -z "$(ls "$T/state")" ]; ok $? "$lc: $v: unmounts by its mount point as typed; folder and record go (rc $rc: $out)"
    FAKE_LABEL=$v LINUXFS_WAIT=20 sh "$L" mount "$T/img" > /dev/null 2>&1; out=$(sh "$L" unmount "$T/img" 2>&1); rc=$?; [ $rc -eq 0 ] && [ ! -s "$T/mtab" ]; ok $? "$lc: $v: and by the image (rc $rc: $out)"
    mkdir -p "$T/$v"; out=$(LINUXFS_WAIT=20 sh "$L" mount "$T/img" "$T/$v" 2>&1); rc=$?; out2=$(sh "$L" unmount "$T/$v" 2>&1); rc2=$?
    [ $rc -eq 0 ] && [ "$out" = "$(kept "$T/$v")" ] && [ $rc2 -eq 0 ] && [ ! -s "$T/mtab" ] && [ -d "$T/$v" ]; ok $? "$lc: $v: a mount point the user names so mounts, and unmounts by that name (rc $rc: $out, rc $rc2: $out2)"
    rmdir "${T:?}/${v:?}"; sweep
  done
  if [ "$(uname -s)" = Darwin ]; then
    sh "$L" mount "$T/$nfd.img" > /dev/null 2>&1; out=$(sh "$L" unmount "$T/Café.img" 2>&1); rc=$?; [ $rc -eq 0 ] && [ ! -s "$T/mtab" ]; ok $? "$lc: an image unmounts by either way to write its name (rc $rc: $out)"
    sweep
  fi
  # platform: 10.9 -- ps writes some bytes of both names below as M^X, so a match loose enough for that took one for the other
  cp "$T/img" "$T/two.img"; a1=$(FAKE_LABEL=日本 sh "$L" mount "$T/img" 2>/dev/null); a2=$(FAKE_LABEL=日本x日本 sh "$L" mount "$T/two.img" 2>/dev/null)
  [ "$(sh "$L" status | wc -l | tr -d ' ')" = 3 ]; ok $? "$lc: two mounts whose names ps mangles are both listed"
  sh "$L" unmount "$T/Volumes/日本" > /dev/null 2>&1; rc=$?; out=$(sh "$L" status)
  [ $rc -eq 0 ] && ! grep -qF " on $a1 (" "$T/mtab" && grep -qF " on $a2 (" "$T/mtab" && [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 2 ]; ok $? "$lc: unmounting one leaves the other mounted, and its record (rc $rc: $out)"
  lp=$(printf '%s\n' "$out" | sed -n 2p | cut -f 1); rec=$(cat "$T/state/$lp")
  printf '%s\n' "$rec" | awk -F"$tb" -v OFS="$tb" '{ $5 = "2d000001:f"; print }' > "$T/state/$lp"
  sh "$L" status > /dev/null 2>&1; [ -n "$lp" ] && [ ! -e "$T/state/$lp" ] && grep -qF " on $a2 (" "$T/mtab" && [ -d "$a2" ]; ok $? "$lc: a record of an earlier mount (another ID) on the same mount point is forgotten, and the mount stays"
  out=$(sh "$L" unmount "$a2" 2>&1); rc=$?; [ $rc -eq 0 ] && [ ! -s "$T/mtab" ]; ok $? "$lc: which still unmounts by its mount point (rc $rc: $out)"
  sweep; rm -f "$T/two.img"; rmdir "${T:?}/Volumes"/*日本* 2>/dev/null
done
rm -f "$T/$nfd.img"
if [ "$lc_was" = unset ]; then unset LC_ALL; else export LC_ALL="$lc_was"; fi
# spec: cli/linuxfs cmd_mount -- the other paths that become options: refused, since they cannot be written as one
: > "$T/calls"; cp "$T/hdd.img" "$T/h,blocksize=65536.img"
out=$(FAKE_FUSION=1 sh "$L" mount "$T/ssd.img" --tier2 "$T/h,blocksize=65536.img" 2>&1); rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/calls" ] && echo "$out" | grep -q 'comma'; ok $? "a second device's file with a comma in its name is refused (rc $rc: $out)"
rm -f "$T/h,blocksize=65536.img"
out=$(FAKE_PROBE=ext4 LINUXFS_LOCKS="$T/x,blocksize=65536" sh "$L" mount "$T/img" 2>&1); rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/calls" ] && echo "$out" | grep -q 'comma'; ok $? "and so is a lock directory's (rc $rc: $out)"
[ ! -e "$T/Volumes/my data" ]; ok $? "which leaves no mount point behind"
rmdir "$T/Volumes/my data" 2>/dev/null
# platform: 10.9 -- /tmp is a symlink, and the mount table has the physical path: `linuxfs mount IMAGE /tmp/x` waited 10 s for a mount that was there
mkdir -p "$T/real/mp"; ln -s "$T/real" "$T/link"
: > "$T/calls"
out=$(FAKE_PROBE=ext4 sh "$L" mount "$T/img" "$T/link/mp" 2>&1); rc=$?
rp=$(cd "$T/real/mp" && /bin/pwd -P)
[ $rc -eq 0 ] && [ "$out" = "$rp" ] && case $(last) in *" $rp") true ;; *) false ;; esac
ok $? "a mount point under a symlink is mounted by its physical path (rc $rc: $out)"
: > "$T/img9"
out=$(FAKE_PROBE=ext4 sh "$L" mount "$T/img9" "$T/link/mp" 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q "already has a volume mounted"; ok $? "a second volume there is refused, by the symlink's path too (rc $rc: $out)"
out=$(sh "$L" unmount "$T/link/mp" 2>&1); rc=$?
[ $rc -eq 0 ] && ! grep -qF " on $rp (" "$T/mtab"; ok $? "and unmounted by the symlink's path (rc $rc: $out)"
out=$(cd "$T/real" && FAKE_PROBE=ext4 sh "$L" mount "$T/img" mp 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "$rp" ]; ok $? "a relative mount point is too (rc $rc: $out)"
sh "$L" unmount "$T/img" > /dev/null 2>&1; rm -f "$T/img9" "$T/link"
ln -s real/mp "$T/direct"; ln -s direct "$T/again"
out=$(FAKE_PROBE=ext4 sh "$L" mount "$T/img" "$T/again" 2>&1); rc=$?; out2=$(sh "$L" unmount "$T/again" 2>&1); rc2=$?
[ $rc -eq 0 ] && [ "$out" = "$rp" ] && [ $rc2 -eq 0 ] && ! grep -qF " on $rp (" "$T/mtab"; ok $? "a mount point that is a symlink itself mounts and unmounts by that name (rc $rc: $out, rc $rc2: $out2)"
sh "$L" unmount "$T/img" > /dev/null 2>&1
ln -s real/mp/ "$T/slash"
for lk in direct/ again/ again// slash slash/ real/mp/; do
  out=$(FAKE_PROBE=ext4 sh "$L" mount "$T/img" "$T/$lk" 2>&1); rc=$?; out2=$(sh "$L" unmount "$T/$lk" 2>&1); rc2=$?
  [ $rc -eq 0 ] && [ "$out" = "$rp" ] && [ $rc2 -eq 0 ] && ! grep -qF " on $rp (" "$T/mtab"; ok $? "and with slashes, as tab completion writes it: $lk (rc $rc: $out, rc $rc2: $out2)"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
done
mkdir "$T/real/n
l"; ln -s "real/n
l" "$T/nl"; : > "$T/calls"
out=$(FAKE_PROBE=ext4 LINUXFS_WAIT=5 sh "$L" mount "$T/img" "$T/nl" 2>&1); rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/calls" ] && echo "$out" | grep -q newline; ok $? "a symlink to a mount point with a newline in its name is refused (rc $rc: $out)"
rm -f "$T/direct" "$T/again" "$T/slash" "$T/nl"
mkdir -p "$T/elsewhere/mp"
out=$(cd "$T/real" && CDPATH=$T/elsewhere FAKE_PROBE=ext4 && export CDPATH FAKE_PROBE && sh "$L" mount "$T/img" mp 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "$rp" ]; ok $? "a CDPATH in the environment does not move the mount point (rc $rc: $out)"
sh "$L" unmount "$T/img" > /dev/null 2>&1
if [ "$(id -u)" != 0 ]; then
  chmod 000 "$T/real/mp"; out=$(FAKE_PROBE=ext4 sh "$L" mount "$T/img" "$rp" 2>&1); rc=$?; chmod 755 "$T/real/mp"
  [ $rc -eq 0 ] && [ "$out" = "$rp" ]; ok $? "a mount point this user may not enter keeps its name (rc $rc: $out)"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
fi
# spec: cli/linuxfs cmd_mount -- da-mount through the opener without root's channel (the user's own DiskArbitration mount) is the
#       CLI's own mount: blocksize=4096 on lklfuse's -o, once
: > "$T/calls"
DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1; rc=$?
c=$(grep "^open " "$T/calls" | grep -v -- --probe | tail -n 1); nb=$(printf '%s\n' "$c" | tr ', ' '\n\n' | grep -c '^blocksize')
case $c in *" /dev/fd/3 $T/dam") case $c in *,blocksize=4096[,\ ]*) test "$nb" = 1; r=$? ;; *) r=1 ;; esac ;; *) r=1 ;; esac
ok $r "blocksize_da_mount: da-mount through the opener, no root's channel, passes blocksize=4096 once (rc $rc: $c)"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
# spec: cli/linuxfs share_opt, cmd_mount -- SHARE_OPT is passed on lklfuse's -o only when macFUSE lets this user share
#       (tunables.allow_other is 1, or the process's own groups, linuxfs-probe --groups, hold tunables.admin_group; never id -G), and only on the CLI's own path: not with root's
#       fusefd, not with LINUXFS_ALL_USERS; an unreadable sysctl gives nothing, and the mount still runs
eval "$(grep '^SHARE_OPT=' "$L")"; [ -n "${SHARE_OPT:-}" ]; ok $? "SHARE_OPT is set at the top of cli/linuxfs (${SHARE_OPT:-})"
: > "$T/calls"
FAKE_PROBE=ext4 FAKE_SYSCTL_RC=0 FAKE_ADMIN_GROUP=80 FAKE_GROUPS="20 80" FAKE_ID_G="20 501" sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
case $(last) in *,${SHARE_OPT:-none}[,\ ]*) r=0 ;; *) r=1 ;; esac; ok $r "share_admin: a user in the admin group gets the option (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
FAKE_PROBE=ext4 FAKE_SYSCTL_RC=0 FAKE_ALLOW_OTHER=1 FAKE_GROUPS="20 501" sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
case $(last) in *,${SHARE_OPT:-none}[,\ ]*) r=0 ;; *) r=1 ;; esac; ok $r "share_tunable: allow_other 1 gives the option (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
FAKE_PROBE=ext4 FAKE_SYSCTL_RC=0 FAKE_ALLOW_OTHER=0 FAKE_GROUPS="20 501" sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
case $(last) in *type=ext4*) case $(last) in *allow_*) r=1 ;; *) r=0 ;; esac ;; *) r=1 ;; esac; ok $r "share_none: neither gives no share option, and the mount runs (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
FAKE_PROBE=ext4 FAKE_SYSCTL_RC=1 FAKE_GROUPS="20 80 501" sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
case $(last) in *type=ext4*) case $(last) in *allow_*) r=1 ;; *) r=0 ;; esac ;; *) r=1 ;; esac; ok $r "share_unreadable: a failing sysctl gives none, and the mount runs (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
FAKE_PROBE=ext4 FAKE_SYSCTL_RC=0 FAKE_ALLOW_OTHER=1 LINUXFS_ALL_USERS=1 sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
case $(last) in *,allow_other,*) r=0 ;; *) r=1 ;; esac
case $(last) in *allow_root*) r=1 ;; esac; ok $r "share_all_users: LINUXFS_ALL_USERS keeps its allow_other and adds no allow_root (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
: > "$T/calls"
(LINUXFS_OPEN_INHERITED=1 LINUXFS_FUSE_FD=4 LINUXFS_FUSE_CHAN=6 FAKE_FD_MNT=$T/dam FAKE_SYSCTL_RC=0 FAKE_ALLOW_OTHER=1 FAKE_GROUPS="20 80"; export LINUXFS_OPEN_INHERITED LINUXFS_FUSE_FD LINUXFS_FUSE_CHAN FAKE_FD_MNT FAKE_SYSCTL_RC FAKE_ALLOW_OTHER FAKE_GROUPS
 DA /dev/disk903s1 "$T/dam" 4</dev/null 6</dev/null > "$T/out" 2>&1); rc=$?
case $(last) in *type=ext4*) case $(last) in *allow_*) r=1 ;; *) r=0 ;; esac ;; *) r=1 ;; esac
ok $r "share_not_root_channel: with root's channel there is no share option (rc $rc: $(last))"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
for uo in allow_other allow_root; do
  : > "$T/calls"
  FAKE_PROBE=ext4 FAKE_SYSCTL_RC=0 FAKE_ADMIN_GROUP=80 FAKE_GROUPS="20 80" sh "$L" mount "$T/img" -o $uo,sync > /dev/null 2>&1; rc=$?
  c=$(last | grep -o "$uo" | wc -l | tr -d ' ')
  case $(last) in *allow_root*allow_other*|*allow_other*allow_root*) r=1 ;; *,sync[,\ ]*) [ "$c" = 1 ] && r=0 || r=1 ;; *) r=1 ;; esac
  ok $r "share_user_$uo: the user's -o $uo stands alone, no second share option (rc $rc: $(last))"
  sh "$L" unmount "$T/img" > /dev/null 2>&1
done
: > "$T/calls"
FAKE_PROBE=ext4 FAKE_SYSCTL_RC=0 FAKE_ADMIN_GROUP=abc FAKE_GROUPS="20 80" sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
case $(last) in *type=ext4*) case $(last) in *allow_*) r=1 ;; *) r=0 ;; esac ;; *) r=1 ;; esac; ok $r "share_bad_group: a non-numeric admin_group gives none, and the mount runs (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
# spec: cli/linuxfs share_opt -- DiskArbitration runs the mount program with diskarbitrationd's own
#       groups, not the user's, so macFUSE judges allow_root by a credential without admin_group: on DiskArbitration's path
#       (LINUXFS_DA=1) only the allow_other tunable, which the kernel honours whatever the groups, gives SHARE_OPT. Elsewhere the
#       process's own groups (linuxfs-probe --groups, the kernel's getgroups) decide, never id -G (the directory's list)
: > "$T/calls"
(FAKE_SYSCTL_RC=0 FAKE_ADMIN_GROUP=80 FAKE_ALLOW_OTHER=0 FAKE_GROUPS="20 80" FAKE_ID_G="20 80"; export FAKE_SYSCTL_RC FAKE_ADMIN_GROUP FAKE_ALLOW_OTHER FAKE_GROUPS FAKE_ID_G
 DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); rc=$?
case $(last) in *allow_root*) r=1 ;; *type=ext4*) r=0 ;; *) r=1 ;; esac
[ $rc -eq 0 ]; ok $(( $? | r )) "share_da_mount: on DiskArbitration's path admin_group gives no ${SHARE_OPT:-}, and the mount runs (rc $rc: $(last))"
sh "$L" unmount disk903s1 > /dev/null 2>&1
: > "$T/calls"
(FAKE_SYSCTL_RC=0 FAKE_ADMIN_GROUP=80 FAKE_ALLOW_OTHER=1 FAKE_GROUPS="20" FAKE_ID_G="20"; export FAKE_SYSCTL_RC FAKE_ADMIN_GROUP FAKE_ALLOW_OTHER FAKE_GROUPS FAKE_ID_G
 DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); rc=$?
case $(last) in *,${SHARE_OPT:-none}[,\ ]*) r=0 ;; *) r=1 ;; esac
ok $r "share_da_mount_tunable: on DiskArbitration's path the allow_other tunable gives ${SHARE_OPT:-} (rc $rc: $(last))"
sh "$L" unmount disk903s1 > /dev/null 2>&1
: > "$T/calls"
FAKE_PROBE=ext4 FAKE_SYSCTL_RC=0 FAKE_ADMIN_GROUP=80 FAKE_ALLOW_OTHER=0 FAKE_GROUPS="20" FAKE_ID_G="20 80" sh "$L" mount "$T/img" > /dev/null 2>&1; rc=$?
case $(last) in *allow_root*) r=1 ;; *type=ext4*) r=0 ;; *) r=1 ;; esac
ok $r "share_groups_probe: id -G holding admin_group gives nothing when the process's own groups lack it (rc $rc: $(last))"
sh "$L" unmount "$T/img" > /dev/null 2>&1
# spec: cli/linuxfs run_lklfuse -- an lklfuse that exits before its mount appears is a failure
#       whatever its status (macFUSE's refusal of an asynchronous mount can end it with 0): no mount point printed, no record
st0=$(ls "$T/state" 2>/dev/null | wc -l | tr -d ' ')
out=$(FAKE_MODE=exit0 sh "$L" mount "$T/img" 2>/dev/null); rc=$?
[ $rc -eq 1 ] && [ -z "$out" ] && [ "$(ls "$T/state" 2>/dev/null | wc -l | tr -d ' ')" = "$st0" ] && grep -q 'lklfuse exited (status 0) before the mount appeared' "$T/logs/img.log"
ok $? "lklfuse_exit0_unmounted: mount IMAGE whose lklfuse exits 0 unmounted exits 1, prints nothing, records nothing (rc $rc: '$out'; $(tail -n 1 "$T/logs/img.log" 2>/dev/null))"
out=$(FAKE_MODE=exit0 DA /dev/disk903s1 "$T/dam" 2>/dev/null); rc=$?
[ $rc -eq 1 ] && [ -z "$out" ] && [ "$(ls "$T/state" 2>/dev/null | wc -l | tr -d ' ')" = "$st0" ] && grep -q 'lklfuse exited (status 0) before the mount appeared' "$T/logs/rdisk903s1.log"
ok $? "lklfuse_exit0_unmounted: and so does da-mount (rc $rc: '$out'; $(tail -n 1 "$T/logs/rdisk903s1.log" 2>/dev/null))"
out=$(FAKE_MODE=exit3 sh "$L" mount "$T/img" 2>/dev/null); rc=$?
[ $rc -ne 0 ] && [ -z "$out" ] && grep -q 'lklfuse exited (status 3) before the mount appeared' "$T/logs/img.log"
ok $? "lklfuse_exit3_kept: an lklfuse exiting 3 early fails the mount, and the log says status 3 (rc $rc)"
# spec: cli/linuxfs cmd_da_mount -- with root's channel root decided whether NTFS mounts (the console user's NTFSTakeover, read by root),
#       as it decided ReadOnly: the CLI does not read the preference again
sh "$L" prefs NTFSTakeover off
: > "$T/hibercalls"
chanrun FAKE_PROBE=ntfs3 -- /dev/disk903s1 "$T/dam"
[ ! -s "$T/hibercalls" ]; ok $? "hibercheck_root_decides: with root's channel root has looked for a Windows session already (tools/fs.c mount_as_root), and the CLI does not"
[ $rc -eq 0 ] && grep -q '^open --fuse-chan .*type=ntfs3' "$T/calls"; ok $? "da_chan_ntfs_root_decides: with root's channel NTFS mounts though this user's NTFSTakeover is off (rc $rc: $(head -n 2 "$T/out" | tr '\n' '|'))"
sh "$L" unmount "$T/dam" > /dev/null 2>&1
(FAKE_PROBE=ntfs3; export FAKE_PROBE; DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1); [ $? -eq 3 ]; ok $? "da_chan_ntfs_root_decides: without the channel, NTFSTakeover off is still exit 3"
sh "$L" prefs NTFSTakeover on; : > "$T/calls"
(FAKE_PROBE=ntfs3 FAKE_HIBER=10; export FAKE_PROBE FAKE_HIBER; DA /dev/disk903s1 "$T/dam" > "$T/out" 2>&1); rc=$?
[ $rc -eq 0 ] && grep -qx "open --ro /dev/rdisk903s1 $T/bin/lklfuse -o type=ntfs3,hibercheck /dev/fd/3" "$T/calls" && grep -q "^open --ro .*,ro /dev/fd/3 $T/dam\$" "$T/calls"
ok $? "hibercheck_opener: a disk is checked through the opener, read-only, and a hibernated one is served read-only (rc $rc: $(grep '^open' "$T/calls" | tr '\n' '|'))"
sh "$L" unmount "$T/dam" > /dev/null 2>&1; sh "$L" prefs NTFSTakeover off
# spec: cli/linuxfs cmd_unmount -- a mount of linuxfs's from a disk that this user has no record of (root's,
#       before login) is listed, shown by status, and unmounted by its device; --force uses umount -f only on the user's own mount
#       (mounted by this user), and otherwise diskutil's force, which DiskArbitration lets do
mkdir -p "$T/Volumes"
rootline="/dev/disk903s1 on /Volumes/x (macfuse_ext4, local, nodev, nosuid)"
echo "$rootline" >> "$T/mtab"
out=$(sh "$L" list 2>&1)
echo "$out" | grep -q "^/dev/disk903s1	.*	/Volumes/x\$"; ok $? "list_root_mount: list shows root's mount of disk903s1 at /Volumes/x (got: $(echo "$out" | grep disk903s1 | tr '\t' ' '))"
out=$(sh "$L" status 2>&1)
echo "$out" | grep -qx -- "-	/dev/disk903s1	/Volumes/x	ext4	rw"; ok $? "status_root_mount: status lists it as -, its device, mount point, type and mode (got: $(echo "$out" | tr '\t\n' ' |'))"
: > "$T/ucalls"
sh "$L" unmount disk903s1 > /dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && grep -qx "unmount /Volumes/x" "$T/ucalls" && ! grep -qF " on /Volumes/x (" "$T/mtab"; ok $? "unmount_device_root: unmount DEVICE with no record unmounts root's mount through diskutil (rc $rc: $(tr '\n' '|' < "$T/ucalls"))"
echo "$rootline" >> "$T/mtab"; : > "$T/ucalls"; : > "$T/calls"
sh "$L" unmount --force /Volumes/x > /dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && grep -qx "unmount force /Volumes/x" "$T/ucalls" && ! grep -q '^umount' "$T/calls"; ok $? "force_root_mount: unmount --force of a mount not this user's runs diskutil unmount force, not umount -f (rc $rc: $(tr '\n' '|' < "$T/ucalls"))"
echo "/dev/disk903s1 on /Volumes/x (macfuse_ext4, local, nodev, nosuid, mounted by $(id -un))" >> "$T/mtab"; : > "$T/ucalls"; : > "$T/calls"
sh "$L" unmount --force /Volumes/x > /dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && grep -qx "umount -f /Volumes/x" "$T/calls" && [ ! -s "$T/ucalls" ]; ok $? "force_own_mount: unmount --force of this user's own mount runs umount -f (rc $rc: $(tr '\n' '|' < "$T/calls"))"
grep -vF " on /Volumes/x (" "$T/mtab" > "$T/mtab.new"; mv "$T/mtab.new" "$T/mtab"
# spec: cli/linuxfs ours_parts -- a whole disk, as diskutil unmountDisk: root's mounts from its partitions too, exactly its own (disk903sN, not disk9033s1)
printf '%s\n' "$rootline" "/dev/disk903s2 on /Volumes/y (macfuse_xfs, local, nodev, nosuid)" "/dev/disk9033s1 on /Volumes/z (macfuse_ext4, local)" >> "$T/mtab"
: > "$T/ucalls"
sh "$L" unmount disk903 > /dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && grep -qx "unmount /Volumes/x" "$T/ucalls" && grep -qx "unmount /Volumes/y" "$T/ucalls" && ! grep -q z "$T/ucalls" && grep -qF " on /Volumes/z (" "$T/mtab"
ok $? "unmount_disk_root: unmount of a whole disk unmounts root's mounts from its partitions, and no other disk's (rc $rc: $(tr '\n' '|' < "$T/ucalls"))"
echo "$rootline" >> "$T/mtab"; : > "$T/ucalls"
DA /dev/disk903s4 "$T/dam" > /dev/null 2>&1   # (disk903s2 is the Mac's NTFS mount, above)
sh "$L" unmount --force disk903 > /dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && grep -qx "unmount force /Volumes/x" "$T/ucalls" && grep -q "^umount -f $T/dam\$" "$T/calls" && [ "$(sh "$L" status | grep -c "/dev/rdisk903s4")" = 0 ]
ok $? "unmount_disk_root: --force: root's with diskutil's force, the user's own (a record) with umount -f (rc $rc: $(tr '\n' '|' < "$T/ucalls"))"
grep -vF " on /Volumes/z (" "$T/mtab" > "$T/mtab.new"; mv "$T/mtab.new" "$T/mtab"
DA /dev/disk903s1 "$T/dam" > /dev/null 2>&1
out=$(sh "$L" status 2>&1)
[ "$(echo "$out" | grep -c "	$T/dam	")" = 1 ] && ! echo "$out" | grep -q '^-	'; ok $? "status lists a recorded DiskArbitration mount once, by its record (got: $(echo "$out" | tr '\t\n' ' |'))"
sh "$L" unmount disk903s1 > /dev/null 2>&1
# spec: cli/linuxfs bundle_of, fstype_opts -- agree with tools/fsrules.c's table (fsrules-test --names)
names=$(sh "$ROOT/tests/fsrules-test.sh" --names 2>/dev/null); [ -n "$names" ]; ok $? "fsrules-test --names prints the table"
eval "$(grep '^bundle_of()' "$L")"; eval "$(sed -n '/^fstype_opts()/,/; }$/p' "$L")"
printf '%s\n' "$names" | while IFS='	' read -r fs ptype bundle ftn pers fsname sub; do
  [ "$(bundle_of "$ptype")" = "$bundle" ] && [ "$(fstype_opts "$ptype")" = "fstypename=$ftn,fssubtype=$sub" ] || echo "$fs"
done > "$T/mismatch"
[ ! -s "$T/mismatch" ]; ok $? "bundle_of and fstype_opts agree with --names for all six (off: $(tr '\n' ' ' < "$T/mismatch"))"
[ "$(printf '%s\n' "$names" | wc -l | tr -d ' ')" = 6 ]; ok $? "the table has six rows"
# spec: cli/linuxfs ours_type -- linuxfs's mounts are the six bundles' types exactly, never the macfuse_ family
eval "$(grep '^ours_type()' "$L")"
printf '%s\n' "$names" | while IFS='	' read -r fs ptype bundle rest; do ours_type "$bundle" || echo "$bundle"; done > "$T/mismatch"
[ ! -s "$T/mismatch" ]; ok $? "ours_type takes each of the six bundles (off: $(tr '\n' ' ' < "$T/mismatch"))"
for t in macfuse macfuse_ macfuse_ext4x macfuse_zfs linuxfs_ext4 osxfuse hfs ""; do ours_type "$t" && echo "$t"; done > "$T/mismatch"
[ ! -s "$T/mismatch" ]; ok $? "and no other type (taken: $(tr '\n' ' ' < "$T/mismatch"))"
[ -z "$(fstype_opts exfat)" ] && [ -z "$(fstype_opts vfat)" ] && [ -z "$(fstype_opts '')" ]; ok $? "fstype_opts says nothing for other types"
sh "$L" help 2>&1 | grep -q "linuxfs ignore \[VOLUME\]"; ok $? "usage shows ignore [VOLUME]"
! sh "$L" help 2>&1 | grep -q "Automount" || false; ok $? "usage no longer offers Automount"
! sh "$L" help 2>&1 | grep -q da-mount || false; ok $? "usage does not list the internal da-mount"
sh "$L" frobnicate > /dev/null 2>&1; [ $? -eq 2 ]; ok $? "an unknown command is misuse (exit 2)"
echo "1..$n"; exit $bad
