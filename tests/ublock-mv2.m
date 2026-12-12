// Checks that uBlock Origin finds Chromium's five MV2 gates in both compiled shapes (b.gt up to Dia 1.60, b.le from
// Dia 1.61, near or far), refuses partial or mixed sets, and trusts what it remembered only for the same ArcCore build.
#import <Foundation/Foundation.h>
#include "Patches/UBlockOrigin/MV2.m"

static NSString *gHome;
NSString *DPAppSupport(NSString *path) { return [gHome stringByAppendingPathComponent:path]; }

static int gFailures;
static void expect(BOOL ok, NSString *what) {
    printf("%s %s\n", ok ? "ok  " : "FAIL", what.UTF8String);
    if (!ok) gFailures++;
}

static const uint32_t kRet = 0xD65F03C0;
static uint32_t ldrVersion(uint32_t a, uint32_t b) { return 0xB9405000 | b << 5 | a; }
static uint32_t cmpImm(uint32_t a, uint32_t imm) { return 0x7100001F | imm << 10 | a << 5; }
static uint32_t ccmpImm(uint32_t a, uint32_t imm) { return 0x7A400800 | imm << 16 | a << 5 | 0x4; }
static uint32_t ldrManifest(uint32_t c, uint32_t b) { return 0xF9400000 | 0x45 << 10 | b << 5 | c; }
static uint32_t branch(uint32_t cond, int32_t words) { return 0x54000000 | ((uint32_t)words & 0x7FFFF) << 5 | cond; }

static void nops(NSMutableData *code, int count) {
    for (int i = 0; i < count; i++) [code appendBytes:&DPNop length:4];
}

// Up to Dia 1.60: ldr; cmp #2; b.gt out; ldr manifest; cmp #5; ccmp #10.
static void addSkip(NSMutableData *code, BOOL location) {
    nops(code, 40);
    uint32_t words[] = { ldrVersion(8, 22), cmpImm(8, 2), branch(0xC, 12), DPNop, ldrManifest(8, 22), cmpImm(9, location ? 5 : 6),
                         ccmpImm(9, location ? 10 : 11), DPNop };
    [code appendBytes:words length:sizeof words];
}

// Dia 1.61: ldr; cmp #2; b.le check; (not affected) ... ret; check: ldr manifest; cmp #5; ccmp #10. `gap` words apart.
static void addFallThrough(NSMutableData *code, BOOL location, int gap) {
    nops(code, 40);
    uint32_t head[] = { ldrVersion(8, 1), cmpImm(8, 2), branch(0xD, gap + 2) };
    [code appendBytes:head length:sizeof head];
    nops(code, gap);
    [code appendBytes:&kRet length:4];
    uint32_t check[] = { ldrManifest(9, 1), cmpImm(8, location ? 5 : 6), ccmpImm(8, location ? 10 : 11), kRet };
    [code appendBytes:check length:sizeof check];
}

static NSMutableData *build(int skips, int fallThroughs, BOOL location) {
    NSMutableData *code = [NSMutableData data];
    for (int n = 0; n < skips; n++) addSkip(code, location);
    for (int n = 0; n < fallThroughs; n++) addFallThrough(code, location, n % 2 ? 240 : 1);  // Dia 1.61 has both
    nops(code, 80);
    return code;
}

static NSString *problemIn(NSData *code, NSMutableArray<NSNumber *> *kinds, NSArray<NSNumber *> **gates) {
    NSArray<NSNumber *> *found = DPFindGates(code.bytes, code.length / 4, kinds);
    if (gates) *gates = found;
    return DPGateProblem(kinds);
}

