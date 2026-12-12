#import "StdPatch/StdPatch.h"
#import "Updates/Updates.h"

// A launch that isn't paused, in safe mode or already started again gets the flag; every other one doesn't.

BOOL DPTesting = YES;
void DPHandOffAndQuit(NSArray<NSString *> *args) {}
BOOL DPSavedOn(DPPatch *patch) { return patch->on; }
NSString *DPAppSupport(NSString *path) { return [@"/Users/test/Library/Application Support" stringByAppendingPathComponent:path]; }

#import "StdPatch/Extensions.m"
#import "Patches/CommandLineControl/CommandLineControl.m"

static int failures;
static void expect(BOOL ok, NSString *what) {
    if (ok) return;
    failures++;
    printf("FAIL %s\n", what.UTF8String);
}

static NSString *DPMakeFolder(NSDictionary *state, BOOL paused) {
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID UUID].UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    if (state) [state writeToFile:[folder stringByAppendingPathComponent:@"safe-mode.plist"] atomically:YES];
    if (paused) [NSData.data writeToFile:[folder stringByAppendingPathComponent:@"paused"] atomically:YES];
    return folder;
}

int main(void) {
    @autoreleasepool {
        NSArray *plain = @[ @"/Applications/Dia.app/Contents/MacOS/Dia" ];
        NSString *clean = DPMakeFolder(nil, NO);
        expect(DPScriptingRestartBlocker(clean, plain, YES, NO) == nil, @"a normal launch with the setting on starts Dia again");
        expect([DPScriptingRestartBlocker(clean, plain, NO, NO) containsString:@"off"], @"the setting off never restarts");
        expect([DPScriptingRestartBlocker(clean, [plain arrayByAddingObject:@"--enable-applescript-javascript"], YES, NO) containsString:@"already has"],
               @"a launch that has the flag isn't restarted");
        expect([DPScriptingRestartBlocker(clean, plain, YES, YES) containsString:@"already started again"], @"a second restart is refused");
        expect([DPScriptingRestartBlocker(DPMakeFolder(nil, YES), plain, YES, NO) containsString:@"paused"], @"paused: no restart");
        expect([DPScriptingRestartBlocker(DPMakeFolder(@{ @"level": @1, @"build": @"x" }, NO), plain, YES, NO) containsString:@"safe mode"], @"safe mode level 1: no restart");
        expect([DPScriptingRestartBlocker(DPMakeFolder(@{ @"level": @2 }, NO), plain, YES, NO) containsString:@"safe mode"], @"safe mode level 2: no restart");
        expect(DPScriptingRestartBlocker(DPMakeFolder(@{ @"level": @0, @"crashes": @1 }, NO), plain, YES, NO) == nil, @"safe mode level 0: restarts");
        expect(DPScriptingRestartBlocker(@"/nonexistent/folder", plain, YES, NO) == nil, @"no saved state: restarts");
    }
    if (failures) return 1;
    printf("command-line-control: all checks passed\n");
    return 0;
}
