#import "Patches/UBlockOrigin/UBlockOrigin.h"
#import <libkern/OSCacheControl.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach-o/loader.h>
#import <mach/mach.h>

// Chromium decides an extension is "affected by the MV2 deprecation" in five inlined copies of
// manifest_v2_util::IsExtensionAffected, each starting
//     ldr  wA, [xB, #0x50]      ; extension->manifest_version()
//     cmp  wA, #2
// and then, depending on how that Dia's Chromium was compiled, either
//     b.gt <not affected>       ; up to Dia 1.60: the type and location checks follow
// or
//     b.le <affected?>          ; Dia 1.61 (Chromium 159) on: <not affected> follows, and the branch target
//                               ; holds the type and location checks
// The checks load extension->manifest_ (ldr xC, [xB, #0x228]) and test location == kComponent (5) ||
// location == kExternalComponent (10). Turning b.gt into b, or b.le into a nop, makes every extension take the path
// an MV3 one does, as in Helium's source patch. A match without the location checks (the MV2 default content
// security policy) is left alone.
typedef NS_ENUM(uint8_t, DPGateKind) { DPGateSkip = 1, DPGateFallThrough = 2 };
static const NSUInteger DPGateCount = 5;
static const uint32_t DPNop = 0xD503201F;

static BOOL DPChecksLocation(const uint32_t *code, int length) {
    BOOL component = NO, external = NO;
    for (int k = 0; k < length; k++) {
        uint32_t ins = code[k];
        int imm = -1;
        if ((ins & 0xFFC0001F) == 0x7100001F) imm = (ins >> 10) & 0xFFF;  // cmp wN, #imm
        else if ((ins & 0xFFE00C10) == 0x7A400800) imm = (ins >> 16) & 31;  // ccmp wN, #imm, #nzcv, cond
        component |= imm == 5;
        external |= imm == 10;
    }
    return component && external;
}

static BOOL DPLoadsManifest(uint32_t ins, uint32_t base) { return (ins & 0xFFFFFFE0) == (0xF9400000 | 0x45 << 10 | base << 5); }

// The kind of gate at text[i] of count words, or 0.
static DPGateKind DPGateAt(const uint32_t *text, size_t count, size_t i) {
    if (i + 24 >= count) return 0;
    uint32_t load = text[i];
    if ((load & 0xFFFFFC00) != 0xB9405000) return 0;  // ldr wA, [xB, #0x50]
    uint32_t a = load & 31, b = (load >> 5) & 31, branch = text[i + 2];
    if (text[i + 1] != (0x7100081F | a << 5)) return 0;  // cmp wA, #2
    if ((branch & 0xFF00001F) == 0x5400000C) {  // b.gt
        BOOL manifest = NO;
        for (int k = 3; k < 11; k++) manifest |= DPLoadsManifest(text[i + k], b);
        return manifest && DPChecksLocation(text + i + 3, 20) ? DPGateSkip : 0;
    }
    if ((branch & 0xFF00001F) == 0x5400000D) {  // b.le, forward
        int32_t offset = (int32_t)(((branch >> 5) & 0x7FFFF) << 13) >> 13;
        if (offset <= 0 || i + 2 + (size_t)offset + 24 >= count) return 0;
        const uint32_t *target = text + i + 2 + offset;
        return DPLoadsManifest(target[0], b) && DPChecksLocation(target, 24) ? DPGateFallThrough : 0;
    }
    return 0;
}

// Offsets, in words from the start of text, of every gate, with their kinds.
static NSArray<NSNumber *> *DPFindGates(const uint32_t *text, size_t count, NSMutableArray<NSNumber *> *kinds) {
    NSMutableArray<NSNumber *> *gates = [NSMutableArray array];
    for (size_t i = 0; i + 24 < count; i++) {
        if ((text[i] & 0xFFFFFC00) != 0xB9405000) continue;
        DPGateKind kind = DPGateAt(text, count, i);
        if (!kind) continue;
        [gates addObject:@(i)];
        [kinds addObject:@(kind)];
    }
    return gates;
}

