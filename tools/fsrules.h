/*
 * The bundles' portable rules: pure C99, libc only, so they build and test on any host. The multi-call program
 * in each filesystem bundle (probe, quick check, mount) calls these for every decision that is not about the Mac.
 */
#ifndef LINUXFS_FSRULES_H
#define LINUXFS_FSRULES_H

#include <stddef.h>
#include <sys/types.h>

enum fsrole { FS_UTIL, FS_MOUNT, FS_FSCK };

/* The one table of names: what each filesystem is called to DiskArbitration (bundle, personality), to macFUSE
 * (fstypename, which is the statfs f_fstypename without the "macfuse_" a Mac shows as its own, and fssubtype) and to
 * Finder (fsname, the kind Get Info shows). fstypename is at most 6 bytes: macFUSE joins it to "macfuse_" in a
 * 16-byte field. Entries are in the order ext4, ntfs, btrfs, xfs, f2fs, apfs. */
struct fsname { const char *fs, *probe_type, *bundle, *fstypename, *personality, *fsname; int subtype; };

/* The entry for <fs> (ext4, ntfs, btrfs, xfs, f2fs or apfs), else NULL. */
const struct fsname *fsrules_name(const char *fs);

/* Entry I, 0..5, then NULL. */
const struct fsname *fsrules_name_at(size_t i);

/* The fs whose bundle name is F_FSTYPENAME (statfs's f_fstypename of its volumes, "macfuse_ext4"), or NULL: only the six
 * exact names match, never "macfuse" or a longer or other name. */
const char *fsrules_fs_of_type(const char *f_fstypename);

/* Whether a mount-table entry is root's own mount of <fs> from disk <bsd> (diskN or diskNsM): 1 only when its type
 * (f_fstypename) is <fs>'s macfuse_ name, its source (f_mntfromname) is exactly /dev/<bsd>, and its owner (f_owner) is
 * root. Anything else on that mount point (another type, another source, a user's macFUSE mount) is not root's to
 * unmount. NULL arguments give 0. */
int fsrules_mount_is_roots(const char *fs, const char *bsd, const char *f_fstypename, const char *f_mntfromname, unsigned owner);

/* The filesystem a program's name stands for: macfuse_<fs>.util, mount_macfuse_<fs> or fsck_macfuse_<fs>
 * (any directory before it). NULL for anything else, or an <fs> that is not ext4, btrfs, xfs, f2fs, apfs or
 * ntfs; *role is then untouched. role may be NULL. */
const char *fsrules_fs_from_name(const char *argv0, enum fsrole *role);

/* The name tools/probe.c gives that filesystem: ntfs is ntfs3, the others unchanged. */
const char *fsrules_probe_type(const char *fs);

struct fsprefs { int readonly, ntfs_takeover, apfs_write; };
/* The preferences with none set: ReadOnly off, NTFSTakeover and APFSWrite on. A key the user or machine set wins. */
void fsrules_default_prefs(struct fsprefs *p);

/* Whether the bundle for <fs> claims a disk the probe named <probed_type>. NTFS is the Mac's unless
 * NTFSTakeover is on and the disk is removable. A NULL fs, probed_type or prefs declines (returns 0). There is no
 * global Automount: a volume is kept from mounting by itself by its own /etc/fstab noauto entry (fstab.h). */
int fsrules_claims(const char *fs, const char *probed_type, int removable, const struct fsprefs *p);

/* What linuxfs-probe says of a volume beyond its type and label (probe.h): its third field, an APFS Fusion device's role
 * ("fusion-main UUID", "fusion-tier2 UUID") or "", and its fourth, space-separated words: "encrypted" (an APFS volume 0
 * that needs its password), "dirty" (an NTFS volume marked dirty), "inuse" (one whose journal says
 * Windows has not let go of it), "badlog" (one whose journal does not tell), "rdonly" (an APFS volume 0 whose features
 * linux-apfs-rw refuses to write: sealed, dataless snapshots, unknown read-only-compatible ones) and "nocase" (an APFS volume 0
 * case-insensitive as a whole, which lklfuse's nocase tells macFUSE; it changes nothing in fsrules_access). Other words are ignored; NULL
 * is "". */
