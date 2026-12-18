#!/usr/bin/env python3
# platform: host-agnostic
"""Narrow the pinned source to a single-device offline mkfs experiment."""
from pathlib import Path
import subprocess
import sys

inputs = Path(__file__).resolve().parent

def swap(s, old, new):
    assert s.count(old) == 1, old
    return s.replace(old, new)


def with_fault_helpers(s):
    return swap(s, '#include "kerncompat.h"\n',
                '#include "kerncompat.h"\n#include "btrfs-file-faults.h"\n')


def region(s, a, b, new):
    assert s.count(a) == s.count(b) == 1, (a, b)
    start = s.index(a)
    end = s.index(b, start + len(a))
    return s[:start] + new + s[end:]


def remove(source, start, end=None):
    assert source.count(start) == 1, start
    a = source.index(start)
    if end is None:
        return source[:a]
    assert source.count(end) == 1, end
    b = source.index(end, a + len(start))
    return source[:a] + source[b:]

p = Path('common/fsfeatures.c')
s = p.read_text()
header = '#include <linux/version.h>'
assert s.count(header) == 1
# Values here describe Linux feature history, not the Darwin kernel version.
s = s.replace(header, '#define KERNEL_VERSION(a,b,c) (((a) << 16) | ((b) << 8) | ((c) > 255 ? 255 : (c)))')
s = remove(s, '/*\n * Call the highest supported TREE_SEARCH ioctl version')
p.write_text(s)

p = Path('common/utils.c')
s = p.read_text()
s = remove(s, '#include <mntent.h>\n', '#include <ctype.h>')
s = remove(s, 'int get_df(', 'int test_num_disk_vs_raid(')
s = remove(s, '/*\n * Partial representation of a line in /proc/pid/mountinfo', 'int find_next_key(')
s = remove(s, 'static int bit_count(', 'void btrfs_warn_experimental(')
s = remove(s, 'static const char exclop_def[]')
p.write_text(s)

def narrow_paths():
    p = Path('common/path-utils.c')
    s = p.read_text()
    s = remove(s, '#include <linux/major.h>\n', '#include <fcntl.h>')
    s = remove(s, '#include <mntent.h>\n', '#include <string.h>')
    s = remove(s, '/*\n * Check if given path is a mount point.', 'int path_is_reg_file(')
    s = remove(s, '/* checks if a device is a loop device */', '/* Checks if a file exists')
    s = remove(s, '/*\n * Resolve a pathname to a device mapper node', '/*\n * Test if path is a directory')
    p.write_text(s)
narrow_paths()

p = Path('mkfs/main.c')
s = p.read_text()
s = s[:s.index('int BOX_MAIN(mkfs)(int argc, char **argv)')]
s += (inputs / 'btrfs-file-mkfs.inc').read_text()
start = s.index('static int cleanup_temp_chunks(')
end = s.index('static void update_chunk_allocation(', start)
part = s[start:end]
part = swap(part, '''\t\tret = btrfs_search_slot(trans, root, &key, &path, 0, 0);
\t\tif (ret < 0)
\t\t\tgoto out;
\t\t/* Don't pollute ret for >0 case */
\t\tif (ret > 0)
\t\t\tret = 0;''', '''\t\tret = scout_fault("cleanup-search") ? -EIO :
\t\t\tbtrfs_search_slot_for_read(root, &key, &path, 1, 0);
\t\tif (ret < 0)
\t\t\tgoto out;
\t\tif (ret > 0) {
\t\t\tret = 0;
\t\t\tgoto out;
\t\t}''')
part = swap(part, '\t\t\t\tfound_key.objectid, found_key.offset);\n\t\t\tif (ret < 0)',
            '\t\t\t\tfound_key.objectid, found_key.offset);\n'
            '\t\t\tif (!ret && scout_fault("cleanup-after-removal"))\n\t\t\t\tret = -EIO;\n'
            '\t\t\tif (ret < 0)')
