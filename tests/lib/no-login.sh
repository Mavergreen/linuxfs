# platform: macOS-only -- sourced; a throwaway guest only (LINUXFS_DISPOSABLE_GUEST=1)
#   no_login        ends the console session, so that root's DiskArbitration mounts are then the before-login ones; says what went wrong and is not 0
#   restore_login   gives back the automatic login it took away
# spec: tests/smoke-mavericks.sh "before login" -- how the smoke gets a Mac with nobody at the console: loginwindow, ended with no
#       automatic login, shows the login window
LW=/Library/Preferences/com.apple.loginwindow oldauto=
restore_login() { [ -z "$oldauto" ] || sudo -n defaults write "$LW" autoLoginUser "$oldauto"; oldauto=; }
no_login() {
  [ "${LINUXFS_DISPOSABLE_GUEST:-0}" = 1 ] || { echo "it ends the console session: only where LINUXFS_DISPOSABLE_GUEST=1 -- skipping"; exit 77; }
  sudo -n true || { echo "not ok 1 - it needs sudo without a password"; return 1; }
  oldauto=$(sudo -n defaults read "$LW" autoLoginUser 2> /dev/null)
  sudo -n defaults delete "$LW" autoLoginUser 2> /dev/null
  sudo -n killall loginwindow
  i=0; until [ "$(stat -f %Su /dev/console)" = root ]; do i=$((i + 1)); [ $i -le 30 ] || { echo "not ok 1 - the console is still $(stat -f %Su /dev/console)'s after 30 s"; return 1; }; sleep 1; done
}