#define FSF_FUSION 1u
#define FSF_ENCRYPTED 2u
#define FSF_DIRTY 4u
#define FSF_NOCASE 8u
#define FSF_RDONLY 16u
#define FSF_INUSE 32u
#define FSF_BADLOG 64u
unsigned fsrules_probe_flags(const char *fusion, const char *words);

enum fsaccess { FSA_RW, FSA_RO, FSA_REFUSE };

/* How a volume the probe named probed_type, with flags, mounts: the one rule the root mount program (before it has
 * macFUSE mount) and cli/linuxfs (through linuxfs-probe --access) both follow. Before login an encrypted volume is
 * refused: no keychain and no one to ask for its password. Otherwise read-only when asked (ro, which DiskArbitration's
 * rdonly sets), when the ReadOnly preference is on, for an encrypted volume or an APFS Fusion container, for APFS without
 * APFSWrite (linux-apfs-rw's writing is experimental) or that linux-apfs-rw refuses to write (rdonly), and for an NTFS volume that is dirty (ntfs3
 * refuses to write it), that Windows has not let go of (inuse), or whose journal does not tell (badlog). *why, when
 * why is not NULL, is the reason: "encrypted" for the refusal; for read-only the first of "asked", "ReadOnly",
 * "encrypted", "fusion", "apfs", "rdonly", "inuse", "dirty" and "badlog"; "" for read-write. A NULL probed_type or prefs is refused. */
enum fsaccess fsrules_access(const char *probed_type, unsigned flags, int ro, int before_login, const struct fsprefs *p,
			     const char **why);

struct mountreq { int ro, owners, update; const char *dev, *mnt; };

/* mount_macfuse_<fs>'s arguments: [-o a,b]... (or -oa,b) DEV MNT. `rdonly` or `ro` sets ro. `owners` or `perm` sets owners
 * and `noowners` or `noperm` clears it, the last one given winning, as in mount(8): 10.9's DiskArbitration passes noowners
 * for every external disk, then any `owners` from an /etc/fstab entry or the vsdb (/var/db/volinfo.database) for the
 * volume's UUID. With neither, owners is 0. `update` (mount -u, which vsdbutil runs to change ownership in place) sets
 * update. Every other option is ignored. 0, or -1 on misuse. */
int fsrules_parse_mount(int argc, char **argv, struct mountreq *m);

/* A volume's name from its label, by cli/linuxfs's safe_name: / : , = \ and control characters become -, leading dots go, at most
 * 200 characters cut on a character boundary; "Linux" when that leaves nothing or the label is not UTF-8. */
void fsrules_volname(const char *label, char *out, size_t outlen);

/* Whether NAME (UTF-8) can be the label of a volume of FS (ext4, ntfs or ntfs3, btrfs, xfs, f2fs, apfs, exfat) that Erase or a
 * rename sets: 1 yes, else 0. The one rule set for Disk Utility (the MIP bundle), the formatters (packaging/newfs-linuxfs,
 * held to it by tests/formatters-test.sh) and a rename (lklfuse's setvolname, patches/lkl/0024). The filesystem's own length
 * (bytes for ext4 16, xfs 12, btrfs and apfs 255; UTF-16 units for f2fs 255, ntfs 32, exfat 11), and nothing that
 * fsrules_volname would show differently: no control characters or DEL, none of / : , = \, no leading dot, at most 200
 * characters. ntfs and exfat also refuse " * < > ? |. Not valid UTF-8, empty, or an unknown FS: 0. */
int fsrules_label_ok(const char *fs, const char *name);

/* NAME made into one fsrules_label_ok takes, as Disk Utility's correctedName: the characters it refuses dropped, cut where the
 * length runs out; into OUT (OUTLEN bytes). Empty when nothing is left, or FS is unknown. */
void fsrules_label_fix(const char *fs, const char *name, char *out, size_t outlen);

/* The hint in the CLI's "(hint: HINT)" at the end of its encrypted-volume and wrong-password messages (the last one in ERR),
 * into HINT (LEN bytes, cut to fit on a character boundary); 0 when ERR names none or the hint is not valid UTF-8. */