int main(void) {
    @autoreleasepool {
        gHome = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID UUID].UUIDString];
        [NSFileManager.defaultManager createDirectoryAtPath:[gHome stringByAppendingPathComponent:@"DiaPatches"] withIntermediateDirectories:YES attributes:nil error:nil];

        NSMutableArray<NSNumber *> *kinds = [NSMutableArray array];
        expect(!problemIn(build(5, 0, YES), kinds, NULL) && [kinds isEqual:(@[ @1, @1, @1, @1, @1 ])], @"five b.gt gates (Dia 1.60 and older) are a full set");
        [kinds removeAllObjects];
        NSArray<NSNumber *> *gates;
        NSMutableData *current = build(0, 5, YES);
        expect(!problemIn(current, kinds, &gates) && [kinds isEqual:(@[ @2, @2, @2, @2, @2 ])], @"five b.le gates, near and far (Dia 1.61), are a full set");
        [kinds removeAllObjects];
        expect(problemIn(build(0, 3, YES), kinds, NULL) != nil, @"three b.le gates are refused");
        [kinds removeAllObjects];
        expect(problemIn(build(4, 0, YES), kinds, NULL) != nil, @"four b.gt gates are refused");
        [kinds removeAllObjects];
        expect(problemIn(build(3, 2, YES), kinds, NULL) != nil, @"five gates of mixed shapes are refused");
        [kinds removeAllObjects];
        expect(problemIn(build(5, 5, NO), kinds, NULL) != nil && kinds.count == 0, @"version checks without the location checks aren't gates");
        NSMutableData *cut = build(0, 1, YES);
        [cut setLength:cut.length - 80 * 4 - 8];  // the far check runs off the end
        [kinds removeAllObjects];
        expect(DPFindGates(cut.bytes, cut.length / 4, kinds).count == 0, @"a b.le whose target runs past the code isn't read");

        const uint32_t *text = current.bytes;
        size_t count = current.length / 4;
        [@{ @"uuid" : @"build-a", @"matcher" : @(DPGateMatcher), @"offsets" : gates } writeToFile:DPGateCache() atomically:YES];
        [kinds removeAllObjects];
        expect([DPCachedGates(@"build-a", text, count, kinds) isEqual:gates] && [kinds isEqual:(@[ @2, @2, @2, @2, @2 ])], @"remembered gates are used for the same build");
        [kinds removeAllObjects];
        expect(DPCachedGates(@"build-b", text, count, kinds) == nil, @"remembered gates are ignored for another build");
        expect(DPCachedGates(nil, text, count, kinds) == nil, @"a build without a UUID always reads the code");
        NSMutableArray *moved = [gates mutableCopy];
        moved[1] = @([gates[1] unsignedLongLongValue] + 1);
        [@{ @"uuid" : @"build-a", @"matcher" : @(DPGateMatcher), @"offsets" : moved } writeToFile:DPGateCache() atomically:YES];
        expect(DPCachedGates(@"build-a", text, count, kinds) == nil && kinds.count == 0, @"a remembered offset that isn't a gate sends it back to reading the code");
        [@{ @"uuid" : @"build-a", @"matcher" : @(DPGateMatcher), @"offsets" : @[ @(count) ] } writeToFile:DPGateCache() atomically:YES];
        expect(DPCachedGates(@"build-a", text, count, kinds) == nil, @"a remembered offset past the code is ignored");
        [@"garbage" writeToFile:DPGateCache() atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        expect(DPCachedGates(@"build-a", text, count, kinds) == nil, @"an unreadable cache is ignored");
        [@{ @"uuid" : @"build-a", @"offsets" : [gates subarrayWithRange:NSMakeRange(0, 3)] } writeToFile:DPGateCache() atomically:YES];
        expect(DPCachedGates(@"build-a", text, count, kinds) == nil, @"what an older matcher remembered is read again, even when each offset still matches");
        [kinds removeAllObjects];
        [@{ @"uuid" : @"build-c", @"matcher" : @(DPGateMatcher), @"offsets" : @[] } writeToFile:DPGateCache() atomically:YES];
        NSArray *none = DPCachedGates(@"build-c", text, count, kinds);
        expect(none && none.count == 0 && DPGateProblem(kinds), @"a build known to have no gates stays unavailable without reading the code");

        [NSFileManager.defaultManager removeItemAtPath:gHome error:nil];
    }
    return gFailures != 0;
}
