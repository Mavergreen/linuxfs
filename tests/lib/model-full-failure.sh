#!/bin/sh
# platform: Linux host; source this from model-linux.sh or the focused unit test.
# A complete marker means the detached image was checked against its source.
mff_hash() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum
  else shasum -a 256; fi
}
model_unique_fs_args() {
  mff_seen=' '
  for mff_name do
    case $mff_name in ''|*[!A-Za-z0-9-]*) return 1 ;; esac
    case $mff_seen in *" $mff_name "*) return 1 ;; esac
    mff_seen="$mff_seen$mff_name "
  done
}
model_full_paths_fresh() { # FS OUT BUNDLES: prevent stale or overwritten evidence
  [ ! -e "$2/linux-$1-full.log" ] && [ ! -L "$2/linux-$1-full.log" ] &&
    [ ! -e "$3/linux-$1" ] && [ ! -L "$3/linux-$1" ]
}
model_full_cleanup_work() { # WORK: keep original images if any bundle failed
  if [ -f "$1/retain-failed" ]; then
    echo "model-linux.sh: original image and logs kept at $1 after evidence retention failed" >&2
  else
    rm -rf "${1:?}"
  fi
}
model_full_failure() { # FS IMAGE DAEMON CHECKER OPERATIONS DESTINATION REASON
  mff_fs=$1 mff_image=$2 mff_daemon=$3 mff_checker=$4
  mff_operations=$5 mff_destination=$6 mff_reason=$7
  mkdir -p "$mff_destination" || return 1
  mff_bundle=$mff_destination/linux-$mff_fs
  mkdir "$mff_bundle" || return 1 # never replace evidence from another run
  printf '%s\n' "$mff_reason" > "$mff_bundle/reason" || return 1
  gzip -c "$mff_image" > "$mff_bundle/image.img.gz" || return 1
  gzip -t "$mff_bundle/image.img.gz" || return 1
  mff_source_hash=$(mff_hash < "$mff_image") || return 1
  mff_source_hash=${mff_source_hash%% *}
  mff_saved_hash=$(gzip -dc "$mff_bundle/image.img.gz" | mff_hash) || return 1
  mff_saved_hash=${mff_saved_hash%% *}
  [ "$mff_source_hash" = "$mff_saved_hash" ] || return 1
  if [ -f "$mff_daemon" ]; then cp "$mff_daemon" "$mff_bundle/daemon.log" || return 1; fi
  if [ -f "$mff_checker" ]; then cp "$mff_checker" "$mff_bundle/checker.log" || return 1; fi
  if [ -f "$mff_operations" ]; then cp "$mff_operations" "$mff_bundle/operations.log" || return 1; fi
  printf '%s\n' "$mff_source_hash" > "$mff_bundle/image.sha256" || return 1
  : > "$mff_bundle/complete" || return 1
  printf '%s\n' "$mff_bundle"
}