int fsrules_hint(const char *err, char *hint, size_t len);

/* Root's -o list for mount_macfuse (tools/fs.c mount_by_root) into OUT: allow_other,nosuid,nodev, default_permissions with
 * OWNERS, local, volname=VOL, fsname=/dev/BSD, noappledouble, blocksize=4096, fstypename= and fssubtype= from NM, rdonly
 * with RO. 0, or -1 when NM, VOL or BSD is NULL, VOL (fsrules_volname's) or BSD holds a comma or backslash, or it does not fit OUTLEN bytes (never cut: a cut list would lose a trailing rdonly).
 * FSRULES_OPTS_MAX holds the longest: a 32-character BSD name (fsrules_valid_bsd) and a 255-byte VOL with every option. */
#define FSRULES_OPTS_MAX 512
int fsrules_root_opts(char *out, size_t outlen, const struct fsname *nm, const char *vol, const char *bsd, int owners, int ro);

/* First Aid (Disk Utility's Verify and Repair, through the bundles' FSVerification and FSRepair keys): the checker
 * fsck_macfuse_<fs> runs for -n (REPAIR 0) or -y (REPAIR 1), as prog and args (NULL-terminated; the device follows them). prog is
 * NULL when FS has no repair, and none says why in one line (fsck_macfuse_<fs> -y then runs the REPAIR 0 one, which never writes); note, when not NULL, is a line printed after the
 * checker runs. NULL for a filesystem with no First Aid (xfs, or one that is not of the six). */
struct fscheck { const char *prog; const char *args[4]; const char *none, *note; };
const struct fscheck *fsrules_checker(const char *fs, int repair);

/* fsck_macfuse_<fs>'s exit status for its checker's, RC (negative when the checker did not run or was killed): 0 when the
 * volume is clean, or REPAIR and the checker corrected everything it found; 8 otherwise, and always for an NTFS REPAIR (ntfsfix fixes
 * only basic damage, and leaves the volume dirty). */
int fsrules_checker_status(const char *fs, int repair, int rc);

/* The BSD name of the device fsck_macfuse_<fs> is given, /dev/BSD or /dev/rBSD (fsrules_valid_bsd), into OUT: 1, or 0 for any
 * other form or no room in OUT (OUTLEN bytes). */
int fsrules_fsck_device(const char *dev, char *out, size_t outlen);

/* Whether S is a BSD disk name, disk[0-9]+(s[0-9]+)? and at most 32 characters: what root opens as /dev/r<S>. */
int fsrules_valid_bsd(const char *s);

/* The whole disk a BSD name is on (disk2 for disk2s1, disk2 for disk2) into OUT: 1, or 0 when BSD is not a BSD name or OUT
 * (OUTLEN bytes) has no room for it. */
int fsrules_whole_disk(const char *bsd, char *out, size_t outlen);

/* Whether a mount's source (f_mntfromname) is the whole disk WHOLE or one of its partitions: exactly /dev/WHOLE or
 * /dev/WHOLEs<digits>. /dev/disk22 is not disk2's, nor is a raw node or any other name. NULL arguments give 0. */
int fsrules_from_disk(const char *f_mntfromname, const char *whole);

/* Whether a mount from F_MNTFROMNAME already there refuses a mount of BSD (as HFS+'s partitions mount side
 * by side): for a partition diskNsM, a mount from exactly /dev/diskNsM or from its whole disk /dev/diskN; for a whole disk
 * diskN, a mount from /dev/diskN or any of its partitions (fsrules_from_disk). A sibling partition never refuses. NULL, or a
 * BSD that is not a BSD name, gives 0. */
int fsrules_mount_blocks(const char *f_mntfromname, const char *bsd);

/* Whose disk it is, the one rule both root processes use (the helper's open, probe and uuid; the mount daemon's judge): 1 when
 * the disk's node (/dev/BSD's st_uid) is root's, the Mac's own, or the asking user PEER's, as hdiutil makes an image's node for
 * the user who attached it; else 0. The mount daemon adds that an image's node must be the peer's. */
int fsrules_node_owner_ok(uid_t node, uid_t peer);

#endif