part = swap(part, 'out:\n\tif (trans) {', '''out:
\tbtrfs_release_path(&path);
\tif (ret < 0) {
\t\tbtrfs_abort_transaction(trans, ret);
\t\treturn ret;
\t}
\tif (trans) {''')
part = swap(part, '\t}\n\tbtrfs_release_path(&path);\n\treturn ret;', '\t}\n\treturn ret;')
s = s[:start] + part + s[end:]
p.write_text(with_fault_helpers(s))

p = Path('mkfs/common.c')
s = p.read_text()
s = swap(s, '\tret = fsync(fd);\n\tif (ret)\n\t\tgoto out;',
         '\tif (fsync(fd) < 0) {\n\t\tret = -errno;\n\t\tgoto out;\n\t}')
p.write_text(s)

p = Path('kernel-shared/disk-io.c')
s = p.read_text()
# Use the same close implementation exercised by the extracted-function tests.
close = subprocess.check_output([sys.executable, str(inputs / 'scout-btrfs-close-errors.py'),
                                 str(p), 'preserve'], text=True)
s = region(s, 'int close_ctree_fs_info(struct btrfs_fs_info *fs_info)\n',
           '\nvoid btrfs_mark_buffer_dirty(', close)
s = swap(s, 'static struct btrfs_fs_info *__open_ctree_fd(int fp, struct open_ctree_args *oca)\n',
         (inputs / 'btrfs-file-attach.inc').read_text() + '\n' +
         'static struct btrfs_fs_info *__open_ctree_fd(int fp, struct open_ctree_args *oca)\n')
s = swap(s, '\tint oflags;\n\tunsigned sbflags', '\tunsigned sbflags')
s = region(s, '\tret = btrfs_scan_fs_devices(fp, oca->filename, &fs_devices, sb_bytenr,',
           '\n\tdisk_super = fs_info->super_copy;', '''\tret = scout_attach_tree_fd(fp, fs_info, &fs_devices, sb_bytenr);
\tif (ret) {
\t\terrno = -ret;
\t\terror("cannot attach the anonymous Btrfs image: %m");
\t\tgoto out;
\t}
\tfs_info->fs_devices = fs_devices;
''')
s = region(s, '\t/* Chunk tree root is unable to read, return directly */',
           '\teb = fs_info->chunk_root->node;', '''\tif (!fs_info->chunk_root)
\t\tgoto out_chunk;
\tif (!list_first_entry(&fs_devices->devices, struct btrfs_device, dev_list)->dev_root) {
\t\terror("missing device item in anonymous Btrfs image");
\t\tgoto out_chunk;
\t}

''')
s = region(s, 'struct btrfs_fs_info *open_ctree_fs_info(struct open_ctree_args *oca)\n',
           '/*\n * Check if the super is valid:', '''struct btrfs_fs_info *btrfs_scout_open_tree(int fd)
{
\tstruct open_ctree_args args = {
\t\t.flags = OPEN_CTREE_WRITES | OPEN_CTREE_TEMPORARY_SUPER,
\t};
\treturn __open_ctree_fd(fd, &args);
}

''')
# The sole writer must actually have a writable target.
start = s.index('int write_all_supers(struct btrfs_fs_info *fs_info)\n')
end = s.index('\nint write_ctree_super(', start)
part = s[start:end]
part = swap(part, '\tu64 flags;\n', '\tu64 flags;\n\tbool wrote = false;\n')
part = swap(part, '\t\tret = write_dev_supers(fs_info, sb, dev);',
            '\t\twrote = true;\n\t\tret = write_dev_supers(fs_info, sb, dev);')
