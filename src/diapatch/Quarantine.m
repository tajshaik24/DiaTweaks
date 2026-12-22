#import "Quarantine.h"
#include <fts.h>
#include <sys/stat.h>
#include <sys/xattr.h>

static const char kQuarantine[] = "com.apple.quarantine";

static BOOL hasQuarantine(const char *path) { return getxattr(path, kQuarantine, NULL, 0, 0, XATTR_NOFOLLOW) >= 0; }

BOOL DPHasQuarantine(NSString *path) { return hasQuarantine(path.fileSystemRepresentation); }

// Whether macOS refuses to run or load this marked item: Mach-O code, an executable script, a dylib or bundle by name,
// or an app. Data that Dia writes (JSON, the passkey extension's scripts, sockets) is marked too, but loads fine, and
// so does an extension's JavaScript that happens to have the executable bit (uBlock Origin's scriptlets.js has it).
static BOOL isCode(FTSENT *entry) {
    NSString *name = @(entry->fts_name);
    if ([@[ @"app", @"framework", @"bundle", @"dylib", @"so" ] containsObject:name.pathExtension.lowercaseString]) return YES;
    if (entry->fts_info != FTS_F) return NO;
    uint32_t magic = 0;
    FILE *file = fopen(entry->fts_accpath, "rb");
    if (!file) return NO;
    size_t read = fread(&magic, sizeof magic, 1, file);
    fclose(file);
    if (read != 1) return NO;
    if (magic == 0xfeedfacf || magic == 0xcffaedfe || magic == 0xfeedface || magic == 0xcefaedfe || magic == 0xcafebabe
        || magic == 0xbebafeca)
        return YES;
    BOOL shebang = ((const char *)&magic)[0] == '#' && ((const char *)&magic)[1] == '!';
    return shebang && (entry->fts_statp->st_mode & (S_IXUSR | S_IXGRP | S_IXOTH));
}

// App Icon's Dock tiles (icons/builds/<build>/tiles/*.app): stand-in bundles Dia writes so IconServices draws the chosen
// icon. Nothing opens them, so their mark does no harm, and Dia marks each new one again.
static BOOL isIconTiles(FTSENT *entry) {
    if (entry->fts_info != FTS_D || strcmp(entry->fts_name, "tiles") != 0) return NO;
    NSString *path = @(entry->fts_path);
    return [path.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:@"builds"];
}

// Visits root and everything under it without following symlinks or crossing into other volumes.
static NSUInteger walk(NSString *root, BOOL strip, BOOL stopAtFirst, BOOL codeOnly) {
    char *paths[] = { (char *)root.fileSystemRepresentation, NULL };
    FTS *tree = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!tree) return 0;
    NSUInteger count = 0;
    FTSENT *entry;
    while ((entry = fts_read(tree))) {
        if (codeOnly && isIconTiles(entry)) {
            fts_set(tree, entry, FTS_SKIP);
            continue;
        }
        if (entry->fts_info == FTS_DP || entry->fts_info == FTS_ERR || entry->fts_info == FTS_NS || !hasQuarantine(entry->fts_path)) continue;
        if (codeOnly && !isCode(entry)) continue;
        count++;
        if (strip) removexattr(entry->fts_path, kQuarantine, XATTR_NOFOLLOW);
        if (stopAtFirst) break;
    }
    fts_close(tree);
    return count;
}

BOOL DPTreeHasQuarantine(NSString *root) { return walk(root, NO, YES, NO) > 0; }

BOOL DPTreeHasQuarantinedCode(NSString *root) { return walk(root, NO, YES, YES) > 0; }

NSUInteger DPStripQuarantineTree(NSString *root) { return walk(root, YES, NO, NO); }

BOOL DPRestoreFromTrash(NSString *trash, NSString *path) {
    NSFileManager *files = NSFileManager.defaultManager;
    if ([files fileExistsAtPath:path]) return YES;
    NSString *stem = path.lastPathComponent.stringByDeletingPathExtension, *extension = path.pathExtension;
    NSString *newest = nil;
    NSDate *newestDate = nil;
    for (NSString *name in [files contentsOfDirectoryAtPath:trash error:NULL]) {
        BOOL copy = [name isEqualToString:path.lastPathComponent]
            || ([name hasPrefix:[stem stringByAppendingString:@" "]] && [name.pathExtension isEqualToString:extension]
                && [[name.stringByDeletingPathExtension substringFromIndex:stem.length + 1] integerValue] > 1);
        NSDate *date = copy ? [files attributesOfItemAtPath:[trash stringByAppendingPathComponent:name] error:NULL].fileModificationDate : nil;
        if (date && (!newestDate || [date compare:newestDate] == NSOrderedDescending)) newest = name, newestDate = date;
    }
    return newest && [files moveItemAtPath:[trash stringByAppendingPathComponent:newest] toPath:path error:NULL];
}
