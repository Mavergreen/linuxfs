#!/bin/sh
# platform: host-agnostic -- stevedore and shipyard's seams build and read the pkg; cpio lists its payload
# spec: build/package.sh -- it makes linuxfs-V.pkg from build/stage.sh's stage: dev.mavergreen.base first, then
#       dev.mavergreen.linuxfs, whose preinstall refuses a volume without macfuse; every payload entry is 0/0 with no
#       group or other write; libexec/lklfuse and libexec/mavergreen/pre-uninstall are 100755; artifact conformance
#       passes. packaging/pre-uninstall refuses while a linuxfs lklfuse runs.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$HERE/.." && pwd)}"
export REPO_ROOT
. "$REPO_ROOT/build/lib.sh"
. "$REPO_ROOT/build/msc.sh"
# platform: host-agnostic -- 10.9 has python (2.7, no -I) and no python3, Linux python3 and no python; with neither, exit 1
if command -v python3 > /dev/null; then py() { python3 -I "$@"; }
elif command -v python > /dev/null; then py() { python -E -s "$@"; }
else echo "FAIL: package-test.sh needs python3 or python" >&2; exit 1; fi
fails=0
made=0
pass() { made=$((made + 1)); echo "ok $made"; }
fail() { made=$((made + 1)); echo "not ok $made - $*"; fails=$((fails + 1)); }
T="$(mktemp -d "${TMPDIR:-/tmp}/package-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
SOURCE_DATE_EPOCH=1763600000; export SOURCE_DATE_EPOCH
CL="$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$REPO_ROOT/components/clang22")" || { echo "FAIL: no clang22" >&2; exit 1; }
LIPO="$CL/bin/llvm-lipo"; OTOOL="$CL/bin/llvm-otool"; NM="$CL/bin/llvm-nm"; STRINGS="$CL/bin/llvm-strings"
export LIPO OTOOL NM STRINGS
STEVEDORE="$(sh "$SHIPYARD_SCRIPTS/fetch_stevedore.sh")" || { echo "FAIL: no stevedore" >&2; exit 1; }
UP="$(upstream_version)"
V="$UP-mavericks.1"
P=".$LINUXFS_PREFIX"

mkdir -p "$T/built"
for f in lklfuse linuxfs-probe linuxfs-open linuxfs-fs linuxfs-helper linuxfs-agent linuxfs-volicon linuxfs-mountd mke2fs mkntfs mkfs.f2fs mkfs.btrfs mkapfs mkfs.xfs e2fsck ntfsfix fsck.f2fs btrfs apfsck; do printf '#!/bin/sh\n# %s\n' "$f" > "$T/built/$f"; chmod 775 "$T/built/$f"; done
for f in mke2fs.conf e2fsprogs-COPYING ntfs-3g-COPYING ntfs-3g-COPYING.LIB f2fs-tools-COPYING btrfs-progs-COPYING apfsprogs-COPYING xfsprogs-COPYING xfsprogs-COPYING.LIB; do printf 'formatter fixture\n' > "$T/built/$f"; done
# spec: .github/workflows/release.yml "Compat guard on every shipped binary" -- each program build/stage.sh takes from the build is in its list
guard=$(sed -n '/name: Compat guard on every shipped binary/,/^$/p' "$REPO_ROOT/.github/workflows/release.yml")
for f in $(sed -n -e 's/.*put "$built\/\([a-z0-9.-]*\)" .* 755.*/\1/p' -e 's/.*for p in \(linuxfs-[a-z -]*\); do.*put "$built.*/\1/p' "$REPO_ROOT/build/stage.sh" | tr ' ' '\n' | sort -u); do
  case $guard in *"\"\$b/$f\""*) ;; *) fail "release.yml's compat guard does not check $f, which stage.sh ships" ;; esac
done
mkdir -p "$T/built/LinuxFSDiskUtility.bundle/Contents/MacOS"
cp "$REPO_ROOT/tools/mip-diskutility/Info.plist" "$T/built/LinuxFSDiskUtility.bundle/Contents/Info.plist"
printf '#!/bin/sh\n' > "$T/built/LinuxFSDiskUtility.bundle/Contents/MacOS/LinuxFSDiskUtility"
chmod 775 "$T/built/LinuxFSDiskUtility.bundle/Contents/MacOS/LinuxFSDiskUtility"
sh "$REPO_ROOT/build/stage.sh" --built "$T/built" --out "$T/stage" --version "$V" > "$T/log" 2>&1 ||
  { cat "$T/log" >&2; echo "FAIL: stage.sh refused the fixtures" >&2; exit 1; }
mv "$T/built/LinuxFSDiskUtility.bundle/Contents/MacOS/LinuxFSDiskUtility" "$T/mip-bin"
if sh "$REPO_ROOT/build/stage.sh" --built "$T/built" --out "$T/stage-incomplete-mip" --version "$V" > "$T/log" 2>&1; then
  fail "stage.sh stages an incomplete LinuxFSDiskUtility.bundle"
fi
mv "$T/mip-bin" "$T/built/LinuxFSDiskUtility.bundle/Contents/MacOS/LinuxFSDiskUtility"
sh "$REPO_ROOT/build/package.sh" --stage "$T/stage" --version "$V" --out "$T/dist" > "$T/log" 2>&1 ||
  { cat "$T/log" >&2; echo "FAIL: package.sh refused the stage" >&2; exit 1; }
if sh "$REPO_ROOT/build/stage.sh" --built "$T/built" --out "$T/stage-nover" > "$T/log" 2>&1; then fail "stage.sh stages linuxfs-fs without --version"
else [ $? -eq 2 ] && pass || fail "stage.sh without --version does not exit 2"; fi
pkg="$T/dist/linuxfs-$V.pkg"
[ -f "$pkg" ] || { echo "FAIL: no $pkg" >&2; exit 1; }

"$STEVEDORE" expand "$pkg" "$T/x" > /dev/null || { echo "FAIL: stevedore cannot expand $pkg" >&2; exit 1; }
comp=
for d in "$T"/x/*; do
  if [ -f "$d/PackageInfo" ] && grep -q 'identifier="dev.mavergreen.linuxfs"' "$d/PackageInfo"; then comp=$d; fi
done
[ -n "$comp" ] || { echo "FAIL: $pkg has no dev.mavergreen.linuxfs component" >&2; exit 1; }
first="$(sed -n 's/.*<pkg-ref id="\([^"]*\)".*/\1/p' "$T/x/Distribution" | head -n 1)"
[ "$first" = dev.mavergreen.base ] && pass || fail "the first component is '$first', not dev.mavergreen.base"
# spec: tests/lib/pkg-is-built.sh -- the pkg installs the very programs the tests ran: seen in the pkg, and not when a program changed after packaging
is_built() { sh "$REPO_ROOT/tests/lib/pkg-is-built.sh" "$@" > "$T/built.out" 2>&1; }
is_built "$T/built" "$pkg" && pass || fail "pkg-is-built.sh refuses the pkg made of these programs: $(cat "$T/built.out")"
[ "$(grep -c '^ok - ' "$T/built.out")" = 21 ] && pass || fail "pkg-is-built.sh did not check each of the 20 programs: $(cat "$T/built.out")"
cp -R "$T/built" "$T/built-later"; echo '# built again' >> "$T/built-later/mkntfs"
! is_built "$T/built-later" "$pkg" && pass || fail "pkg-is-built.sh passes a pkg whose mkntfs is not the one built"
grep -q '^not ok - mkntfs: the pkg has no such bytes' "$T/built.out" && pass || fail "pkg-is-built.sh does not name the program that differs: $(cat "$T/built.out")"
mkdir -p "$T/bb" "$T/root/a" "$T/root/b"; printf '\317\372\355\376one' > "$T/bb/lklfuse"; chmod 755 "$T/bb/lklfuse"
cp "$T/bb/lklfuse" "$T/root/a/"; cp "$T/bb/lklfuse" "$T/root/b/"
is_built "$T/bb" "$T/root" && pass || fail "pkg-is-built.sh refuses two copies of the program built: $(cat "$T/built.out")"
printf '\317\372\355\376old' > "$T/root/b/lklfuse"
! is_built "$T/bb" "$T/root" && pass || fail "pkg-is-built.sh passes a pkg with a second, older copy"
grep -q '^not ok - b/lklfuse: in the pkg, and not what the build left' "$T/built.out" && pass || fail "pkg-is-built.sh does not name the older copy: $(cat "$T/built.out")"
gzip -dc < "$comp/Payload" > "$T/payload.cpio"
sh "$REPO_ROOT/build/list-payload.sh" "$T/payload.cpio" "$T/list"
H=dev.mavergreen.linuxfs.helper
for e in "$P/libexec/lklfuse	100755	0/0" "$P/libexec/mavergreen/pre-uninstall	100755	0/0" "$P/mavergreen.plist	100644	0/0" \
  "$P/libexec/linuxfs-probe	100755	0/0" "$P/libexec/linuxfs-open	100755	0/0" "$P/bin/linuxfs	100755	0/0" \
  "./Library/PrivilegedHelperTools/$H	100755	0/0" "./Library/LaunchDaemons/$H.plist	100644	0/0" \
  "$P/libexec/linuxfs-agent	100755	0/0" "./Library/LaunchAgents/dev.mavergreen.linuxfs.agent.plist	100644	0/0"; do
  grep -qxF "$e" "$T/list" && pass || fail "the payload lacks: $e"
