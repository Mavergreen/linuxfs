#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#include <stdint.h>

@protocol LinuxFSDMFilesystemLike
- (NSString *)filesystemPersonality;
@end

struct linuxfs_label_rule {
    NSUInteger max_len;
    int use_utf16;
    int forbid_colon;
    int forbid_ntfs;
};

/* Per-filesystem rules matching packaging/newfs-linuxfs and Task 4/5:
 *   ext4:         1..16 UTF-8 bytes; disallow NUL, C0/DEL, '/', leading '.'.
 *   NTFS-linuxfs: 1..32 UTF-16 units; disallow NUL, C0/DEL, " * / : < > ? \ |, leading '.'.
 *   F2FS:         1..255 UTF-16 units; disallow NUL, C0/DEL, '/', leading '.'.
 *   btrfs:        1..255 UTF-8 bytes; disallow NUL, C0/DEL, '/', ':', leading '.'.
 *   APFS:         1..255 UTF-8 bytes; disallow NUL, C0/DEL, '/', ':', leading '.'. */
static const struct linuxfs_label_rule kExt4Rule  = { 16,  0, 0, 0 };
static const struct linuxfs_label_rule kNtfsRule  = { 32,  1, 1, 1 };
static const struct linuxfs_label_rule kF2fsRule  = { 255, 1, 0, 0 };
static const struct linuxfs_label_rule kBtrfsRule = { 255, 0, 1, 0 };
static const struct linuxfs_label_rule kApfsRule  = { 255, 0, 1, 0 };

static const struct linuxfs_label_rule *find_rule(NSString *personality) {
    if (![personality isKindOfClass:[NSString class]]) {
        return NULL;
    }
    if ([personality isEqualToString:@"ext4"]) {
        return &kExt4Rule;
    }
    if ([personality isEqualToString:@"NTFS-linuxfs"]) {
        return &kNtfsRule;
    }
    if ([personality isEqualToString:@"F2FS"]) {
        return &kF2fsRule;
    }
    if ([personality isEqualToString:@"btrfs"]) {
        return &kBtrfsRule;
    }
    if ([personality isEqualToString:@"APFS"]) {
        return &kApfsRule;
    }
    return NULL;
}

static const struct linuxfs_label_rule *find_rule_for_fs(id self) {
    if (![self respondsToSelector:@selector(filesystemPersonality)]) {
        return NULL;
    }
    return find_rule([self filesystemPersonality]);
}

static BOOL is_disallowed_ntfs_char(uint32_t cp) {
    return cp == '"' || cp == '*' || cp == '<' || cp == '>' ||
           cp == '?' || cp == '\\' || cp == '|';
}

static BOOL linuxfs_validate_name(const struct linuxfs_label_rule *rule,
                                  NSString *name,
                                  NSString **corrected) {
    if (![name isKindOfClass:[NSString class]]) {
        if (corrected != NULL) {
            *corrected = @"";
        }
        return NO;
    }

    NSUInteger len = [name length];
    NSMutableString *out = (corrected != NULL) ? [NSMutableString string] : nil;
    NSUInteger used = 0;
    BOOL valid = YES;

    for (NSUInteger i = 0; i < len; ) {
        unichar u1 = [name characterAtIndex:i];
        unichar pair[2];
        uint32_t cp;
        NSUInteger step;
        NSUInteger u16_cost;
        NSUInteger u8_cost;

        pair[0] = u1;
        if (u1 >= 0xD800u && u1 <= 0xDBFFu) {
            if (i + 1 < len) {
                unichar u2 = [name characterAtIndex:i + 1];
                if (u2 >= 0xDC00u && u2 <= 0xDFFFu) {
                    pair[1] = u2;
                    cp = 0x10000u + (((uint32_t)(u1 - 0xD800u) << 10) |
                                     (uint32_t)(u2 - 0xDC00u));
                    step = 2;
                    u16_cost = 2;
                    u8_cost = 4;
                } else {
                    valid = NO;
                    i += 1;
                    continue;
                }
            } else {
                valid = NO;
                i += 1;
                continue;
            }
        } else if (u1 >= 0xDC00u && u1 <= 0xDFFFu) {
            valid = NO;
            i += 1;
            continue;
        } else {
            cp = (uint32_t)u1;
            step = 1;
            u16_cost = 1;
            u8_cost = (cp < 0x80u) ? 1u : (cp < 0x800u ? 2u : 3u);
        }

        if (cp < 0x20u || cp == 0x7Fu || cp == '/') {
            valid = NO;
            i += step;
            continue;
        }
        if (rule->forbid_colon && cp == ':') {
            valid = NO;
            i += step;
            continue;
        }
        if (rule->forbid_ntfs && is_disallowed_ntfs_char(cp)) {
            valid = NO;
            i += step;
            continue;
        }
        if (used == 0 && cp == '.') {
            valid = NO;
            i += step;
            continue;
        }

        NSUInteger cost = rule->use_utf16 ? u16_cost : u8_cost;
        if (cost > rule->max_len - used) {
            valid = NO;
            break;
        }

        used += cost;
        if (out != nil) {
            CFStringAppendCharacters((CFMutableStringRef)out, pair, (CFIndex)step);
        }
        i += step;
    }

    if (used == 0) {
        valid = NO;
    }
    if (corrected != NULL) {
        NSString *result = valid ? name : out;
        *corrected = [[result copy] autorelease];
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
    const struct linuxfs_label_rule *rule = find_rule_for_fs(self);
    if (rule != NULL) {
        return linuxfs_validate_name(rule, name, NULL);
    }
    return [self linuxfs_mip_isValidName:name];
}

- (BOOL)linuxfs_mip_isValidName:(NSString *)name correctedName:(NSString **)corrected {
    const struct linuxfs_label_rule *rule = find_rule_for_fs(self);
    if (rule != NULL) {
        return linuxfs_validate_name(rule, name, corrected);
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