part = swap(part, '\treturn 0;\n}', '\treturn wrote ? 0 : -EIO;\n}')
s = s[:start] + part + s[end:]
s = swap(s, '\t\tret = sbwrite(device->fd, fs_info->super_copy, bytenr);\n\t\tif (ret != BTRFS_SUPER_INFO_SIZE) {\n\t\t\terrno = EIO;', '''\t\tif (i == 0 && btrfs_super_magic(sb) == BTRFS_MAGIC &&
\t\t    scout_fault("final-short-write"))
\t\t\tret = BTRFS_SUPER_INFO_SIZE - 1;
\t\telse if (i == 0 && btrfs_super_magic(sb) == BTRFS_MAGIC &&
\t\t\t scout_fault("final-write-enospc")) {
\t\t\terrno = ENOSPC;
\t\t\tret = -1;
\t\t} else
\t\t\tret = sbwrite(device->fd, fs_info->super_copy, bytenr);
\t\tif (ret != BTRFS_SUPER_INFO_SIZE) {
\t\t\tint saved = ret < 0 ? errno : EIO;
\t\t\terrno = saved;''')
s = swap(s, '\t\t\treturn -errno;\n\t\t}\n\t\t/*\n\t\t * Flush after the primary',
         '\t\t\treturn -saved;\n\t\t}\n\t\t/*\n\t\t * Flush after the primary')
s = swap(s, '\t\tif (i == 0) {\n\t\t\tret = fsync(device->fd);', '''\t\tif (i == 0) {
\t\t\tif (btrfs_super_magic(sb) == BTRFS_MAGIC && scout_fault("final-primary-flush")) {
\t\t\t\terrno = EIO;
\t\t\t\tret = -1;
\t\t\t} else
\t\t\t\tret = fsync(device->fd);''')
s = swap(s, '\t\t\tif (ret < 0) {\n\t\t\t\terror(\n\t\t"failed to write super block for devid %llu: flush error: %m",\n\t\t\t\t\tdevice->devid);\n\t\t\t\treturn -errno;',
         '\t\t\tif (ret < 0) {\n\t\t\t\tint saved = errno;\n\t\t\t\terror(\n\t\t"failed to write super block for devid %llu: flush error: %m",\n\t\t\t\t\tdevice->devid);\n\t\t\t\treturn -saved;')
p.write_text(with_fault_helpers(s))

p = Path('kernel-shared/volumes.c')
s = p.read_text()
s = region(s, '\t\tif (!map->stripes[i].dev) {\n', '\n\t}\n\tret = insert_cache_extent', '''\t\tif (!map->stripes[i].dev || map->stripes[i].dev->fd < 0 ||
\t\t    map->stripes[i].physical > map->stripes[i].dev->total_bytes ||
\t\t    length > map->stripes[i].dev->total_bytes - map->stripes[i].physical) {
\t\t\tkfree(map);
\t\t\treturn -EINVAL;
\t\t}
''')
s = swap(s, '\t/* already mapped? */\n\tif (ce && ce->start <= logical && ce->start + ce->size > logical) {\n\t\treturn 0;\n\t}\n', '')
s = swap(s, '\t\tmap->stripes[i].dev = btrfs_find_device(fs_info, devid, uuid,',
         '\t\tif (slot >= 0 && scout_fault("foreign-stripe"))\n\t\t\tuuid[0] ^= 1;\n'
         '\t\tmap->stripes[i].dev = btrfs_find_device(fs_info, devid, uuid,')