done
# spec: build/stage.sh -- the mount daemon is root-run code, so it is where root's code goes, with its LaunchDaemon
M=dev.mavergreen.linuxfs.mountd
for e in "./Library/PrivilegedHelperTools/$M	100755	0/0" "./Library/LaunchDaemons/$M.plist	100644	0/0"; do
  grep -qxF "$e" "$T/list" && pass || fail "the payload lacks: $e"
done
! grep -q "^$P/.*mountd" "$T/list" && pass || fail "something named *mountd* is under the prefix (root-run code may not be under /usr/local): $(grep "^$P/.*mountd" "$T/list" | tr '\n' ' ')"
awk -F'\t' '$3 != "0/0" || ($2 !~ /^12/ && substr($2, length($2) - 1, 2) ~ /[2367]/) { print }' "$T/list" > "$T/bad"
[ ! -s "$T/bad" ] || { cat "$T/bad" >&2; fail "payload entries not 0/0, or writable by group or other"; }
! grep -q "$P/libexec/linuxfs-helper\|$P/libexec/[^	]*helper" "$T/list" && pass || fail "the root helper is under the prefix (root-run code may not be under /usr/local)"
mkdir -p "$T/plist"; (cd "$T/plist" && gzip -dc < "$comp/Payload" | cpio -id --quiet "./Library/LaunchDaemons/$H.plist" 2>/dev/null) && pass || fail "the payload has no $H.plist to extract"
pl="$T/plist/Library/LaunchDaemons/$H.plist"
(cd "$T/plist" && gzip -dc < "$comp/Payload" | cpio -id --quiet "./Library/LaunchDaemons/$M.plist" 2>/dev/null) && pass || fail "cannot extract $M.plist from the payload"
# spec: packaging/dev.mavergreen.linuxfs.mountd.plist -- launchd owns the socket and starts the daemon on demand: exactly these keys, no RunAtLoad and no KeepAlive
py - "$T/plist/Library/LaunchDaemons/$M.plist" <<'PY' && pass || fail "$M.plist is wrong"
from __future__ import print_function
import plistlib, sys
d = (plistlib.load if hasattr(plistlib, "load") else plistlib.readPlist)(open(sys.argv[1], "rb"))
def need(c, m):
    if not c: print(m, file=sys.stderr); sys.exit(1)
need(sorted(d) == ["AbandonProcessGroup", "Label", "ProgramArguments", "Sockets", "StandardErrorPath"], "keys %r" % sorted(d))
need(d["Label"] == "dev.mavergreen.linuxfs.mountd", "Label %r" % d["Label"])
need(d["ProgramArguments"] == ["/Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.mountd"], "ProgramArguments %r" % d["ProgramArguments"])
need(d["Sockets"] == {"Listener": {"SockPathName": "/var/run/dev.mavergreen.linuxfs.mountd.sock", "SockPathMode": 438,
                                   "SockType": "stream"}}, "Sockets %r" % d["Sockets"])
need(d["AbandonProcessGroup"] is True, "AbandonProcessGroup %r" % d["AbandonProcessGroup"])
need(d["StandardErrorPath"] == "/var/log/dev.mavergreen.linuxfs.mountd.log", "StandardErrorPath %r" % d["StandardErrorPath"])
need("RunAtLoad" not in d and "KeepAlive" not in d, "RunAtLoad or KeepAlive")
PY
# platform: guarded macOS-only call -- command -v plutil: Linux has none, so the lint runs on a Mac alone
if command -v plutil > /dev/null 2>&1; then plutil -lint "$T/plist/Library/LaunchDaemons/$M.plist" > /dev/null && pass || fail "plutil -lint refuses $M.plist"; fi
grep -q "<string>$H</string>" "$pl" 2>/dev/null && pass || fail "the daemon's Label is not $H"
grep -q "<string>/Library/PrivilegedHelperTools/$H</string>" "$pl" 2>/dev/null && pass || fail "the daemon does not run /Library/PrivilegedHelperTools/$H"
A=dev.mavergreen.linuxfs.agent
(cd "$T/plist" && gzip -dc < "$comp/Payload" | cpio -id --quiet "./Library/LaunchAgents/$A.plist" 2>/dev/null) && pass || fail "the payload has no $A.plist to extract"
al="$T/plist/Library/LaunchAgents/$A.plist"
grep -q "<string>$A</string>" "$al" 2>/dev/null && pass || fail "the agent's Label is not $A"
grep -q "<string>$LINUXFS_PREFIX/libexec/linuxfs-agent</string>" "$al" 2>/dev/null && pass || fail "the agent does not run libexec/linuxfs-agent"
grep -A1 LimitLoadToSessionType "$al" 2>/dev/null | grep -q "<string>Aqua</string>" && pass || fail "the agent is not limited to the console (Aqua) session"
grep -q "launchctl load.*/Library/LaunchAgents/$A.plist" "$comp/Scripts/postinstall" 2>/dev/null && pass || fail "the postinstall does not load the agent for the console user"
grep -q "launchctl load.*/Library/LaunchDaemons/$H.plist" "$comp/Scripts/postinstall" 2>/dev/null && pass || fail "the postinstall does not load the helper"
grep -q 'needs macfuse\|macfuse.*not installed\|requires macfuse\|macfuse' "$comp/Scripts/preinstall" && pass ||
  fail "the preinstall does not mention macfuse"
grep -q "'5\.5\.0-mavericks\.30'" "$comp/Scripts/preinstall" && pass ||
  fail "the preinstall does not require macfuse 5.5.0-mavericks.30 (the floor, whose volume roots name a parent) or later"
