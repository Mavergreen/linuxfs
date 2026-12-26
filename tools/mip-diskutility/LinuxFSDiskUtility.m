#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#include <stdint.h>

@protocol LinuxFSDMFilesystemLike
- (NSString *)filesystemPersonality;
@end

#include "../fsrules.h"
/* The filesystem (tools/fsrules.h's name) of a linuxfs Disk Utility personality, else NULL: Apple's own check stands */
static const char *fs_of_personality(NSString *personality) {
    if (![personality isKindOfClass:[NSString class]]) {
        return NULL;
    }
    if ([personality isEqualToString:@"ext4"]) {
        return "ext4";
    }
    if ([personality isEqualToString:@"NTFS-linuxfs"]) {
        return "ntfs";
    }
    if ([personality isEqualToString:@"F2FS"]) {
        return "f2fs";
    }
    if ([personality isEqualToString:@"btrfs"]) {
        return "btrfs";
    }
    if ([personality isEqualToString:@"APFS"]) {
        return "apfs";
    }
    if ([personality isEqualToString:@"XFS"]) {
        return "xfs";
    }
    return NULL;
}
static const char *fs_of(id self) {
    if (![self respondsToSelector:@selector(filesystemPersonality)]) {
        return NULL;
    }
    return fs_of_personality([self filesystemPersonality]);
}
/* NAME without the UTF-16 that has no UTF-8 form fsrules can read: NULs and lone surrogates */
static NSString *readable(NSString *name) {
    NSUInteger len = [name length];
    NSMutableString *out = [NSMutableString stringWithCapacity:len];
    for (NSUInteger i = 0; i < len; i++) {
        unichar u = [name characterAtIndex:i];
        if (u >= 0xD800u && u <= 0xDBFFu && i + 1 < len) {
            unichar v = [name characterAtIndex:i + 1];
            if (v >= 0xDC00u && v <= 0xDFFFu) {
                unichar pair[2] = { u, v };
                CFStringAppendCharacters((CFMutableStringRef)out, pair, 2);
                i++;
                continue;
            }
        }
        if (u == 0 || (u >= 0xD800u && u <= 0xDFFFu)) {
            continue;
        }
        CFStringAppendCharacters((CFMutableStringRef)out, &u, 1);
    }
    return out;
}
/* spec: tools/fsrules.h fsrules_label_ok -- the one rule set, shared with the formatters and a rename. UTF-16 with no UTF-8 form
 * (a NUL, a lone surrogate) is refused, and dropped from the corrected name. */
static BOOL linuxfs_validate_name(const char *fs, NSString *name, NSString **corrected) {
    NSString *clean = [name isKindOfClass:[NSString class]] ? readable(name) : @"";
    const char *utf8 = [clean UTF8String];
    BOOL valid = [name isKindOfClass:[NSString class]] && [clean isEqualToString:name] && utf8 != NULL &&
                 fsrules_label_ok(fs, utf8);
    if (corrected != NULL) {
        if (valid) {
            *corrected = [[name copy] autorelease];
        } else {
            char fixed[1024];
            fsrules_label_fix(fs, utf8 ? utf8 : "", fixed, sizeof fixed);
            *corrected = [NSString stringWithUTF8String:fixed];
        }
    }
    return valid;
}
@interface LinuxFSDiskUtilitySwizzle : NSObject
- (BOOL)linuxfs_mip_isValidName:(NSString *)name;
- (BOOL)linuxfs_mip_isValidName:(NSString *)name correctedName:(NSString **)corrected;
@end

@implementation LinuxFSDiskUtilitySwizzle

/* After method_exchangeImplementations on DMFilesystem, calling the
 * linuxfs_mip_* selector on self invokes Apple's original implementation. */
- (BOOL)linuxfs_mip_isValidName:(NSString *)name {
    const char *fs = fs_of(self);
    if (fs != NULL) {
        return linuxfs_validate_name(fs, name, NULL);
    }
    return [self linuxfs_mip_isValidName:name];
}

- (BOOL)linuxfs_mip_isValidName:(NSString *)name correctedName:(NSString **)corrected {
    const char *fs = fs_of(self);
    if (fs != NULL) {
        return linuxfs_validate_name(fs, name, corrected);
    }
    return [self linuxfs_mip_isValidName:name correctedName:corrected];
}

@end

static void swizzle_method(Class targetCls, Class tmplCls, SEL origSel, SEL swizSel) {
    Method orig = class_getInstanceMethod(targetCls, origSel);
    Method tmpl = class_getInstanceMethod(tmplCls, swizSel);
    if (orig == NULL || tmpl == NULL) {
        return;
    }
    IMP origImp = method_getImplementation(orig);
    IMP swizImp = method_getImplementation(tmpl);
    const char *types = method_getTypeEncoding(orig);
    if (!class_addMethod(targetCls, swizSel, origImp, types)) {
        return;
    }
    if (!class_addMethod(targetCls, origSel, swizImp, types)) {
        class_replaceMethod(targetCls, origSel, swizImp, types);
    }
}

@interface LinuxFSDiskUtility : NSObject
@end

@implementation LinuxFSDiskUtility

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = objc_getClass("DMFilesystem");
        Class tmpl = [LinuxFSDiskUtilitySwizzle class];
        if (cls == Nil) {
            return;
        }
        swizzle_method(cls, tmpl,
                       @selector(isValidName:),
                       @selector(linuxfs_mip_isValidName:));
        swizzle_method(cls, tmpl,
                       @selector(isValidName:correctedName:),
                       @selector(linuxfs_mip_isValidName:correctedName:));
    });
}

@end
