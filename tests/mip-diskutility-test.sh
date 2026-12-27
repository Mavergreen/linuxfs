#!/bin/sh
# platform: macOS-only -- links DiskManagement.framework and loads LinuxFSDiskUtility.bundle
set -eu
[ "$(uname -s)" = Darwin ] || { echo 'mip-diskutility-test: macOS only' >&2; exit 77; }
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$HERE/.." && pwd)}"
export REPO_ROOT
. "$REPO_ROOT/build/msc.sh"

T="$(mktemp -d "${TMPDIR:-/tmp}/mip-diskutility-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT

CL="$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$REPO_ROOT/components/clang22")" || { echo 'FAIL: no clang22' >&2; exit 1; }
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")" || { echo 'FAIL: no 10.9 SDK' >&2; exit 1; }

BUNDLE="$T/LinuxFSDiskUtility.bundle"
sh "$REPO_ROOT/build/build-mip.sh" "$BUNDLE"

LIPO="$CL/bin/llvm-lipo" OTOOL="$CL/bin/llvm-otool" NM="$CL/bin/llvm-nm" STRINGS="$CL/bin/llvm-strings" \
  sh "$SHIPYARD_SCRIPTS/assert_binary_compatible.sh" "$BUNDLE/Contents/MacOS/LinuxFSDiskUtility"

cat > "$T/harness.m" <<'OBJC'
#import <Foundation/Foundation.h>
#import <stdio.h>
#import <stdlib.h>

@interface DMFilesystem : NSObject
+ (id)filesystemForPersonality:(NSString *)personality;
- (id)initWithPersonality:(NSString *)personality
                majorType:(NSString *)majorType
 localizedUserVisibleName:(NSString *)name
localizedUserVisibleCoreStorageEncryptionName:(NSString *)csName
          personalityDict:(NSDictionary *)dict
               bundlePath:(NSString *)path;
- (NSString *)filesystemPersonality;
- (BOOL)isValidName:(NSString *)name;
- (BOOL)isValidName:(NSString *)name correctedName:(NSString **)corrected;
@end

static int gFails = 0, gMade = 0;

static void expect(BOOL cond, NSString *msg) {
    const char *p = [msg UTF8String];
    printf("%sok %d - ", cond ? "" : "not ", ++gMade);
    for (; *p; p++) putchar(*p == '\n' ? ' ' : *p);
    putchar('\n');
    if (!cond) gFails++;
}

static void checkCase(DMFilesystem *fs, NSString *pers, NSString *input, BOOL wantValid, NSString *wantCorrected, NSString *label) {
    NSString *corrected = @"__UNSET__";
    BOOL gotPair = [fs isValidName:input correctedName:&corrected];
    BOOL gotSingle = [fs isValidName:input];
    BOOL gotNull = [fs isValidName:input correctedName:NULL];
    expect(gotPair == wantValid,
           [NSString stringWithFormat:@"%@ [%@] isValidName:correctedName: got %d want %d (corrected=%@)", pers, label, gotPair, wantValid, corrected]);
    expect(gotSingle == wantValid,
           [NSString stringWithFormat:@"%@ [%@] isValidName: got %d want %d", pers, label, gotSingle, wantValid]);
    expect(gotNull == wantValid,
           [NSString stringWithFormat:@"%@ [%@] isValidName:correctedName:NULL got %d want %d", pers, label, gotNull, wantValid]);
    if (wantCorrected != nil) {
        expect(corrected != nil && [corrected isEqualToString:wantCorrected],
               [NSString stringWithFormat:@"%@ [%@] corrected got '%@' want '%@'", pers, label, corrected, wantCorrected]);
    }
}

static NSString *repeatChar(unichar ch, NSUInteger count) {
    unichar *buf = malloc(count * sizeof(unichar));
    NSUInteger i;
    for (i = 0; i < count; i++) buf[i] = ch;
    NSString *s = [NSString stringWithCharacters:buf length:count];
    free(buf);
    return s;
}