# platform: the preinstall reads macfuse's version with PlistBuddy, which only macOS has
if [ -x /usr/libexec/PlistBuddy ]; then
  for mv in 5.4.9-mavericks.31:refused 5.5.0-mavericks.4:refused 5.5.0-mavericks.29:refused 5.5.0-mavericks.30:accepted 5.5.0-mavericks.100:accepted; do
    ver=${mv%%:*} want=${mv#*:} r="$T/mf-$ver"
    mkdir -p "$r/usr/local/mavergreen/macfuse"
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>version</key><string>%s</string></dict></plist>\n' \
      "$ver" > "$r/usr/local/mavergreen/macfuse/mavergreen.plist"
    ROOT="$r" sh "$comp/Scripts/preinstall" "$pkg" "$r" "$r" "$r" > "$T/pre-$ver.out" 2>&1 || :
    if grep -q 'or newer (installed' "$T/pre-$ver.out"; then got=refused; else got=accepted; fi
    [ "$got" = "$want" ] && pass || fail "the preinstall $got macfuse $ver (want $want): $(cat "$T/pre-$ver.out")"
  done
fi
mkdir -p "$T/vol"
if ROOT="$T/vol" sh "$comp/Scripts/preinstall" "$pkg" "$T/vol" "$T/vol" "$T/vol" > "$T/pre.out" 2>&1; then
  fail "the preinstall accepts a volume without macfuse"
else
  grep -q macfuse "$T/pre.out" && pass || fail "the preinstall's refusal does not name macfuse: $(cat "$T/pre.out")"
fi
# spec: packaging/preflight-hook -- the preinstall refuses a volume without MIP's loader.dylib, naming MIP and its URL,
#       before it unlinks or clears anything; with the loader there it passes
grep -qF 'usr/share/mip/loader.dylib' "$comp/Scripts/preinstall" && pass || fail "the preinstall does not check for MIP's loader.dylib"
mipmsg() { printf 'linuxfs needs MIP (https://mavericksforever.com): /usr/share/mip/loader.dylib is not on %s\n' "$1"; }
preflight() { (set -e; ROOT="$1"; . "$REPO_ROOT/packaging/preflight-hook") > "$T/pf.out" 2> "$T/pf.err"; }
mkdir -p "$T/nomip"
if preflight "$T/nomip"; then fail "preflight_refuses_without_mip: the preflight passes without loader.dylib"
else grep -qxF "$(mipmsg "$T/nomip")" "$T/pf.err" && pass || fail "preflight_refuses_without_mip: stderr is not the MIP message: $(cat "$T/pf.err")"; fi
mkdir -p "$T/withmip/usr/share/mip" && : > "$T/withmip/usr/share/mip/loader.dylib"
preflight "$T/withmip" && pass || fail "preflight_passes_with_mip: the preflight refuses with loader.dylib present: $(cat "$T/pf.err")"
[ ! -s "$T/pf.out" ] && [ ! -s "$T/pf.err" ] && pass || fail "preflight_passes_with_mip: the preflight says something: $(cat "$T/pf.out" "$T/pf.err")"
# platform: the preinstall reads macfuse's version with PlistBuddy, which only macOS has
if [ -x /usr/libexec/PlistBuddy ]; then
  r="$T/kept"
  mkdir -p "$r/usr/local/mavergreen/macfuse" "$r/usr/local/mavergreen/linuxfs/bin"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>version</key><string>%s</string></dict></plist>\n' \
    5.5.0-mavericks.30 > "$r/usr/local/mavergreen/macfuse/mavergreen.plist"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>version</key><string>0.0.1</string></dict></plist>\n' \
    > "$r/usr/local/mavergreen/linuxfs/mavergreen.plist"
  echo old > "$r/usr/local/mavergreen/linuxfs/bin/linuxfs"
  mkdir -p "$r/usr/local/bin"
  printf '#!/bin/sh\necho "mavergreen $*" >> "%s"\n' "$T/kept.mavergreen" > "$r/usr/local/bin/mavergreen"
  chmod 755 "$r/usr/local/bin/mavergreen"; rm -f "$T/kept.mavergreen"
  before="$(cd "$r" && find . | sort && cat usr/local/mavergreen/linuxfs/bin/linuxfs usr/local/mavergreen/linuxfs/mavergreen.plist)"
  if ROOT="$r" sh "$comp/Scripts/preinstall" "$pkg" "$r" "$r" "$r" > "$T/kept.out" 2>&1; then
    fail "preflight_refuses_without_mip_keeps_installed: the preinstall accepts a volume without MIP"
  else
    grep -qxF "$(mipmsg "$r")" "$T/kept.out" && pass || fail "preflight_refuses_without_mip_keeps_installed: no MIP message: $(cat "$T/kept.out")"
  fi
  after="$(cd "$r" && find . | sort && cat usr/local/mavergreen/linuxfs/bin/linuxfs usr/local/mavergreen/linuxfs/mavergreen.plist 2>&1 || :)"
  [ "$before" = "$after" ] && pass || fail "preflight_refuses_without_mip_keeps_installed: the refused install changed the installed linuxfs"
  [ ! -e "$T/kept.mavergreen" ] && pass || fail "preflight_refuses_without_mip_keeps_installed: the refused install ran mavergreen: $(cat "$T/kept.mavergreen")"
fi

# spec: build/fs-bundles.sh, build/stage.sh -- six filesystem bundles DiskArbitration runs, and the .d directory the
#       before-login root path execs; all root:wheel, nothing group- or world-writable (the awk check above)
S=./System/Library/Filesystems
D=./Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.d
names="$(sh "$REPO_ROOT/tests/fsrules-test.sh" --names)" || { echo "FAIL: fsrules-test --names failed" >&2; exit 1; }
[ "$(printf '%s\n' "$names" | wc -l | tr -d ' ')" -eq 6 ] && pass || fail "fsrules-test --names does not give six rows"
! grep -q 'linuxfs_[a-z0-9]*\.fs' "$T/list" && pass || fail "the payload still has a linuxfs_<fs>.fs bundle"
printf '%s\n' "$names" > "$T/names"
while IFS='	' read -r fs ptype bundle ftn pers fsname sub; do
  b=$S/$bundle.fs/Contents
  grep -qxF "$b/Info.plist	100644	0/0" "$T/list" && pass || fail "the payload lacks $b/Info.plist (0644)"
  for prog in $bundle.util mount_$bundle fsck_$bundle; do
    grep -qxF "$b/Resources/$prog	100755	0/0" "$T/list" && pass || fail "the payload lacks $b/Resources/$prog (0755)"
  done
done < "$T/names"
for format in ext4:mke2fs:e2fsck ntfs:mkntfs:ntfsfix f2fs:mkfs.f2fs:fsck.f2fs btrfs:mkfs.btrfs:btrfs apfs:mkapfs:apfsck xfs:mkfs.xfs:; do
  fs=${format%%:*}; formatter=${format#*:}; checker=${formatter#*:}; formatter=${formatter%%:*}
  b=$S/macfuse_$fs.fs/Contents/Resources
  for prog in "newfs_linuxfs_$fs" "$formatter" $checker; do
    grep -qxF "$b/$prog	100755	0/0" "$T/list" && pass || fail "the payload lacks $b/$prog (0755)"
  done
done
grep -qxF "$S/macfuse_apfs.fs/Contents/Resources/apfsprogs-COPYING	100644	0/0" "$T/list" && pass || fail 'APFS license missing from the payload'
grep -qxF "$S/macfuse_btrfs.fs/Contents/Resources/btrfs-progs-COPYING	100644	0/0" "$T/list" && pass || fail 'Btrfs license missing from the payload'
grep -qxF "$S/macfuse_f2fs.fs/Contents/Resources/f2fs-tools-COPYING	100644	0/0" "$T/list" && pass || fail 'F2FS license missing from the payload'
for n in xfsprogs-COPYING xfsprogs-COPYING.LIB; do
  grep -qxF "$S/macfuse_xfs.fs/Contents/Resources/$n	100644	0/0" "$T/list" && pass || fail "XFS license $n missing from the payload"
done
[ "$(grep -o "^$S/[^/]*\.fs/" "$T/list" | sort -u | tr '\n' ' ')" = "$(printf '%s\n' "$names" | cut -f3 | sort | sed "s|^|$S/|; s|\$|.fs/|" | tr '\n' ' ')" ] && pass ||
  fail "the payload's bundles are not exactly the six macfuse_<fs>.fs"
# spec: tools/mip-diskutility, build/stage.sh -- Disk Utility MIP bundle under /usr/share/mip/Bundles, root:wheel
MIP=./usr/share/mip/Bundles/LinuxFSDiskUtility.bundle/Contents
for e in "$MIP/Info.plist	100644	0/0" "$MIP/MacOS/LinuxFSDiskUtility	100755	0/0"; do
  grep -qxF "$e" "$T/list" && pass || fail "the payload lacks: $e"
done
mkdir -p "$T/mip"; (cd "$T/mip" && gzip -dc < "$comp/Payload" | cpio -id --quiet "$MIP/Info.plist" 2>/dev/null) && pass || fail "cannot extract $MIP/Info.plist from the payload"
py - "$T/mip/$MIP/Info.plist" <<'PY' && pass || fail "LinuxFSDiskUtility.bundle Info.plist is wrong"
from __future__ import print_function
import plistlib, sys
d = (plistlib.load if hasattr(plistlib, "load") else plistlib.readPlist)(open(sys.argv[1], "rb"))
def need(c, m):
    if not c: print(m, file=sys.stderr); sys.exit(1)
need(d["CFBundleIdentifier"] == "dev.mavergreen.linuxfs.mip.diskutility", "CFBundleIdentifier")
need(d["CFBundlePackageType"] == "BNDL", "CFBundlePackageType")
need(d["NSPrincipalClass"] == "LinuxFSDiskUtility", "NSPrincipalClass")
need(d["CFBundleExecutable"] == "LinuxFSDiskUtility", "CFBundleExecutable")
need(d["MIPBundleNames"] == ["com.apple.DiskUtility"], "MIPBundleNames %r" % d["MIPBundleNames"])
PY
# platform: guarded macOS-only call -- command -v plutil: Linux has none, so the lint runs on a Mac alone
if command -v plutil > /dev/null 2>&1; then plutil -lint "$T/mip/$MIP/Info.plist" > /dev/null && pass || fail "plutil -lint refuses LinuxFSDiskUtility.bundle Info.plist"; fi
# spec: build/package.sh -- the fs-bundles test hook must not leak into a shipping build
if LINUXFS_TEST_EXTRA_FSTYPENAME=ext2 sh "$REPO_ROOT/build/package.sh" --stage "$T/stage" --version "$V" --out "$T/dist-hook" > "$T/hook.out" 2>&1; then
  fail "package.sh builds with LINUXFS_TEST_EXTRA_FSTYPENAME set"
else
  grep -q LINUXFS_TEST_EXTRA_FSTYPENAME "$T/hook.out" && pass || fail "package.sh's refusal does not name LINUXFS_TEST_EXTRA_FSTYPENAME: $(cat "$T/hook.out")"
fi
# spec: tests/lib/mutants.py -- a build with a fault put in carries the string LINUXFS_MUTANT, in a program or a script, and is never packaged
for f in libexec/lklfuse bin/linuxfs; do
  rm -rf "$T/stage-mutant"; cp -Rp "$T/stage" "$T/stage-mutant"; printf '\317\372\355\376\0LINUXFS_MUTANT some-fault\0' >> "$T/stage-mutant$LINUXFS_PREFIX/$f"
  if sh "$REPO_ROOT/build/package.sh" --stage "$T/stage-mutant" --version "$V" --out "$T/dist-mutant" > "$T/mutant.out" 2>&1; then fail "package.sh packages a mutant's $f"
  else grep -q "LINUXFS_MUTANT.*$f" "$T/mutant.out" && pass || fail "package.sh does not say that $f is a mutant's: $(cat "$T/mutant.out")"; fi
done
rm -rf "$T/stage-mutant"
for prog in lklfuse linuxfs linuxfs-probe linuxfs-open linuxfs-volicon; do
  grep -qxF "$D/$prog	100755	0/0" "$T/list" && pass || fail "the payload lacks $D/$prog (0755)"
done
# spec: docs/DETAILS.md "Volume icon" -- Tux, for the postinstall's linuxfs-volicon, root's like the program that reads it
grep -qxF "$D/tux.png	100644	0/0" "$T/list" && pass || fail "the payload lacks $D/tux.png (0644)"
# spec: art/README -- Simon Budig's terms for the drawing: "redistribution is free but has to include this README/Copyright notice", so it goes beside it
grep -qxF "$D/tux.README	100644	0/0" "$T/list" && pass || fail "the payload lacks $D/tux.README (0644), Tux's copyright notice"
mkdir -p "$T/tuxr"; (cd "$T/tuxr" && gzip -dc < "$comp/Payload" | cpio -id --quiet "$D/tux.README" 2>/dev/null) && pass || fail "cannot extract $D/tux.README from the payload"
{ tr '\n' ' ' < "$T/tuxr/$D/tux.README"; } 2>/dev/null | grep -q 'These drawings are copyrighted by Larry Ewing and Simon Budig (penguin-variant.sk also by Anja Gerwinski), redistribution is free but has to include this README/Copyright notice.' && pass ||
  fail "$D/tux.README does not carry Simon Budig's README/Copyright notice"
grep -q 'lewing@isc.tamu.edu.*The GIMP' "$T/tuxr/$D/tux.README" 2>/dev/null && pass || fail "$D/tux.README does not credit Larry Ewing and The GIMP"
n="$(grep -c "^$D/" "$T/list" || :)"
[ "$n" -eq 7 ] && pass || fail "$D holds $n entries, not five programs, Tux and its notice"
# spec: docs/DETAILS.md "Volume icon" -- no Apple artwork and no composite in the pkg: each Mac makes its own from its own External.icns
! grep -q '\.icns	' "$T/list" && pass || fail "the payload has an .icns: $(grep '\.icns	' "$T/list" | tr '\n' ' ')"
mkdir -p "$T/bundles"; (cd "$T/bundles" && gzip -dc < "$comp/Payload" | cpio -id --quiet "$S/*") && pass || fail "the payload's bundles under $S do not extract"
while IFS='	' read -r fs ptype bundle ftn pers fsname sub; do
  ip="$T/bundles/System/Library/Filesystems/$bundle.fs/Contents/Info.plist"
  py - "$ip" "$fs" "$bundle" "$pers" "$fsname" "$sub" "$V" <<'PY' && pass || fail "$bundle.fs/Contents/Info.plist is wrong"
from __future__ import print_function
import plistlib, sys
ip, fs, bundle, pers, fsname, sub, v = sys.argv[1:8]
d = (plistlib.load if hasattr(plistlib, "load") else plistlib.readPlist)(open(ip, "rb"))
def need(c, m):
    if not c: print(m, file=sys.stderr); sys.exit(1)
need(d["CFBundleIdentifier"] == "dev.mavergreen.linuxfs." + fs, "CFBundleIdentifier")
need(d["CFBundleName"] == bundle, "CFBundleName is %r, want %s" % (d["CFBundleName"], bundle))
need(d["CFBundleShortVersionString"] == v and d["CFBundleVersion"] == v, "version")
need(list(d["FSPersonalities"]) == [pers], "personality is %r, want %s" % (list(d["FSPersonalities"]), pers))
p = d["FSPersonalities"][pers]
need(p["FSMountExecutable"] == "mount_" + bundle, "FSMountExecutable")
need(p["FSName"] == fsname, "FSName is %r, want %s" % (p["FSName"], fsname))
need(p["FSSubType"] == int(sub), "FSSubType is %r, want %s" % (p["FSSubType"], sub))
# spec: tools/fs.c fsck -- First Aid's keys on every bundle with a checker (all but xfs), and only those four
first_aid = {"FSVerificationExecutable": "fsck_" + bundle, "FSVerificationArguments": "-n",
             "FSRepairExecutable": "fsck_" + bundle, "FSRepairArguments": "-y"}
for k in p:
    if k.startswith(("FSVerification", "FSRepair", "FSLive", "FSXML")):
        need(fs != "xfs" and first_aid.get(k) == p[k], "unexpected First Aid key %s = %r" % (k, p[k]))
need(fs == "xfs" or all(k in p for k in first_aid), "First Aid keys missing on " + fs)
masks = {"ext4": "Linux", "ntfs": "Windows_NTFS",
         "apfs": "7C3457EF-0000-11AA-AA11-00306543ECAC",
         "btrfs": "Linux",
         "f2fs": "Linux",
         "xfs": "Linux"}
mins = {"ext4": 16777216, "ntfs": 16777216, "f2fs": 134217728, "btrfs": 268394496, "apfs": 268394496, "xfs": 314572800}
if fs in masks:
    need(p["FSFormatExecutable"] == "newfs_linuxfs_" + fs, "FSFormatExecutable")
    need(p["FSFormatArguments"] == "" and p["FSFormatContentMask"] == masks[fs], "format arguments or mask")
    need(p["FSFormatMinimumSize"] == mins[fs], "FSFormatMinimumSize %r" % p["FSFormatMinimumSize"])
    need(p["FSFormatMaximumSize"] > 68719476736 and p["FSFormatMaximumSize"] == 17592186044416, "FSFormatMaximumSize %r" % p["FSFormatMaximumSize"])
else:
    need(not any(k.startswith("FSFormat") for k in p), "unexpected format support on " + fs)
mt = d["FSMediaTypes"]
want = {"ntfs": ["EBD0A0A2-B9E5-4433-87C0-68B6B72699C7", "Windows_NTFS", "Partitionless"],
        "apfs": ["7C3457EF-0000-11AA-AA11-00306543ECAC", "Partitionless"]}.get(fs,
        ["0FC63DAF-8483-4772-8E79-3D69D8477DE4", "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7", "Linux", "Apple_UNIX_SVR2", "Partitionless"])
need(sorted(mt) == sorted(want), "FSMediaTypes %r" % sorted(mt))
for m in mt.values():
    need(m["FSProbeExecutable"] == bundle + ".util" and m["FSProbeOrder"] == 900 and m["FSProbeArguments"] == "-p", "probe keys")
PY
  # platform: guarded macOS-only call -- command -v plutil, on the same line
  if command -v plutil > /dev/null 2>&1; then plutil -lint "$ip" > /dev/null && pass || fail "plutil -lint refuses $bundle.fs's Info.plist"; fi
done < "$T/names"
# spec: build/fs-bundles.sh -- a filesystem name over 6 characters (the kernel's fstypename limit) is refused, exit 2
LINUXFS_TEST_EXTRA_FSTYPENAME=squashfs sh "$REPO_ROOT/build/fs-bundles.sh" --version "$V" --out "$T/over" > "$T/over.out" 2>&1 && rc=0 || rc=$?
[ $rc -eq 2 ] && grep -q 'fs-bundles.sh: fstypename squashfs is over 6 characters' "$T/over.out" && pass || fail "a 7-character fstypename is not refused with exit 2 (rc $rc: $(cat "$T/over.out"))"
LINUXFS_TEST_EXTRA_FSTYPENAME=ext2 sh "$REPO_ROOT/build/fs-bundles.sh" --version "$V" --out "$T/six" > /dev/null 2>&1 && pass || fail "a short extra fstypename is refused"
# platform: 10.9's diskarbitrationd ignores SIGTERM, so killall cannot restart it, and it probes a newly installed bundle without a restart
! grep -q 'killall diskarbitrationd' "$comp/Scripts/postinstall" && pass || fail "the postinstall still runs killall diskarbitrationd, which 10.9 ignores"
grep -q 'dscl \. -create /Users/_linuxfs' "$comp/Scripts/postinstall" && pass || fail "the postinstall does not create _linuxfs with dscl"

printf '## Linux Filesystems %s for Mavericks (%s)\n\n### What changed\n\n- Test.\n' "$UP" "$V" > "$T/dist/RELEASE_NOTES.md"
facts="$(sh "$SHIPYARD_SCRIPTS/artifact-facts.sh" "$T/dist" "$V" "$REPO_ROOT")" && pass || fail "artifact-facts could not read the dist"
printf '%s\n' "$facts" | sh "$SHIPYARD_SCRIPTS/check-artifact-conformance.sh" > "$T/conformance" 2>&1 ||
  { grep -v "^conformance: [a-z-]*: \(checked\|no \)" "$T/conformance" >&2; fail "the pkg does not conform"; }

# spec: packaging/postinstall-hook -- _linuxfs is made with dscl from the first ID of 200-400 free as a user and a group; every command
#       is a stub that logs, so this never touches the machine it runs on
mkdir -p "$T/pbin" "$T/ds"
cat > "$T/pbin/dscl" <<'STUB'
#!/bin/sh
ds="$PH_DIR/ds"
case "$*" in
  ". -read /Users/_linuxfs"*) [ -f "$ds/user" ] ;;
  ". -read /Groups/_linuxfs"*) [ -f "$ds/gid" ] && echo "PrimaryGroupID: $(cat "$ds/gid")" ;;
  ". -list /Users"*) cat "$ds/users" ;;
  ". -list /Groups"*) cat "$ds/groups" ;;
  ". -create"*) [ "$*" != ". -create /Users/_linuxfs" ] || : > "$ds/user"; echo "dscl $*" >> "$PH_DIR/calls" ;;