// A full set is five gates, all compiled the same way.
static NSString *DPGateProblem(NSArray<NSNumber *> *kinds) {
    NSCountedSet *counts = [[NSCountedSet alloc] initWithArray:kinds];
    if (kinds.count == DPGateCount && counts.count == 1) return nil;
    return [NSString stringWithFormat:@"This Dia checks extensions differently (%lu checks found, not %lu).", (unsigned long)kinds.count, (unsigned long)DPGateCount];
}

static BOOL DPOpenGate(uint32_t *branch, DPGateKind kind) {
    int32_t offset = (int32_t)(((*branch >> 5) & 0x7FFFF) << 13) >> 13;
    uint32_t replacement = kind == DPGateSkip ? 0x14000000 | ((uint32_t)offset & 0x3FFFFFF) : DPNop;  // b, to the same place
    vm_address_t page = (vm_address_t)branch & ~(vm_address_t)(vm_page_size - 1);
    if (vm_protect(mach_task_self(), page, vm_page_size, NO, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY)) return NO;
    *branch = replacement;
    kern_return_t back = vm_protect(mach_task_self(), page, vm_page_size, NO, VM_PROT_READ | VM_PROT_EXECUTE);
    sys_icache_invalidate(branch, 4);
    return back == KERN_SUCCESS;
}

static NSString *DPImageUUID(const struct mach_header_64 *header) {
    const struct load_command *command = (const void *)(header + 1);
    for (uint32_t n = 0; n < header->ncmds; n++, command = (const void *)((const uint8_t *)command + command->cmdsize))
        if (command->cmd == LC_UUID) return [[NSUUID alloc] initWithUUIDBytes:((const struct uuid_command *)command)->uuid].UUIDString;
    return nil;
}

// Bumped whenever the matching changes, so what an older matcher found is never reused.
static const NSInteger DPGateMatcher = 2;

static NSString *DPGateCache(void) { return [DPAppSupport(@"DiaPatches") stringByAppendingPathComponent:@"mv2-gates.plist"]; }

// Finding the gates reads all of ArcCore's code, 200 MB or more, so what was found (even nothing) is kept for that
// build, and each kept offset is checked again before it's used. nil means nothing usable is kept.
static NSArray<NSNumber *> *DPCachedGates(NSString *uuid, const uint32_t *text, size_t count, NSMutableArray<NSNumber *> *kinds) {
    NSDictionary *cache = uuid ? [NSDictionary dictionaryWithContentsOfFile:DPGateCache()] : nil;
    BOOL same = [cache isKindOfClass:NSDictionary.class] && [cache[@"uuid"] isEqual:uuid] && [cache[@"matcher"] isEqual:@(DPGateMatcher)];
    NSArray *offsets = same ? cache[@"offsets"] : nil;
    if (![offsets isKindOfClass:NSArray.class]) return nil;
    for (NSNumber *offset in offsets) {
        DPGateKind kind = [offset isKindOfClass:NSNumber.class] ? DPGateAt(text, count, offset.unsignedLongLongValue) : 0;
        if (!kind) return [kinds removeAllObjects], nil;
        [kinds addObject:@(kind)];
    }
    return offsets;
}

NSString *DPOpenMV2Gates(void) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        if (!strstr(_dyld_get_image_name(i), "/ArcCore.framework/")) continue;
        const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(i);
        unsigned long size = 0;
        uint32_t *text = (uint32_t *)getsectiondata(header, "__TEXT", "__text", &size);
        if (!text) return @"Dia's code wasn't found.";
        NSString *uuid = DPImageUUID(header);
        NSMutableArray<NSNumber *> *kinds = [NSMutableArray array];
        NSArray<NSNumber *> *gates = DPCachedGates(uuid, text, size / 4, kinds);
        if (!gates) {
            gates = DPFindGates(text, size / 4, kinds);
            if (uuid) [@{ @"uuid" : uuid, @"matcher" : @(DPGateMatcher), @"offsets" : gates } writeToFile:DPGateCache() atomically:YES];
        }
        NSString *problem = DPGateProblem(kinds);
        if (problem) return problem;
        for (NSUInteger n = 0; n < gates.count; n++)
            if (!DPOpenGate(text + gates[n].unsignedLongLongValue, (DPGateKind)kinds[n].unsignedCharValue)) return @"Dia's code couldn't be changed.";
        return nil;
    }
    return @"Dia's code wasn't found.";
}
