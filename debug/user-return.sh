#!/bin/sh
# platform: macOS-only -- ends and restarts a throwaway 10.9 guest's console session (GitHub's runner sets CI; mavericks-vm's user is vagrant)
set -u
[ "$(id -un)" = vagrant ] && [ -x /usr/local/bin/guest-macosx-aqua ] || { echo "only in a mavericks-vm guest"; exit 77; }
q=$1 LW=/Library/Preferences/com.apple.loginwindow AD=/Library/Preferences/SystemConfiguration/autodiskmount
AQ=/usr/local/bin/guest-macosx-aqua MARK=/var/run/com.apple.loginwindow.didRunThisBoot
here=$(cd "$(dirname "$0")" && pwd) out=$(cd "$here/.." && pwd)/out W=/private/tmp/ur; mkdir -p "$out" "$W"
console() { stat -f %Su /dev/console; }
say() { echo "$(date +%T) $*"; }
state() {
  say "== $1"
  echo "  console $(console); who: $(who | tr '\n' ';')"
  echo "  loginwindow: $(ps -axo pid=,user=,lstart=,command= | grep '[l]oginwindow.app' | tr '\n' ';')"
  echo "  aqua --check: $($AQ --check 2>&1 | tr '\n' ' ')"
  for k in autoLoginUser lastUser lastUserName AlwaysAllowAutologin; do echo "  $k: $(sudo -n defaults read $LW $k 2>&1 | tail -n 1)"; done
  echo "  markers: $(ls -lT /var/run/*didRunThisBoot 2>&1 | tr '\n' ';')"
  echo "  kcpassword: $(sudo -n stat -f '%Sp %Su %z bytes' /etc/kcpassword 2>&1)"
}
vols() { mount | grep /Volumes | sed 's/^/  mount: /'; stat -f '  root of %N: %Sp %Su:%Sg' /Volumes/* 2>&1; }
shot() { sudo -n screencapture -x "$out/$q-$1.png" > /dev/null 2>&1 & s=$!; ( sleep 20; sudo -n kill -9 $s ) > /dev/null 2>&1 & wait $s; echo "  screenshot $1: $?"; }
log0=$(wc -l < /var/log/system.log)
logs() { tail -n +$((log0 + 1)) /var/log/system.log | grep -i 'loginwindow\|SecurityAgent\|authorizationhost\|diskarbitrationd' | grep -vi 'kcpassword\|COMMAND=' | tail -n 60 | sed 's/^/  log: /'; log0=$(wc -l < /var/log/system.log); }
logout_like_smoke() {
  sudo -n defaults delete $LW autoLoginUser
  sudo -n killall loginwindow
  i=0; until [ "$(console)" = root ]; do i=$((i + 1)); [ $i -le 30 ] || break; sleep 1; done
  say "logged out: console $(console) after $i s"; sleep 5
}
wait_login() {  # LABEL
  i=0; until $AQ --check > /dev/null 2>&1; do i=$((i + 1)); [ $i -le 90 ] || { say "ANSWER $q/$1: NO login in 90 s"; return 1; }; sleep 1; done
  say "ANSWER $q/$1: LOGGED IN, Aqua with Dock and Finder after about $i s"
}
kick() { sudo -n defaults write $LW autoLoginUser vagrant; sudo -n killall "${1:--TERM}" loginwindow; }
how() {
  case $1 in
    asis) kick ;;
    kill9) kick -KILL ;;
    last) sudo -n defaults write $LW lastUser loggedIn; sudo -n defaults write $LW lastUserName vagrant; kick ;;
    marker) sudo -n rm -f $MARK; kick ;;
    always) sudo -n defaults write $LW AlwaysAllowAutologin -bool true; kick ;;
    typed)
      sudo -n defaults write $LW SHOWFULLNAME -bool true; sudo -n killall loginwindow; sleep 15; shot login-window-before-typing
      p=$(ps -axo pid=,uid=,command= | awk '$2 == 0 && /loginwindow.app/ { print $1; exit }')
      sudo -n launchctl bsexec "$p" /usr/bin/python "$here/type-login.py" vagrant; echo "  type-login.py: $?"
      sudo -n defaults delete $LW SHOWFULLNAME ;;
  esac
}
if [ "$q" = after-reboot ]; then
  state "after the reboot"; vols
  echo "ANSWER reboot: a file in /private/tmp/ur from before: $(ls -l $W 2>&1 | tr '\n' ';')"
  echo "ANSWER reboot: images attached: $(hdiutil info | grep -c '^image-path')"
  exit 0
fi
sw_vers; state "at the start"
hdiutil create -quiet -size 20m -fs HFS+J -volname BEFORE "$W/before.dmg" && hdiutil create -quiet -size 20m -fs HFS+J -volname AFTER "$W/after.dmg"; hdiutil info | grep '^/dev' 
sudo -n defaults write $AD AutomountDisksWithoutUserLogin -bool true
logout_like_smoke; state "logged out"; shot logged-out
say "HFS+ control attached by root before login"; sudo -n hdiutil attach "$W/before.dmg"; sleep 3; vols
[ "$q" != reboot ] || { logs; sudo -n defaults write $LW autoLoginUser vagrant; exit 0; }
won=
for h in $q asis kill9 last marker always typed; do
  [ "$h" != "$q" ] || [ -z "${tried:-}" ] || continue
  say "-- try $h"; how "$h"; tried=1
  if wait_login "$h"; then won=$h; state "after $h"; logs; break; fi
  state "after $h failed"; logs
done
[ -n "$won" ] || { say "ANSWER $q: nothing logged the user in"; exit 1; }
sleep 10; shot returned
say "HFS+ control after the return"; vols
n=$(mount | grep -c 'BEFORE'); say "ANSWER $q: BEFORE is mounted $n time(s)"
$AQ osascript -e 'tell application "Finder" to get name of every disk' < /dev/null | sed 's/^/  Finder sees: /'
f=/Volumes/BEFORE/user-file; if echo hi > $f; then ls -l $f; else say "the user cannot write BEFORE"; fi
hdiutil attach "$W/after.dmg"; sleep 3; vols
for v in AFTER BEFORE; do d=$(mount | sed -n "s|^\(/dev/disk[0-9]*\)[s0-9]* on /Volumes/$v .*|\1|p"); o=$($AQ diskutil eject "$d" 2>&1); say "ANSWER $q: the user's eject of $v ($d): exit $?: $o"; done
say "-- again, 4 times, by $won"; k=0
while [ $k -lt 4 ]; do k=$((k + 1)); logout_like_smoke; how "$won"; wait_login "$won again $k" || state "again $k failed"; done
if [ "$won" = always ]; then sudo -n defaults delete $LW AlwaysAllowAutologin; fi
echo "  managername: $($AQ launchctl managername); agents: $($AQ launchctl list | grep -c .)"
logs; exit 0