esac
STUB
for c in mkdir chown chmod touch killall launchctl stat pgrep defaults sudo; do
  printf '#!/bin/sh\necho "%s $*" >> "$PH_DIR/calls"\n' "$c" > "$T/pbin/$c"
done
printf '[ "$*" != "-f %%Su /dev/console" ] || echo "${PH_USER:-}"\n' >> "$T/pbin/stat"
printf '[ -z "${PH_LW:-}" ] || echo "$PH_LW"\n' >> "$T/pbin/pgrep"
# spec: packaging/postinstall-hook -- the root helper's migration: a stub that prints what PH_MIGRATED holds, as DOMAIN<TAB>LABEL lines
printf '#!/bin/sh\necho "helper $*" >> "$PH_DIR/calls"\n[ "$*" = --migrate-prefs ] && printf "%%b" "${PH_MIGRATED:-}"\n' > "$T/pbin/helper"
# spec: packaging/postinstall-hook -- linuxfs-volicon is a stub that logs, and fails with PH_VOLICON_FAIL (the real one writes in /System)
printf '#!/bin/sh\necho "volicon $*" >> "$PH_DIR/calls"\n[ -z "${PH_VOLICON_FAIL:-}" ] || { echo "linuxfs-volicon: no" >&2; exit 1; }\n' > "$T/pbin/volicon"
chmod 755 "$T/pbin"/*
run_post() {  # users groups-file-lines gid-or-empty user-exists(1/0)
  rm -f "$T/ds"/* "$T/calls"; : > "$T/calls"
  printf '%s\n' "$1" > "$T/ds/users"; printf '%s\n' "$2" > "$T/ds/groups"
  [ -z "$3" ] || echo "$3" > "$T/ds/gid"
  [ "$4" != 1 ] || : > "$T/ds/user"
  sed -e "s|/Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.helper|$T/pbin/helper|g" \
    -e "s|/Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.d/linuxfs-volicon|$T/pbin/volicon|g" \
    "$REPO_ROOT/packaging/postinstall-hook" > "$T/post.sh"
  PH_DIR="$T" PATH="$T/pbin:$PATH" sh "$T/post.sh" > "$T/post.out" 2>&1
}
want() { grep -qxF "$1" "$T/calls" && pass || fail "postinstall: $2 (no '$1')"; }
run_post "root 0
_x 5" "wheel 0
staff 200" "" 0 && pass || fail "postinstall failed with 200 taken as a group ID"
want "dscl . -create /Users/_linuxfs UniqueID 201" "200 taken as a GID gives 201"
want "dscl . -create /Groups/_linuxfs PrimaryGroupID 201" "the new group gets 201"
want "dscl . -create /Users/_linuxfs PrimaryGroupID 201" "the user's group is 201"
want "dscl . -create /Users/_linuxfs UserShell /usr/bin/false" "UserShell"
want "dscl . -create /Users/_linuxfs NFSHomeDirectory /var/empty" "NFSHomeDirectory"
want "dscl . -create /Users/_linuxfs IsHidden 1" "IsHidden"
want "touch /private/var/db/linuxfs/.created-group" "the made group is marked"
grep -n 'launchctl load' "$T/calls" > /dev/null && pass || fail "postinstall did not load the helper"
# spec: packaging/postinstall-hook -- the postinstall unloads, then load -w's the mount daemon, after the helper
ml=$(grep -nxF "launchctl load -w /Library/LaunchDaemons/$M.plist" "$T/calls" | cut -d: -f1)
mu=$(grep -nxF "launchctl unload /Library/LaunchDaemons/$M.plist" "$T/calls" | cut -d: -f1)
hl=$(grep -nxF "launchctl load -w /Library/LaunchDaemons/$H.plist" "$T/calls" | cut -d: -f1)
test -n "$ml" && test -n "$mu" && test -n "$hl" && test "$hl" -lt "$mu" && test "$mu" -lt "$ml" && pass ||
  fail "postinstall does not unload, then load -w, the mount daemon after the helper (helper $hl, unload $mu, load $ml)"
run_post "root 0" "wheel 0" 250 0 && pass || fail "postinstall failed with the group already there"
! grep -q 'create /Groups/_linuxfs' "$T/calls" && pass || fail "postinstall remade an existing _linuxfs group"
want "dscl . -create /Users/_linuxfs PrimaryGroupID 250" "the existing group is reused"
! grep -q 'touch ' "$T/calls" && pass || fail "postinstall marked a group it did not make"
run_post "$(seq 200 400 | sed 's/^/u /')" "wheel 0" "" 0 && pass || fail "postinstall failed with the range full"
grep -q 'no free user ID' "$T/post.out" && pass || fail "postinstall does not warn when 200-400 is full"
! grep -q 'create /Users' "$T/calls" && pass || fail "postinstall made a user with the range full"
want "launchctl load -w /Library/LaunchDaemons/$M.plist" "the install continues when the range is full"
run_post "root 0" "wheel 0" 250 1 && pass || fail "postinstall failed with _linuxfs there"
! grep -q 'dscl . -create' "$T/calls" && pass || fail "postinstall changed an existing _linuxfs"
# spec: packaging/postinstall-hook -- the old Ignore:<LABEL> preferences become /etc/fstab noauto entries through the root
#       helper (--migrate-prefs: it reads the plists and writes fstab itself); each converted key is deleted from its domain,
#       the user's as the user, and Automount from both; what the helper did not convert stays
grep -q 'dev.mavergreen.linuxfs.helper --migrate-prefs' "$REPO_ROOT/packaging/postinstall-hook" && pass || fail "the postinstall does not migrate Ignore:<LABEL> to /etc/fstab"
PH_USER=alice PH_MIGRATED='user\tmy data\nmachine\told\tone\n' run_post "root 0" "wheel 0" 250 1 && pass || fail "postinstall failed migrating preferences"
want "helper --migrate-prefs" "the migration runs the helper"
want "sudo -u alice defaults delete dev.mavergreen.linuxfs Ignore:my data" "a converted user key is deleted as the user"
want "defaults delete /Library/Preferences/dev.mavergreen.linuxfs Ignore:old	one" "a converted machine key is deleted, whole (a tab in it)"
want "defaults delete /Library/Preferences/dev.mavergreen.linuxfs Automount" "Automount is deleted from the machine's domain"
want "sudo -u alice defaults delete dev.mavergreen.linuxfs Automount" "and from the user's"
[ "$(grep -c 'defaults delete' "$T/calls")" = 4 ] && pass || fail "postinstall deleted keys the helper did not convert: $(grep 'defaults delete' "$T/calls" | tr '\n' '|')"
tail -n 1 "$T/calls" | grep -q "^volicon .*/macfuse_apfs.fs/Contents/Resources/linuxfs.icns$" && pass || fail "postinstall stops short after the migration: $(tail -n 1 "$T/calls")"
# spec: packaging/postinstall-hook -- with the user logged in, their keys go through their session (launchctl bsexec to the
#       loginwindow, as for the agent), so their cfprefsd sees it; and the migration runs before the agent is (re)loaded, whose
#       start tells of the Ignore:<LABEL> keys still there
PH_LW=88 PH_USER=alice PH_MIGRATED='user\tmy data\n' run_post "root 0" "wheel 0" 250 1 && pass || fail "postinstall failed migrating in a session"
want "launchctl bsexec 88 sudo -u alice defaults delete dev.mavergreen.linuxfs Ignore:my data" "a converted user key is deleted in the user's session"
want "launchctl bsexec 88 sudo -u alice defaults delete dev.mavergreen.linuxfs Automount" "and Automount in the user's session"
! grep -q '^sudo -u alice defaults' "$T/calls" && pass || fail "postinstall deleted the user's keys outside their session: $(grep '^sudo' "$T/calls" | tr '\n' '|')"
mig=$(grep -n 'helper --migrate-prefs' "$T/calls" | cut -d: -f1); agl=$(grep -n 'launchctl bsexec 88 .*launchctl load .*agent.plist' "$T/calls" | cut -d: -f1)
[ -n "$mig" ] && [ -n "$agl" ] && [ "$mig" -lt "$agl" ] && pass || fail "postinstall loads the agent before the migration (migrate line $mig, agent load line $agl)"
[ "$(grep -n 'Ignore:my data' "$T/calls" | cut -d: -f1)" -lt "$agl" ] && pass || fail "postinstall loads the agent before deleting the converted keys"
PH_USER=root run_post "root 0" "wheel 0" 250 1 && pass || fail "postinstall failed with root at the console"
! grep -q 'sudo -u' "$T/calls" && pass || fail "postinstall ran defaults as root for the user's domain"
# spec: packaging/postinstall-hook -- each bundle's linuxfs.icns, made from this Mac's External.icns and the pkg's Tux,
#       as its last step; a failure is said and the install goes on (the volumes keep macFUSE's icon)
EXT=/System/Library/Extensions/IOStorageFamily.kext/Contents/Resources/External.icns
TUXP=/Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.d/tux.png
run_post "root 0" "wheel 0" 250 1 && pass || fail "postinstall failed making the volume icons"
while IFS='	' read -r fs ptype bundle rest; do
  want "volicon $EXT $TUXP /System/Library/Filesystems/$bundle.fs/Contents/Resources/linuxfs.icns" "the volume icon for $bundle"
