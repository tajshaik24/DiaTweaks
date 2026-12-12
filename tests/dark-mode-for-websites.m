#import "StdPatch/StdPatch.h"
#import "Updates/Updates.h"

static NSArray<NSString *> *seen;

@interface ArcBrowserApplicationConfiguration : NSObject
- (id)init:(int)argc argv:(NSArray<NSString *> *)argv profilePath:(NSString *)profilePath applicationID:(NSUInteger)applicationID
         isProduction:(BOOL)isProduction sessionRestorationPolicy:(NSUInteger)restorationPolicy shouldLoadAllProfilesAtStartup:(BOOL)loadAllProfiles
         quitRunLoopOnTermination:(BOOL)quitRunLoop userDefaultsSuiteName:(NSString *)suiteName;
@end
@implementation ArcBrowserApplicationConfiguration
- (id)init:(int)argc argv:(NSArray<NSString *> *)argv profilePath:(NSString *)profilePath applicationID:(NSUInteger)applicationID
         isProduction:(BOOL)isProduction sessionRestorationPolicy:(NSUInteger)restorationPolicy shouldLoadAllProfilesAtStartup:(BOOL)loadAllProfiles
         quitRunLoopOnTermination:(BOOL)quitRunLoop userDefaultsSuiteName:(NSString *)suiteName {
    seen = argv;
    return [super init];
}
@end

BOOL DPTesting = YES;
static NSArray<NSString *> *lastHandOff;
void DPHandOffAndQuit(NSArray<NSString *> *args) { lastHandOff = args; }
BOOL DPSavedOn(DPPatch *patch) { return patch->on; }
NSString *DPAppSupport(NSString *path) { return [@"/Users/test/Library/Application Support" stringByAppendingPathComponent:path]; }

#import "StdPatch/Extensions.m"
#import "Patches/DarkModeForWebsites/DarkModeForWebsites.m"

static NSArray<NSString *> *DPRunConfig(NSArray<NSString *> *argv) {
    (void)[[ArcBrowserApplicationConfiguration alloc] init:(int)argv.count argv:argv profilePath:@"" applicationID:1 isProduction:YES
                                  sessionRestorationPolicy:0 shouldLoadAllProfilesAtStartup:NO quitRunLoopOnTermination:NO userDefaultsSuiteName:nil];
    return seen;
}

static NSString *DPFeatures(NSArray<NSString *> *args, NSString *flag) {
    NSArray<NSString *> *found = [args filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@", flag]];
    NSCAssert(found.count <= 1, @"%@ appears once, got %@", flag, found);
    return found.firstObject;
}

int main(void) {
    @autoreleasepool {
        NSString *dia = @"/Applications/Dia.app/Contents/MacOS/Dia";
        NSString *flag = @"--enable-features=";

        DPDarkModeForWebsites.on = YES;
        DPInstallDarkModeForWebsites();
        NSCAssert([DPFeatures(DPRunConfig(@[ dia ]), flag) isEqual:@"--enable-features=WebContentsForceDark"], @"on adds the feature");

        NSArray<NSString *> *merged = DPRunConfig(@[ dia, @"--enable-features=Foo,Bar", @"--disable-features=Baz", @"--enable-features=Qux" ]);
        NSCAssert([DPFeatures(merged, flag) isEqual:@"--enable-features=Foo,Bar,Qux,WebContentsForceDark"], @"on keeps other features, got %@", merged);
        NSCAssert([DPFeatures(merged, @"--disable-features=") isEqual:@"--disable-features=Baz"], @"on leaves disabled features alone");

        merged = DPRunConfig(@[ dia, @"--enable-features=WebContentsForceDark,Foo" ]);
        NSCAssert([DPFeatures(merged, flag) isEqual:@"--enable-features=WebContentsForceDark,Foo"], @"a feature already listed isn't repeated, got %@", merged);

        // A relaunch repeats the flags Dia ran with, so turning it off has to take the feature out of them.
        // Each launch of Dia starts with no flags added.
        [DPAddedFlags removeAllObjects];
        [DPDroppedFlags removeAllObjects];
        DPDarkModeForWebsites.on = NO;
        DPInstallDarkModeForWebsites();
        merged = DPRunConfig(@[ dia, @"--enable-features=Foo,WebContentsForceDark,Bar" ]);
        NSCAssert([DPFeatures(merged, flag) isEqual:@"--enable-features=Foo,Bar"], @"off removes only the feature, got %@", merged);
        merged = DPRunConfig(@[ dia, @"--enable-features=WebContentsForceDark" ]);
        NSCAssert(!DPFeatures(merged, flag), @"off leaves no empty --enable-features, got %@", merged);
        merged = DPRunConfig(@[ dia ]);
        NSCAssert(!DPFeatures(merged, flag), @"off adds nothing, got %@", merged);

        // Turning it on or off in Settings asks for a relaunch only when the running Dia differs, and only outside tests.
        DPTesting = NO;
        DPDarkModeForWebsites.on = NO;
        DPApplyDarkModeForWebsites(&DPDarkModeForWebsites);
        NSCAssert(!lastHandOff, @"nothing to relaunch when it matches what Dia launched with");
        DPTesting = YES;
    }
    puts("dark-mode-for-websites: ok");
    return 0;
}
