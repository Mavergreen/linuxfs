#!/bin/sh
# platform: host-agnostic
#   usage: ext4-overhead-images.sh DIR
#          Makes tests/fixtures/ext4-overhead's images with Linux's mke2fs, one per layout that changes ext4's overhead count
#          (block size, 64bit, sparse_super and sparse_super2, resize_inode, a journal or none, a journal in extents or in a
#          block map), gzipped, and expected.txt:
#          each image's name, mke2fs's own s_overhead_clusters and the kernel's f_blocks (s_blocks_count less it) in KiB, as
#          dumpe2fs reads them. tests/smoke-mavericks.sh ext4_df_kib must compute the same from the image alone. Linux only.
# spec: tests/smoke-mavericks.sh ext4_df_kib -- mke2fs counts the overhead itself (and records it), independently of the
#       smoke's count, which follows the kernel's ext4_calculate_overhead; agreeing on every layout here is the proof
set -eu
[ "$(uname -s)" = Linux ] || { echo "ext4-overhead-images.sh: needs Linux's mke2fs" >&2; exit 77; }
cd "$1"
: > expected.txt
mk() {  # NAME SIZE MKE2FS-OPTIONS...
  n=$1 s=$2; shift 2
  rm -f "$n.img"; truncate -s "$s" "$n.img"; mke2fs -q -F -t ext4 "$@" "$n.img"
  ov=$(dumpe2fs -h "$n.img" 2> /dev/null | sed -n 's/^Overhead clusters: *//p')
  bc=$(dumpe2fs -h "$n.img" 2> /dev/null | sed -n 's/^Block count: *//p'); bs=$(dumpe2fs -h "$n.img" 2> /dev/null | sed -n 's/^Block size: *//p')
  test -n "$ov" || { echo "ext4-overhead-images.sh: mke2fs recorded no overhead for $n" >&2; exit 1; }
  printf '%s %s %s\n' "$n" "$ov" $(((bc - ov) * bs / 1024)) >> expected.txt
  gzip -9nf "$n.img"
}
mk default-1k 128M
mk blocks-4k 64M -b 4096
mk no-64bit 32M -O ^64bit
mk no-journal 32M -O ^has_journal
mk no-resize-inode 48M -O ^resize_inode
mk no-sparse-super 24M -O ^sparse_super,^resize_inode
mk sparse-super2 96M -O sparse_super2
mk many-groups 200M -b 1024 -g 1024 -N 2048
mk no-extents 32M -O ^extent,^64bit