done < "$T/names"
[ "$(grep -c '^volicon ' "$T/calls")" = 6 ] && pass || fail "postinstall made $(grep -c '^volicon ' "$T/calls") volume icons, not six"
tail -n 1 "$T/calls" | grep -q "^volicon .*/macfuse_apfs.fs/Contents/Resources/linuxfs.icns$" && pass || fail "the volume icons are not the postinstall's last step: $(tail -n 1 "$T/calls")"
PH_VOLICON_FAIL=1 run_post "root 0" "wheel 0" 250 1 && pass || fail "postinstall fails when a volume icon cannot be made"
[ "$(grep -c "^linuxfs: could not make the volume icon .*/Contents/Resources/linuxfs.icns" "$T/post.out")" = 6 ] && pass ||
  fail "postinstall does not say, once per bundle, that a volume icon could not be made: $(cat "$T/post.out")"
grep -qF 'linuxfs-volicon: no' "$T/post.out" && pass || fail "postinstall hides linuxfs-volicon's own reason"
tail -n 1 "$T/calls" | grep -q "^volicon .*/macfuse_apfs.fs/Contents/Resources/linuxfs.icns$" && pass || fail "postinstall stops short when a volume icon cannot be made: $(tail -n 1 "$T/calls")"

mkdir -p "$T/bin"
# spec: packaging/pre-uninstall -- it deletes _linuxfs and its home: dscl and rm are stubs that only log, so this never touches the machine it runs on
printf '#!/bin/sh\necho "dscl $*" >> "%s/acct.calls"\n' "$T" > "$T/bin/dscl"
printf '#!/bin/sh\necho "rm $*" >> "%s/acct.calls"\n' "$T" > "$T/bin/rm"
printf '#!/bin/sh\necho "rmdir $*" >> "%s/acct.calls"\n' "$T" > "$T/bin/rmdir"
printf '#!/bin/sh\n[ -f "%s/created-group" ]\n' "$T" > "$T/bin/ls"
chmod 755 "$T/bin/dscl" "$T/bin/rm" "$T/bin/rmdir" "$T/bin/ls"; : > "$T/acct.calls"
printf '#!/bin/sh\nprintf "%%s\\n" "  PID COMMAND" "  412 %s/libexec/lklfuse -f -o type=ext4 /dev/fd/3 /Volumes/data"\n' "$LINUXFS_PREFIX" > "$T/bin/ps"
chmod 755 "$T/bin/ps"
# spec: packaging/pre-uninstall -- the helper's --noauto-remove-all is a stub that logs (the real one would edit this machine's /etc/fstab)
printf '#!/bin/sh\necho "helper $*" >> "%s/launchctl.calls"\n' "$T" > "$T/bin/helper"; chmod 755 "$T/bin/helper"
# spec: packaging/pre-uninstall -- pre-uninstall's lock directory is LINUXFS_PKG_TEST_LOCKDIR here (as tests/fs-test.sh's is LINUXFS_FS_TEST_LOCKDIR), owned by this
#       user rather than root, its wait is LINUXFS_PKG_TEST_WAIT seconds when set, and the mount daemon it looks for in ps is
#       under the test root; the shipped script holds only the real values, which a root-run script may not take from the
#       environment. launchctl is a stub from the first run on.
LINUXFS_PKG_TEST_LOCKDIR="$T/locks"
R="$T/root/Library/PrivilegedHelperTools/$M"
sed -e "s|/Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.helper|$T/bin/helper|g" -e "s|/Library/PrivilegedHelperTools/$M|$R|g" \
  -e "s|^lockdir=/var/db/dev.mavergreen.linuxfs.locks\$|lockdir=$LINUXFS_PKG_TEST_LOCKDIR|" -e "s|^lock_owner=0\$|lock_owner=$(id -u)|" \
  -e 's|^wait_s=30$|wait_s=${LINUXFS_PKG_TEST_WAIT:-30}|' "$REPO_ROOT/packaging/pre-uninstall" > "$T/pre-uninstall"