s = swap(s, '\tret = insert_cache_extent(&map_tree->cache_tree, &map->ce);', '''\tif (ce && ce->start <= logical && ce->start + ce->size > logical) {
\t\tstruct map_lookup *old = container_of(ce, struct map_lookup, ce);
\t\tbool same = ce->start == logical && ce->size == length &&
\t\t\told->num_stripes == num_stripes && old->type == map->type &&
\t\t\told->io_width == map->io_width && old->io_align == map->io_align &&
\t\t\told->sector_size == map->sector_size && old->stripe_len == map->stripe_len &&
\t\t\told->sub_stripes == map->sub_stripes;
\t\tfor (i = 0; same && i < num_stripes; i++)
\t\t\tsame = old->stripes[i].physical == map->stripes[i].physical &&
\t\t\t       old->stripes[i].dev == map->stripes[i].dev;
\t\tkfree(map);
\t\treturn same ? 0 : -EINVAL;
\t}
\tret = insert_cache_extent(&map_tree->cache_tree, &map->ce);''')
s = region(s, '\tif (memcmp(fs_uuid, fs_info->fs_devices->fsid, BTRFS_UUID_SIZE)) {',
           '\n\tfill_device_from_item(', '''\tif (memcmp(fs_uuid, fs_info->fs_devices->fsid, BTRFS_UUID_SIZE))
\t\treturn -EINVAL;
\tdevice = btrfs_find_device(fs_info, devid, dev_uuid, fs_uuid);
\tif (!device || device->fd < 0 || device->dev_root ||
\t    btrfs_device_total_bytes(leaf, dev_item) != device->total_bytes)
\t\treturn -EINVAL;
''')
s = swap(s, '\t\t\tret = read_one_dev(fs_info, leaf, dev_item);',
         '\t\t\tret = scout_fault("missing-device-item") ? 0 :\n'
         '\t\t\t\tread_one_dev(fs_info, leaf, dev_item);\n'
         '\t\t\tif (!ret && scout_fault("duplicate-device-item"))\n'
         '\t\t\t\tret = read_one_dev(fs_info, leaf, dev_item);')
s = swap(s, '\t\t\tif (device->writeable && fsync(device->fd) == -1) {', '''\t\t\tif (device->writeable &&
\t\t\t    ((btrfs_super_magic(device->fs_info->super_copy) == BTRFS_MAGIC &&
\t\t\t      scout_fault("teardown-flush") && (errno = EIO, true)) ||
\t\t\t     fsync(device->fd) == -1)) {''')
s = swap(s, '\t\t\t\twarning("fsync on device %llu failed: %m",\n\t\t\t\t\tdevice->devid);\n\t\t\t\tret = -errno;',
         '\t\t\t\tif (!ret)\n\t\t\t\t\tret = -errno;\n\t\t\t\twarning("fsync on device %llu failed: %m",\n\t\t\t\t\tdevice->devid);')
s = swap(s, '\t\t\tclose(device->fd);\n\t\t\tdevice->fd = -1;',
         '\t\t\tif (close(device->fd) < 0 && !ret)\n\t\t\t\tret = -errno;\n\t\t\tdevice->fd = -1;')
p.write_text(with_fault_helpers(s))
Path('btrfs-file-faults.h').write_bytes((inputs / 'btrfs-file-faults.h').read_bytes())

from pathlib import Path
for name in ('mkfs/common.c', 'kernel-shared/disk-io.c', 'kernel-shared/volumes.c', 'kernel-shared/extent_io.c'):
    p = Path(name)
    text = p.read_text()
    at = '#include <unistd.h>' if name == 'mkfs/common.c' else '#include "kerncompat.h"'
    assert text.count(at) == 1
    text = text.replace(at, at + '\n#include <unistd.h>\n#define SCOUT_REDIRECT\n#include "shadow.h"')
    if name == 'kernel-shared/disk-io.c':
        # An advisory read would use logical offsets against the backing file.
        start = text.index('void readahead_tree_block(')
        body = text.index('{', start)
        end = text.index('\n}', body)
        assert 'F_RDADVISE' in text[body:end]
        text = text[:body] + '{ (void)fs_info; (void)bytenr; (void)parent_transid;' + text[end:]
        call = 'copy = fcntl(fp, F_DUPFD_CLOEXEC, 3);'
        assert text.count(call) == 1
        text = text.replace(call, 'copy = scout_dup(fp);')
    p.write_text(text)
for name in ('mkfs/main.c','mkfs/common.c'):
    p = Path(name)
    text = swap(p.read_text(), '#include <blkid/blkid.h>', '')
    if name == 'mkfs/common.c':
        text = remove(text, 'static int check_btrfs_signature_zoned(')
    p.write_text(text)