static DMFilesystem *makeFS(Class cls, NSString *pers, NSString *major) {
    return [[[cls alloc] initWithPersonality:pers
                                   majorType:major
                    localizedUserVisibleName:pers
localizedUserVisibleCoreStorageEncryptionName:nil
                             personalityDict:[NSDictionary dictionary]
                                  bundlePath:@"/System/Library/Filesystems"] autorelease];
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc != 2) {
        fprintf(stderr, "usage: harness BUNDLE\n");
        return 2;
    }
    NSString *bundlePath = [NSString stringWithUTF8String:argv[1]];
    Class dmClass = NSClassFromString(@"DMFilesystem");
    expect(dmClass != Nil, @"DiskManagement has the class DMFilesystem");
    if (dmClass == Nil) return 1;

    DMFilesystem *ext4 = makeFS(dmClass, @"ext4", @"macfuse_ext4");
    DMFilesystem *ntfs = makeFS(dmClass, @"NTFS-linuxfs", @"macfuse_ntfs");
    DMFilesystem *f2fs = makeFS(dmClass, @"F2FS", @"macfuse_f2fs");
    DMFilesystem *btrfs = makeFS(dmClass, @"btrfs", @"macfuse_btrfs");
    DMFilesystem *apfs = makeFS(dmClass, @"APFS", @"macfuse_apfs");

    DMFilesystem *xfs = makeFS(dmClass, @"XFS", @"macfuse_xfs");

    DMFilesystem *jhfs = [dmClass filesystemForPersonality:@"Journaled HFS+"];
    DMFilesystem *msdos = [dmClass filesystemForPersonality:@"MS-DOS"];
    expect(jhfs != nil, @"it knows Journaled HFS+");
    expect(msdos != nil, @"it knows MS-DOS");

    /* Confirm unmodified DiskManagement rejects lowercase/spaced names before bundle load. */
    expect([ext4 isValidName:@"my backup"] == NO, @"before the bundle is loaded, ext4 refuses 'my backup'");

    /* Snapshot Apple's original behavior for built-in personalities. */
    NSArray *samples = [NSArray arrayWithObjects:@"my drive", @"My Backup Drive", @"Caf\u00e9", @"TEST", @"MY DRIVE", @"a:b", @"a/b", @".hidden", @"", nil];
    NSMutableArray *origJhfs = [NSMutableArray array];
    NSMutableArray *origMsdos = [NSMutableArray array];
    for (NSString *s in samples) {
        NSString *c1 = nil, *c2 = nil;
        BOOL v1 = [jhfs isValidName:s correctedName:&c1];
        BOOL v2 = [msdos isValidName:s correctedName:&c2];
        [origJhfs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                             [NSNumber numberWithBool:v1], @"v",
                             c1 ? c1 : @"", @"c", nil]];
        [origMsdos addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                              [NSNumber numberWithBool:v2], @"v",
                              c2 ? c2 : @"", @"c", nil]];
    }

    /* Inspect Info.plist metadata and load MIP bundle. */
    NSBundle *bundle = [NSBundle bundleWithPath:bundlePath];
    expect(bundle != nil, @"NSBundle bundleWithPath: finds the bundle");
    NSDictionary *info = [bundle infoDictionary];
    expect([[info objectForKey:@"CFBundleIdentifier"] isEqualToString:@"dev.mavergreen.linuxfs.mip.diskutility"],
          @"CFBundleIdentifier is as it should be");
    expect([[info objectForKey:@"CFBundlePackageType"] isEqualToString:@"BNDL"],
          @"CFBundlePackageType is as it should be");
    expect([[info objectForKey:@"NSPrincipalClass"] isEqualToString:@"LinuxFSDiskUtility"],
          @"NSPrincipalClass is as it should be");
    NSArray *targets = [info objectForKey:@"MIPBundleNames"];
    expect([targets isKindOfClass:[NSArray class]] && [targets containsObject:@"com.apple.DiskUtility"],
          @"MIPBundleNames names com.apple.DiskUtility");

    NSError *err = nil;
    BOOL loaded = [bundle loadAndReturnError:&err];
    expect(loaded, [NSString stringWithFormat:@"the bundle loads (error: %@)", err]);
    expect([bundle principalClass] != Nil, @"it has its principal class");
    if (!loaded) {
        [pool drain];
        return 1;
    }

    /* spec: tools/fsrules.h fsrules_label_ok -- ext4: 1..16 UTF-8 bytes; no NUL, C0/DEL, / : , = \\, leading dot */
    checkCase(ext4, @"ext4", @"my backup", YES, @"my backup", @"lowercase+space");
    checkCase(ext4, @"ext4", @"a:b", NO, @"ab", @"colon");
    checkCase(ext4, @"ext4", @"a,b=c\\d", NO, @"abcd", @"comma-equals-backslash");
    checkCase(ext4, @"ext4", @"a\"b|c", YES, @"a\"b|c", @"windows-chars-allowed");
    checkCase(ext4, @"ext4", @"0123456789abcdef", YES, @"0123456789abcdef", @"exact-16");
    checkCase(ext4, @"ext4", @"My Very Long Partition Name", NO, @"My Very Long Par", @"truncate-27-to-16");
    checkCase(ext4, @"ext4", @"Caf\u00e9Caf\u00e9Caf\u00e9Caf\u00e9", NO, @"Caf\u00e9Caf\u00e9Caf\u00e9C", @"utf8-boundary-cafe");
    checkCase(ext4, @"ext4", @"0123456789abcde\u00e9", NO, @"0123456789abcde", @"utf8-no-split-2byte");
    checkCase(ext4, @"ext4", @"0123456789abc\U0001F600", NO, @"0123456789abc", @"utf8-no-split-4byte");
    checkCase(ext4, @"ext4", @"0123456789abc\U0001F600x", NO, @"0123456789abc", @"utf8-break-on-overflow-4byte");
    checkCase(ext4, @"ext4", @"", NO, @"", @"empty");
    checkCase(ext4, @"ext4", nil, NO, @"", @"nil");
    checkCase(ext4, @"ext4", @".hidden", NO, @"hidden", @"leading-dot");
    checkCase(ext4, @"ext4", @"..hidden", NO, @"hidden", @"double-leading-dot");
    checkCase(ext4, @"ext4", @"/.hidden", NO, @"hidden", @"slash-then-dot");
    checkCase(ext4, @"ext4", @".", NO, @"", @"single-dot");
    checkCase(ext4, @"ext4", @"a/b", NO, @"ab", @"slash");
    checkCase(ext4, @"ext4", @"bad\x01name\x7f\n", NO, @"badname", @"ctrl-and-del");
    {
        unichar nulChars[] = { 'b', 'a', 'd', 0, 'n', 'a', 'm', 'e' };
        NSString *withNul = [NSString stringWithCharacters:nulChars length:8];
        checkCase(ext4, @"ext4", withNul, NO, @"badname", @"embedded-nul");
    }

    /* NTFS-linuxfs: 1..32 UTF-16 units; disallow NUL, C0/DEL, " * / : < > ? \ |, leading '.'. */
    checkCase(ntfs, @"NTFS-linuxfs", @"My Backup Drive", YES, @"My Backup Drive", @"mixed-space");
    checkCase(ntfs, @"NTFS-linuxfs", @"Caf\u00e9", YES, @"Caf\u00e9", @"utf8-cafe");
    checkCase(ntfs, @"NTFS-linuxfs", @"bad:name?", NO, @"badname", @"bad-colon-question");
    checkCase(ntfs, @"NTFS-linuxfs", @"a\"b*c/d:e<f>g?h\\i|j", NO, @"abcdefghij", @"all-illegal");
    checkCase(ntfs, @"NTFS-linuxfs", [repeatChar('a', 31) stringByAppendingString:@"\u00e9"], YES,
              [repeatChar('a', 31) stringByAppendingString:@"\u00e9"], @"exact-32-u16-33-u8");
    checkCase(ntfs, @"NTFS-linuxfs", repeatChar('a', 33), NO, repeatChar('a', 32), @"truncate-33-to-32");
    checkCase(ntfs, @"NTFS-linuxfs", [repeatChar('a', 31) stringByAppendingString:@"\U0001F600"], NO,
              repeatChar('a', 31), @"u16-no-split-surrogate");
    checkCase(ntfs, @"NTFS-linuxfs", @"", NO, @"", @"empty");
    checkCase(ntfs, @"NTFS-linuxfs", @".hidden", NO, @"hidden", @"leading-dot");
    {
        unichar lone[] = { 'a', 0xD83D, 'b' };
        NSString *loneStr = [NSString stringWithCharacters:lone length:3];
        checkCase(ntfs, @"NTFS-linuxfs", loneStr, NO, @"ab", @"lone-surrogate");
    }

    /* F2FS: 1..255 UTF-16 units, at most 200 characters; no NUL, C0/DEL, / : , = \\, leading dot */
    checkCase(f2fs, @"F2FS", @"My Backup Drive", YES, @"My Backup Drive", @"mixed-space");
    checkCase(f2fs, @"F2FS", @"Caf\u00e9", YES, @"Caf\u00e9", @"utf8-cafe");
    checkCase(f2fs, @"F2FS", @"a:b", NO, @"ab", @"colon");
    checkCase(f2fs, @"F2FS", @"a/b", NO, @"ab", @"slash");
    checkCase(f2fs, @"F2FS", @"", NO, @"", @"empty");
    checkCase(f2fs, @"F2FS", @".hidden", NO, @"hidden", @"leading-dot");
    checkCase(f2fs, @"F2FS", [repeatChar('a', 199) stringByAppendingString:@"\u00e9"], YES,
              [repeatChar('a', 199) stringByAppendingString:@"\u00e9"], @"exact-200-characters");
    checkCase(f2fs, @"F2FS", [repeatChar('a', 200) stringByAppendingString:@"\U0001F600"], NO,
              repeatChar('a', 200), @"cut-at-200-characters");

    /* XFS: 1..12 UTF-8 bytes; the common set */
    checkCase(xfs, @"XFS", @"My Backup", YES, @"My Backup", @"mixed-space");
    checkCase(xfs, @"XFS", @"Caf\u00e9", YES, @"Caf\u00e9", @"utf8-cafe");
    checkCase(xfs, @"XFS", @"0123456789ab", YES, @"0123456789ab", @"exact-12-bytes");
    checkCase(xfs, @"XFS", @"0123456789abc", NO, @"0123456789ab", @"truncate-13-to-12");
    checkCase(xfs, @"XFS", @"0123456789a\u00e9", NO, @"0123456789a", @"utf8-no-split");
    checkCase(xfs, @"XFS", @"a:b/c", NO, @"abc", @"colon-slash");
    checkCase(xfs, @"XFS", @".hidden", NO, @"hidden", @"leading-dot");
    checkCase(xfs, @"XFS", @"", NO, @"", @"empty");

    /* btrfs & APFS: 1..255 UTF-8 bytes, at most 200 characters; no NUL, C0/DEL, / : , = \\, leading dot */
    NSArray *colonFs = [NSArray arrayWithObjects:btrfs, apfs, nil];
    for (DMFilesystem *fs in colonFs) {
        NSString *pers = [fs filesystemPersonality];
        checkCase(fs, pers, @"My Backup Drive", YES, @"My Backup Drive", @"mixed-space");
        checkCase(fs, pers, @"Caf\u00e9", YES, @"Caf\u00e9", @"utf8-cafe");
        checkCase(fs, pers, @"a/b", NO, @"ab", @"slash");
        checkCase(fs, pers, @"a:b", NO, @"ab", @"colon");
        checkCase(fs, pers, @"", NO, @"", @"empty");
        checkCase(fs, pers, @".hidden", NO, @"hidden", @"leading-dot");
        checkCase(fs, pers, [repeatChar('a', 199) stringByAppendingString:@"\u00e9"], YES,
                  [repeatChar('a', 199) stringByAppendingString:@"\u00e9"], @"exact-200-characters");
        checkCase(fs, pers, repeatChar('a', 201), NO, repeatChar('a', 200), @"cut-at-200-characters");
    }

    /* Built-in personalities must delegate unchanged to Apple's original IMP. */
    for (NSUInteger i = 0; i < [samples count]; i++) {
        NSString *s = [samples objectAtIndex:i];
        NSDictionary *ej = [origJhfs objectAtIndex:i];
        NSDictionary *em = [origMsdos objectAtIndex:i];
        checkCase(jhfs, @"Journaled HFS+", s, [[ej objectForKey:@"v"] boolValue], [ej objectForKey:@"c"], s);
        checkCase(msdos, @"MS-DOS", s, [[em objectForKey:@"v"] boolValue], [em objectForKey:@"c"], s);
    }

    /* Verify valid UTF-8 byte bounds after truncation. */
    NSString *cafeOut = nil;
    (void)[ext4 isValidName:@"Caf\u00e9Caf\u00e9Caf\u00e9Caf\u00e9" correctedName:&cafeOut];
    expect(cafeOut != nil && [cafeOut lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 16,
          @"ext4: a corrected name of two-byte letters is at most 16 bytes");
    expect(cafeOut != nil && [cafeOut UTF8String] != NULL, @"ext4: and is valid UTF-8");

    [pool drain];
    if (gFails > 0) {
        fprintf(stderr, "mip-diskutility-test: %d failure(s)\n", gFails);
        return 1;
    }
    printf("1..%d\n", gMade);
    return 0;
}
OBJC

"$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -fuse-ld=lld \
  -O2 -Wall -Wextra -Werror -fno-objc-arc \
  -F/System/Library/PrivateFrameworks \
  -framework Foundation -framework DiskManagement -lobjc \
  "$T/harness.m" -o "$T/harness"

"$T/harness" "$BUNDLE"