h="$T/pre-uninstall"
for l in "lockdir=$LINUXFS_PKG_TEST_LOCKDIR" "lock_owner=$(id -u)" 'wait_s=${LINUXFS_PKG_TEST_WAIT:-30}' "mountd=$R"; do
  grep -qxF "$l" "$h" || { echo "FAIL: pre-uninstall has no line $l to stand the test's values in for" >&2; exit 1; }
done
! grep -q '/var/db/dev.mavergreen.linuxfs.locks' "$h" || { echo "FAIL: the test's pre-uninstall still names the real lock directory" >&2; exit 1; }
printf '#!/bin/sh\necho "launchctl $*" >> "%s/launchctl.calls"\n' "$T" > "$T/bin/launchctl"; chmod 755 "$T/bin/launchctl"
printf '#!/bin/sh\n[ "$*" = "-f %%Su /dev/console" ] || exit 1\necho alice\n' > "$T/bin/stat"
chmod 755 "$T/bin/stat"
if PATH="$T/bin:$PATH" MAVERGREEN_ROOT=/ sh "$h" > "$T/u.out" 2>&1; then fail "pre-uninstall allows uninstall while lklfuse runs"
else grep -q /Volumes/data "$T/u.out" && pass || fail "pre-uninstall's refusal does not name the volume: $(cat "$T/u.out")"; fi
printf '#!/bin/sh\nprintf "%%s\\n" "  PID COMMAND" "  412 /Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.d/lklfuse -f -o type=ext4 /dev/fd/3 /Volumes/dd"\n' > "$T/bin/ps"
if PATH="$T/bin:$PATH" MAVERGREEN_ROOT=/ sh "$h" > "$T/u.out" 2>&1; then fail "pre-uninstall allows uninstall while the .d lklfuse runs"
else grep -q /Volumes/dd "$T/u.out" && pass || fail "pre-uninstall's refusal does not name the .d volume: $(cat "$T/u.out")"; fi
! grep -q 'noauto-remove-all' "$T/launchctl.calls" 2>/dev/null && pass || fail "pre-uninstall removed the fstab entries though it refused"
[ ! -s "$T/acct.calls" ] && pass || fail "pre-uninstall touched _linuxfs while a volume was mounted: $(cat "$T/acct.calls")"
PATH="$T/bin:$PATH" MAVERGREEN_ROOT=/Volumes/Other sh "$h" > /dev/null 2>&1 && pass || fail "pre-uninstall refuses for another volume"
printf '#!/bin/sh\necho "  PID COMMAND"\necho "    1 /sbin/launchd"\n' > "$T/bin/ps"
PATH="$T/bin:$PATH" MAVERGREEN_ROOT=/ sh "$h" > /dev/null 2>&1 && pass || fail "pre-uninstall refuses with nothing mounted"
grep -q "launchctl unload.*/Library/LaunchDaemons/$H.plist" "$T/launchctl.calls" 2>/dev/null && pass || fail "pre-uninstall does not unload the helper"
# spec: packaging/pre-uninstall -- linuxfs's /etc/fstab noauto lines go with it (the helper's --noauto-remove-all, as root),
#       before the helper is unloaded
grep -qx "helper --noauto-remove-all" "$T/launchctl.calls" && pass || fail "pre-uninstall does not remove linuxfs's /etc/fstab entries"
[ "$(grep -n 'helper --noauto-remove-all' "$T/launchctl.calls" | cut -d: -f1)" -lt "$(grep -n "launchctl unload.*$H.plist" "$T/launchctl.calls" | cut -d: -f1)" ] && pass ||
  fail "pre-uninstall removes the fstab entries after unloading the helper"
