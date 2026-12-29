# platform: host-agnostic
listing_args() {
  seen=" "
  for arg in "$@"; do
    case $arg in ext4|btrfs|xfs|f2fs|ntfs|exfat|vfat|apfs) ;; *) return 1 ;; esac
    case "$seen" in *" $arg "*) return 1 ;; esac
    seen="$seen$arg "
  done
}
checked_listing() {
  tap=$(mktemp "$W/child.XXXXXX") || return 1
  status=0
  "$@" > "$tap" 2>&1 || status=$?
  awk '
    /^#/ { print "# " $0; next }
    /^(not )?ok [0-9]+ - / {
      ++n
      if (plan || /^not/ || tolower($0) ~ /#[[:space:]]*(skip|todo)([[:space:]]|$)/ || ($1 == "ok" ? $2 : $3) != n) bad = 1
      print; next
    }
    /^1\.\.[1-9][0-9]*$/ { if (plan || substr($0,4) != n) bad = 1; plan = 1; next }
    { print "# " $0; bad = 1 }
    END { exit (bad || !plan) }' "$tap" && [ "$status" = 0 ] && return 0
  echo "not ok - listing.py exited $status or gave incomplete TAP"
  [ "$status" != 124 ] || return 124
  return 1
}