grep -q 'dev.mavergreen.linuxfs.helper --noauto-remove-all' "$REPO_ROOT/packaging/pre-uninstall" && pass || fail "pre-uninstall does not run the installed helper's --noauto-remove-all"
printf '#!/bin/sh\ncase "$*" in "-u _linuxfs") exit 0 ;; esac\necho 77\n' > "$T/bin/pgrep"; chmod 755 "$T/bin/pgrep"; : > "$T/launchctl.calls"; : > "$T/acct.calls"
PATH="$T/bin:$PATH" MAVERGREEN_ROOT=/ sh "$h" > "$T/u.out" 2>&1 && pass || fail "pre-uninstall refuses with only _linuxfs processes"
grep -q '_linuxfs' "$T/u.out" && pass || fail "pre-uninstall says nothing when a _linuxfs process keeps the account"
! grep -vE 'linuxfs\.icns$|^rm -rf /usr/share/mip/Bundles/LinuxFSDiskUtility\.bundle$|^rmdir /usr/share/mip(/Bundles)?$' "$T/acct.calls" | grep -q . && pass || fail "pre-uninstall deleted _linuxfs while a process runs as it: $(cat "$T/acct.calls")"
printf '#!/bin/sh\ncase "$*" in "-u _linuxfs") exit 1 ;; esac\necho 77\n' > "$T/bin/pgrep"; : > "$T/acct.calls"
PATH="$T/bin:$PATH" MAVERGREEN_ROOT=/ sh "$h" > /dev/null 2>&1 && pass || fail "pre-uninstall refuses with nothing running as _linuxfs"
for c in "dscl . -delete /Users/_linuxfs" "rm -rf /private/var/db/linuxfs"; do
  grep -qxF "$c" "$T/acct.calls" 2>/dev/null && pass || fail "pre-uninstall did not run: $c"
done
# spec: packaging/pre-uninstall -- the volume icons the postinstall made are not in the pkg's receipt, so they go here, with the bundles
while IFS='	' read -r fs ptype bundle rest; do
  grep -qxF "rm -f /System/Library/Filesystems/$bundle.fs/Contents/Resources/linuxfs.icns" "$T/acct.calls" && pass ||
    fail "pre-uninstall does not remove $bundle.fs's linuxfs.icns"
done < "$T/names"
for c in "rm -rf /usr/share/mip/Bundles/LinuxFSDiskUtility.bundle" "rmdir /usr/share/mip/Bundles" "rmdir /usr/share/mip"; do
  grep -qxF "$c" "$T/acct.calls" && pass || fail "pre-uninstall did not run: $c"
done
! grep -q 'Groups/_linuxfs' "$T/acct.calls" && pass || fail "pre-uninstall deleted a _linuxfs group the postinstall did not make"
: > "$T/created-group"; : > "$T/acct.calls"
PATH="$T/bin:$PATH" MAVERGREEN_ROOT=/ sh "$h" > /dev/null 2>&1 && pass || fail "pre-uninstall refuses with the group marker"
grep -qxF "dscl . -delete /Groups/_linuxfs" "$T/acct.calls" && pass || fail "pre-uninstall kept the group the postinstall made"
rm -f "$T/created-group"
: > "$T/launchctl.calls"
PATH="$T/bin:$PATH" MAVERGREEN_ROOT=/ sh "$h" > /dev/null 2>&1
grep -qxF 'launchctl bsexec 77 sudo -u alice launchctl unload -S Aqua /Library/LaunchAgents/dev.mavergreen.linuxfs.agent.plist' "$T/launchctl.calls" && pass ||
  fail "pre-uninstall does not unload the agent in the console session"

# spec: packaging/pre-uninstall -- pre-uninstall unloads the mount daemon first, waits (polling each second,
#       30 s at most) while a request already runs -- a mountd process by its full path, one of the six mount_macfuse_<fs>, or a
#       disk's lock held, probed with a shared non-blocking flock in a directory that is root's (here: this user's), 0700 and not
#       a symlink -- then checks lklfuse; if a request still runs or the check refuses, it loads mountd again and exits 1.
#       Only root's processes count, by both effective and real uid (argv[0] is anyone's to choose, and a setuid-root
#       program anyone starts has euid 0). ps prints $T/ps.out, UID RUID COMMAND per line, printing the columns asked for (uid=
#       alone, uid= and ruid=, or command= alone, as the lklfuse check asks), and fails with PS_FAIL set; the lock
#       holders are perl, each bounded by its own sleep, waited for (bounded) to hold before a run. launchctl's load fails with
#       LAUNCHCTL_LOAD_FAIL set.
cat > "$T/bin/ps" <<STUB
#!/bin/sh
test -z "\${PS_FAIL:-}" || exit 1
case "\$*" in *ruid=*) cat "$T/ps.out" ;; *uid=*) sed 's/^\([0-9]*\) [0-9]* /\1 /' "$T/ps.out" ;; *) sed 's/^[0-9]* [0-9]* //' "$T/ps.out" ;; esac
STUB
chmod 755 "$T/bin/ps"
cat > "$T/bin/launchctl" <<STUB
#!/bin/sh
echo "launchctl \$*" >> "$T/launchctl.calls"
case "\$1" in load) test -z "\${LAUNCHCTL_LOAD_FAIL:-}" || exit 1 ;; esac
STUB
chmod 755 "$T/bin/launchctl"
L="$LINUXFS_PKG_TEST_LOCKDIR"
LF="$L/dev.mavergreen.linuxfs.mount.disk9.lock"
UNL="launchctl unload /Library/LaunchDaemons/$M.plist"
REL="launchctl load -w /Library/LaunchDaemons/$M.plist"
holder() {  # LOCK_EX|LOCK_SH SECONDS FILE: holds FILE's flock for SECONDS in the background; holder_pid is its pid
  rm -f "$T/held"
  perl -MFcntl=:DEFAULT,:flock -e 'sysopen(F, $ARGV[2], O_RDWR|O_CREAT, 0600) or die "open: $!"; flock(F, $ARGV[0] eq "LOCK_EX" ? LOCK_EX : LOCK_SH) or die "flock: $!";
    open(R, ">", $ARGV[3]) and close R; sleep $ARGV[1]' "$1" "$2" "$3" "$T/held" &
  holder_pid=$!
  n=0; while ! test -f "$T/held" && test $n -lt 50; do sleep 0.1; n=$((n + 1)); done
  test -f "$T/held" && pass || fail "the test's $1 holder of $3 never held it"
}
holder_gone() {  # waits, bounded at 10 s, for the holder to end
  n=0; while kill -0 "$holder_pid" 2>/dev/null && test $n -lt 100; do sleep 0.1; n=$((n + 1)); done
  kill "$holder_pid" 2>/dev/null || :; wait "$holder_pid" 2>/dev/null || :
}
uninst() {  # runs pre-uninstall with fresh logs; rc in urc
  : > "$T/launchctl.calls"; : > "$T/acct.calls"
  PATH="$T/bin:$PATH" MAVERGREEN_ROOT=/ sh "$h" > "$T/u.out" 2>&1 && urc=0 || urc=$?
}
reloaded() { grep -qxF "$REL" "$T/launchctl.calls"; }
under_way() {  # CASE: refused with a reload of mountd after the unload, exit 1, "a mount is under way", nothing removed
  test "$urc" -eq 1 && pass || fail "pre-uninstall exits $urc, not 1, $1"
  test "$(sed -n 1p "$T/launchctl.calls")" = "$UNL" && pass || fail "pre-uninstall's first call is not mountd's unload, $1: $(sed -n 1p "$T/launchctl.calls")"
  test "$(grep -nxF "$REL" "$T/launchctl.calls" | cut -d: -f1)" = 2 && pass || fail "pre-uninstall does not load mountd again, at once, $1: $(tr '\n' '|' < "$T/launchctl.calls")"
  grep -q 'a mount is under way' "$T/u.out" && pass || fail "pre-uninstall does not say a mount is under way, $1: $(cat "$T/u.out")"
  ! grep -q "$H.plist\|noauto-remove-all" "$T/launchctl.calls" && pass || fail "pre-uninstall went on, $1: $(tr '\n' '|' < "$T/launchctl.calls")"
  test ! -s "$T/acct.calls" && pass || fail "pre-uninstall removed things, $1: $(tr '\n' '|' < "$T/acct.calls")"
}
went_on() {  # CASE: uninstalled, mountd unloaded first and never reloaded
  test "$urc" -eq 0 && pass || fail "pre-uninstall refuses ($urc), $1: $(cat "$T/u.out")"
  test "$(sed -n 1p "$T/launchctl.calls")" = "$UNL" && pass || fail "pre-uninstall's first call is not mountd's unload, $1: $(sed -n 1p "$T/launchctl.calls")"
  ! reloaded && pass || fail "pre-uninstall loaded mountd again, $1"
  grep -q "launchctl unload /Library/LaunchDaemons/$H.plist" "$T/launchctl.calls" && pass || fail "pre-uninstall did not unload the helper, $1"
}
mkdir -m 700 "$L"; : > "$LF"; chmod 600 "$LF"
printf '%s\n' "0 0 /sbin/launchd" > "$T/ps.out"
uninst; went_on "with nothing running"
grep -qxF "rm -rf $L" "$T/acct.calls" && pass || fail "pre-uninstall does not remove the lock directory once no lock is held: $(tr '\n' '|' < "$T/acct.calls")"
printf '%s\n' "0 0 /sbin/launchd" "77 77 $LINUXFS_PREFIX/libexec/lklfuse -f -o type=ext4 /dev/fd/3 /Volumes/data" > "$T/ps.out"
uninst
test "$urc" -eq 1 && pass || fail "pre-uninstall exits $urc with an lklfuse running, not 1"
test "$(sed -n 1p "$T/launchctl.calls")" = "$UNL" && test "$(sed -n 2p "$T/launchctl.calls")" = "$REL" && pass ||
  fail "pre-uninstall with an lklfuse running does not unload mountd, then load it again: $(tr '\n' '|' < "$T/launchctl.calls")"
grep -q /Volumes/data "$T/u.out" && pass || fail "pre-uninstall's refusal does not name the volume with mountd: $(cat "$T/u.out")"
! grep -qF "rm -rf $L" "$T/acct.calls" && pass || fail "pre-uninstall removed the lock directory though it refused"
printf '%s\n' "0 0 /sbin/launchd" > "$T/ps.out"
holder LOCK_EX 3 "$LF"
uninst
! kill -0 "$holder_pid" 2>/dev/null && pass || fail "pre-uninstall did not wait for an exclusive lock's holder to let go"
went_on "once a held lock is let go"
holder_gone
holder LOCK_SH 6 "$LF"
uninst
kill -0 "$holder_pid" 2>/dev/null && pass || fail "pre-uninstall waited for a shared lock's holder (its probe is not LOCK_SH)"
went_on "with a shared lock held"
holder_gone
for p in /System/Library/Filesystems/macfuse_ext4.fs/Contents/Resources/mount_macfuse_ext4 "$R"; do
  printf '%s\n' "0 0 /sbin/launchd" "0 0 $p -o rdonly disk9 /Volumes/x" > "$T/ps.out"
  LINUXFS_PKG_TEST_WAIT=2; export LINUXFS_PKG_TEST_WAIT
  uninst; under_way "while ${p##*/} runs"
  # spec: packaging/pre-uninstall -- the same command line as another user's is not a request: it goes on at once
  printf '%s\n' "0 0 /sbin/launchd" "501 501 $p -o rdonly disk9 /Volumes/x" > "$T/ps.out"
  uninst; went_on "with ${p##*/} running as uid 501, not root"
  # spec: packaging/pre-uninstall -- a setuid-root program a user started under that name (euid 0, ruid 501) is not a request either
  printf '%s\n' "0 0 /sbin/launchd" "0 501 $p -o rdonly disk9 /Volumes/x" > "$T/ps.out"
  uninst; went_on "with ${p##*/} running as euid 0 but ruid 501"
  unset LINUXFS_PKG_TEST_WAIT
done
# spec: packaging/pre-uninstall -- a reload of mountd that fails is said, and the refusal still exits non-zero
printf '%s\n' "0 0 /sbin/launchd" "0 0 $R" > "$T/ps.out"
LINUXFS_PKG_TEST_WAIT=1 LAUNCHCTL_LOAD_FAIL=1; export LINUXFS_PKG_TEST_WAIT LAUNCHCTL_LOAD_FAIL
uninst
test "$urc" -ne 0 && pass || fail "pre-uninstall exits 0 though a mount is under way and mountd's reload failed"
grep -q 'could not load the mount daemon again' "$T/u.out" && pass || fail "pre-uninstall does not say mountd's reload failed (a mount under way): $(cat "$T/u.out")"
printf '%s\n' "0 0 /sbin/launchd" "77 77 $LINUXFS_PREFIX/libexec/lklfuse -f -o type=ext4 /dev/fd/3 /Volumes/data" > "$T/ps.out"
uninst
test "$urc" -ne 0 && pass || fail "pre-uninstall exits 0 though a volume is mounted and mountd's reload failed"
grep -q 'could not load the mount daemon again' "$T/u.out" && pass || fail "pre-uninstall does not say mountd's reload failed (a volume mounted): $(cat "$T/u.out")"
unset LINUXFS_PKG_TEST_WAIT LAUNCHCTL_LOAD_FAIL
# spec: packaging/pre-uninstall -- ps failing is said, and fails open: it goes on
PS_FAIL=1; export PS_FAIL
uninst; went_on "with ps failing"
grep -q 'linuxfs: could not list the processes' "$T/u.out" && pass || fail "pre-uninstall does not say it could not list the processes: $(cat "$T/u.out")"
unset PS_FAIL
# spec: packaging/pre-uninstall -- controls: macFUSE's own mount_macfuse, a name outside the six, and a mountd of the same name elsewhere are not linuxfs's requests
printf '%s\n' "0 0 /sbin/launchd" "0 0 /Library/Filesystems/macfuse.fs/Contents/Resources/mount_macfuse -o x y /Volumes/z" \
  "0 0 /usr/local/bin/mount_macfuse_foo /Volumes/w" "0 0 $T/elsewhere/$M" > "$T/ps.out"
LINUXFS_PKG_TEST_WAIT=2; export LINUXFS_PKG_TEST_WAIT
uninst; went_on "with only processes that are not linuxfs's requests"
unset LINUXFS_PKG_TEST_WAIT
printf '%s\n' "0 0 /sbin/launchd" > "$T/ps.out"
# spec: packaging/pre-uninstall -- a FIFO where a lock file goes is skipped, not opened to wait on (O_NONBLOCK, then regular files only)
mkfifo "$L/dev.mavergreen.linuxfs.mount.disk8.lock"
LINUXFS_PKG_TEST_WAIT=2; export LINUXFS_PKG_TEST_WAIT
uninst; went_on "with a FIFO among the lock files"
unset LINUXFS_PKG_TEST_WAIT
# spec: packaging/pre-uninstall -- a lock directory that is not root's alone (here: this user's) 0700, or is a symlink, is skipped, never probed, and kept
mv "$L" "$T/locks.real"; ln -s "$T/locks.real" "$L"
holder LOCK_EX 6 "$T/locks.real/dev.mavergreen.linuxfs.mount.disk9.lock"
uninst
kill -0 "$holder_pid" 2>/dev/null && pass || fail "pre-uninstall probed the locks through a symlinked lock directory"
went_on "with the lock directory a symlink"
grep -q "is not root's own 0700 directory; leaving it" "$T/u.out" && pass || fail "pre-uninstall does not say it skipped a symlinked lock directory: $(cat "$T/u.out")"
! grep -qF "rm -rf $L" "$T/acct.calls" && pass || fail "pre-uninstall removed a symlinked lock directory"
holder_gone
rm -f "$L"; mv "$T/locks.real" "$L"; chmod 755 "$L"
holder LOCK_EX 6 "$LF"
uninst
kill -0 "$holder_pid" 2>/dev/null && pass || fail "pre-uninstall probed the locks in a lock directory of mode 0755"
went_on "with the lock directory 0755"
grep -q "is not root's own 0700 directory; leaving it" "$T/u.out" && pass || fail "pre-uninstall does not say it skipped a lock directory of mode 0755: $(cat "$T/u.out")"
! grep -qF "rm -rf $L" "$T/acct.calls" && pass || fail "pre-uninstall removed a lock directory of mode 0755"
holder_gone

echo "1..$made"
[ "$fails" -eq 0 ] || { echo "package-test: $fails failure(s)" >&2; exit 1; }
