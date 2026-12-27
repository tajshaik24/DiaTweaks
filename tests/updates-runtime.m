#import <AppKit/AppKit.h>
#import <sys/stat.h>
#import "StdPatch/StdPatch.h"
#import "Updates/Updates.h"
#import "Settings/Settings.h"

static NSString *DPTestSupport;
static NSMutableArray<NSArray<NSString *> *> *DPLaunchedArgs;
static int DPTerminateCount;

NSString *DPAppSupport(NSString *path) { return [DPTestSupport stringByAppendingPathComponent:path]; }
void DPOnLaunch(void (^block)(void)) {}
void DPOnQuit(void (^block)(void)) {}
void DPOnMenuItem(NSString *menu, NSString *titlePrefix, void (^action)(void)) {}
void DPHook(const char *className, SEL sel, IMP replacement) {}
IMP DPOriginalIMP(id object, SEL sel, IMP replacement) { return NULL; }
IMP DPPushOriginalIMP(id object, SEL sel, IMP replacement, DPHookFrame *frame) { return NULL; }
void DPPopOriginalIMP(DPHookFrame *frame) {}
void DPSetHint(NSView *view, NSString *text) {}
NSString *DPHintOf(NSView *view) { return nil; }
NSString *DPWhyDisabled(DPPatch *patch) { return nil; }
NSString *DPWhyHidden(DPPatch *patch) { return nil; }
NSString *DPWhyHiddenBy(DPPatch *disabler) { return nil; }
DPPatch *DPRequired(DPPatch *patch) { return nil; }
DPPatch *DPPatchNamed(NSString *key) { return nil; }
DPPatch *const *DPPatches;
NSUInteger DPPatchCount;
NSInteger DPSafeMode;
BOOL DPPaused, DPPausedAtLaunch;

@interface NSApplication (DPTestTerminate)
- (void)dp_testTerminate:(id)sender;
@end
@implementation NSApplication (DPTestTerminate)
- (void)dp_testTerminate:(id)sender { DPTerminateCount++; }
@end

static NSString *DPTestDomain(void) { return [NSString stringWithFormat:@"com.diapatches.updates-test.%d", getpid()]; }

@interface NSUserDefaults (DPUpdatesTest)
- (instancetype)dp_updatesInitWithSuiteName:(NSString *)suite;
@end
@implementation NSUserDefaults (DPUpdatesTest)
- (instancetype)dp_updatesInitWithSuiteName:(NSString *)suite {
    return [self dp_updatesInitWithSuiteName:[suite isEqual:@"com.diapatches"] ? DPTestDomain() : suite];
}
@end

#import "Updates/Updates.m"
#import "Updates/UpdateWindow.m"
#import "Settings/Controls.m"
#import "Settings/SoftwareUpdate.m"

static int failures;
static void expect(BOOL ok, NSString *what) {
    if (ok) return;
    failures++;
    printf("FAIL %s\n", what.UTF8String);
}

static void pumpUntil(BOOL (^done)(void), NSTimeInterval timeout) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!done() && limit.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
}

static NSUInteger countInvocations(NSString *path, NSString *needle) {
    NSString *log = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    return [[log componentsSeparatedByString:needle] count] - 1;
}

static void writeStubCLI(NSString *path, NSString *script) {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [script writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    chmod(path.fileSystemRepresentation, 0755);
}

static BOOL hasButton(NSView *root, NSString *title) {
    return DPFindView(root, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqual:title]; }) != nil;
}

static BOOL hasLabelText(NSView *root, NSString *needle) {
    return DPFindView(root, ^BOOL(NSView *v) {
        return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue containsString:needle];
    }) != nil;
}

int main(void) {
    @autoreleasepool {
        unsetenv("DIATWEAKS_DOMAIN");
        [NSApplication sharedApplication];
        method_exchangeImplementations(class_getInstanceMethod(NSUserDefaults.class, @selector(initWithSuiteName:)),
                                       class_getInstanceMethod(NSUserDefaults.class, @selector(dp_updatesInitWithSuiteName:)));
        method_exchangeImplementations(class_getInstanceMethod(NSApplication.class, @selector(terminate:)),
                                       class_getInstanceMethod(NSApplication.class, @selector(dp_testTerminate:)));

        NSString *temp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID UUID].UUIDString];
        DPTestSupport = temp;
        NSString *cli = DPSupport(@"bin/diapatch");
        NSString *flagFile = [temp stringByAppendingPathComponent:@"staged.flag"];
        NSString *gateFile = [temp stringByAppendingPathComponent:@"gate.flag"];
        NSString *unpatchFile = [temp stringByAppendingPathComponent:@"unpatch.flag"];
        NSString *logFile = [temp stringByAppendingPathComponent:@"invocations.log"];

        __block BOOL gotMissing = NO;
        __block NSString *missingOut = @"x", *missingReason = nil;
        DPRunCLIReporting(@[@"check"], ^(NSString *output, NSString *reason) {
            missingOut = output;
            missingReason = reason;
            gotMissing = YES;
        });
        pumpUntil(^BOOL { return gotMissing; }, 3);
        expect(gotMissing && !missingOut && missingReason.length > 0, @"missing diapatch reports launch error reason");

        writeStubCLI(cli, [NSString stringWithFormat:
            @"#!/bin/sh\n"
            @"echo \"$*\" >> \"%@\"\n"
            @"if [ \"$1\" = \"noisy\" ]; then\n"
            @"  python3 -c 'import sys; sys.stderr.write(\"e\"*160000); sys.stderr.flush(); sys.stdout.write(\"ok\\n\")'\n"
            @"  exit 0\n"
            @"fi\n"
            @"if [ \"$1\" = \"update\" ]; then\n"
            @"  sleep 0.15\n"
            @"  touch \"%@\"\n"
            @"  echo staged\n"
            @"  exit 0\n"
            @"fi\n"
            @"if [ \"$1\" = \"check\" ]; then\n"
            @"  if [ -f \"%@\" ]; then\n"
            @"    rm -f \"%@\"\n"
            @"    sleep 0.35\n"
            @"    printf '{\"dia\":{\"installed\":\"1.58.0 (100)\",\"latest\":\"1.59.0 (200)\",\"size\":100,\"staged\":null,\"available\":true,\"unpatchable\":null,\"error\":null},\"tweaks\":{\"installed\":\"v1.1.9\",\"latest\":\"v1.1.9\",\"size\":0,\"staged\":null,\"available\":false,\"error\":null}}'\n"
            @"    exit 0\n"
            @"  fi\n"
            @"  if [ -f \"%@\" ]; then\n"
            @"    printf '{\"dia\":{\"installed\":\"1.58.0 (100)\",\"latest\":\"1.59.0 (200)\",\"size\":100,\"staged\":null,\"available\":true,\"unpatchable\":\"bad build 200\",\"error\":null},\"tweaks\":{\"installed\":\"v1.1.9\",\"latest\":\"v1.1.9\",\"size\":0,\"staged\":null,\"available\":false,\"error\":null}}'\n"
            @"    exit 0\n"
            @"  fi\n"
            @"  if [ -f \"%@\" ]; then\n"
            @"    printf '{\"dia\":{\"installed\":\"1.58.0 (100)\",\"latest\":null,\"size\":null,\"staged\":\"1.59.0 (200)\",\"available\":false,\"unpatchable\":null,\"error\":\"offline\"},\"tweaks\":{\"installed\":\"v1.1.9\",\"latest\":\"v1.1.9\",\"size\":0,\"staged\":null,\"available\":false,\"error\":null}}'\n"
            @"    exit 0\n"
            @"  fi\n"
            @"  printf '{\"dia\":{\"installed\":\"1.58.0 (100)\",\"latest\":\"1.60.0 (201)\",\"size\":100,\"staged\":null,\"available\":true,\"unpatchable\":null,\"error\":null},\"tweaks\":{\"installed\":\"v1.1.9\",\"latest\":\"v1.1.9\",\"size\":0,\"staged\":null,\"available\":false,\"error\":null}}'\n"
            @"  exit 0\n"
            @"fi\n"
            @"exit 0\n", logFile, flagFile, gateFile, gateFile, unpatchFile, flagFile]);

        __block BOOL gotNoisy = NO;
        __block NSString *noisyOut = nil;
        DPRunCLIReporting(@[@"noisy"], ^(NSString *output, NSString *reason) {
            noisyOut = output;
            gotNoisy = YES;
        });
        pumpUntil(^BOOL { return gotNoisy; }, 5);
        expect(gotNoisy && [noisyOut isEqualToString:@"ok\n"], @"large stderr does not deadlock DPRunCLIReporting");

        DPUpdates *updates = DPUpdates.shared;
        [NSData.data writeToFile:unpatchFile atomically:YES];
        __block BOOL checked = NO;
        [updates check:^{ checked = YES; }];
        pumpUntil(^BOOL { return checked; }, 5);
        expect([updates failed:DPDia] && [[updates failure:DPDia] isEqualToString:@"Bad build 200"], @"unpatchable sets failure, starting with a capital");

        [NSFileManager.defaultManager removeItemAtPath:unpatchFile error:nil];
        checked = NO;
        [updates check:^{ checked = YES; }];
        pumpUntil(^BOOL { return checked; }, 5);
        expect(![updates failed:DPDia], @"stale unpatchable error clears on newer patchable build");

        [NSData.data writeToFile:gateFile atomically:YES];
        __block BOOL staleCheckDone = NO, downloadDone = NO, stagedOnDownloadDone = NO;
        [updates check:^{ staleCheckDone = YES; }];
        [updates download:DPDia then:^{
            downloadDone = YES;
            stagedOnDownloadDone = [updates staged:DPDia];
        }];
        pumpUntil(^BOOL { return downloadDone; }, 5);
        expect(staleCheckDone && downloadDone && stagedOnDownloadDone, @"download finishing during in-flight check triggers fresh check seeing staged build");

        DPSoftwareUpdateView *suView = [[DPSoftwareUpdateView alloc] initWithFrame:NSMakeRect(0, 0, 560, 400)];
        expect(hasLabelText(suView, @"Dia 1.59.0 (200)"), @"Software Update shows staged version when offline");
        expect(!hasLabelText(suView, @"<null>"), @"Software Update never shows <null> for staged version");

        [updates pretend:DPTweaks];
        [updates download:DPTweaks then:nil];
        expect([updates downloading:DPTweaks], @"pretend download marks downloading");
        [updates stopPretending];
        expect(![updates downloading:DPTweaks], @"stopPretending clears downloading state");

        NSString *stagedDia = DPSupport(@"staged/Dia.app");
        NSString *stagedReady = DPSupport(@"staged/ready");
        [NSFileManager.defaultManager createDirectoryAtPath:stagedDia withIntermediateDirectories:YES attributes:nil error:nil];
        [@"" writeToFile:logFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        DPHandedOff = NO;
        DPInstallOnQuit();
        usleep(100000);
        NSString *logAfterUnready = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        expect(![logAfterUnready containsString:@"apply"], @"DPInstallOnQuit skips unready staged Dia.app");

        [NSData.data writeToFile:stagedReady atomically:YES];
        DPInstallOnQuit();
        pumpUntil(^BOOL {
            return [[NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil] containsString:@"apply --wait"];
        }, 3);
        NSString *logAfterReady = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        expect([logAfterReady containsString:@"apply --wait"], @"DPInstallOnQuit launches apply when staged/ready exists");

        [@"" writeToFile:logFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        DPHandOffAndQuit(@[@"uninstall"]);
        expect(DPTerminateCount == 1 && DPHandedOff, @"DPHandOffAndQuit marks handoff and terminates");
        DPHandOffAndQuit(@[@"apply"]);
        expect(DPTerminateCount == 1, @"second DPHandOffAndQuit is deduplicated and does not double-terminate");
        DPInstallOnQuit();
        usleep(150000);
        NSString *logAfterHandoff = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        expect([logAfterHandoff containsString:@"uninstall --wait"] && ![logAfterHandoff containsString:@"apply --wait"],
               @"DPInstallOnQuit and duplicate handoff do not spawn racing apply after DPHandOffAndQuit uninstall");
        pumpUntil(^BOOL { return !DPHandedOff; }, 3);
        expect(!DPHandedOff, @"a helper that ends while Dia is still running clears the handoff");
        DPHandOffAndQuit(@[@"apply"]);
        expect(DPTerminateCount == 2, @"a cancelled quit can be tried again");
        pumpUntil(^BOOL { return !DPHandedOff; }, 3);

        // Creating DPSoftwareUpdateView above starts a check of its own; let it finish, or the check below joins it
        // and gets the previous stub's answer.
        pumpUntil(^BOOL { return !updates.checking; }, 5);
        writeStubCLI(cli, @"#!/bin/sh\nprintf '{\"dia\":null,\"tweaks\":{\"installed\":\"v1.1.9\",\"latest\":\"v1.2.0\",\"size\":10,\"staged\":null,\"available\":true,\"releaseNotes\":\"\",\"error\":null}}'\n");
        checked = NO;
        [updates check:^{ checked = YES; }];
        pumpUntil(^BOOL { return checked; }, 5);
        expect(![updates available:DPDia] && ![updates staged:DPDia] && [updates available:DPTweaks],
               @"non-dictionary dia entry in check JSON handled safely without exception");
        DPSoftwareUpdateView *emptyNotesView = [[DPSoftwareUpdateView alloc] initWithFrame:NSMakeRect(0, 0, 560, 400)];
        expect(!hasLabelText(emptyNotesView, @"Release Notes"), @"empty releaseNotes string does not render broken Release Notes link");
        pumpUntil(^BOOL { return !updates.checking; }, 5);

        // Software Update page: one primary action per state, and a download that shows what diapatch reports.
        expect(hasButton(emptyNotesView, @"Update") && !hasButton(emptyNotesView, @"Download") && !hasButton(emptyNotesView, @"Update Now"),
               @"an available update has one primary action, Update");
        NSString *progressFile = DPSupport(@"progress.json");
        expect([updates run:DPTweaks] == nil, @"no progress file means no run");
        NSDictionary *running = @{ @"version" : @1, @"run" : @"r", @"command" : @"self-update", @"pid" : @(getpid()), @"state" : @"running", @"step" : @"download",
                                   @"steps" : @[ @{ @"id" : @"check", @"doing" : @"Checking for updates" }, @{ @"id" : @"download", @"doing" : @"Downloading" } ],
                                   @"fraction" : @0.25, @"bytesDone" : @12300000, @"bytesTotal" : @48000000 };
        [[NSJSONSerialization dataWithJSONObject:running options:0 error:nil] writeToFile:progressFile atomically:YES];
        NSDictionary *tweaksRun = [updates run:DPTweaks];
        expect([tweaksRun[@"doing"] isEqual:@"Downloading"] && [tweaksRun[@"detail"] isEqual:@"12.3 MB of 48.0 MB"] && fabs([tweaksRun[@"fraction"] doubleValue] - 12.3 / 48) < 1e-9,
               @"a running download reports its step, bytes and fraction");
        expect([updates run:DPDia] == nil, @"another part's run isn't shown for this part");
        expect(fabs([updates progress:DPTweaks] - 12.3 / 48) < 1e-9, @"the page's bar follows the reported fraction");
        NSMutableDictionary *dead = [running mutableCopy];
        dead[@"pid"] = @(getpid() + 3000000);
        [[NSJSONSerialization dataWithJSONObject:dead options:0 error:nil] writeToFile:progressFile atomically:YES];
        expect([updates run:DPTweaks] == nil, @"a run whose process is gone isn't shown");
        NSMutableDictionary *done = [running mutableCopy];
        done[@"state"] = @"failed";
        [[NSJSONSerialization dataWithJSONObject:done options:0 error:nil] writeToFile:progressFile atomically:YES];
        expect([updates run:DPTweaks] == nil, @"a finished run isn't shown");
        [[NSJSONSerialization dataWithJSONObject:running options:0 error:nil] writeToFile:progressFile atomically:YES];
        [updates download:DPTweaks then:nil];
        DPSoftwareUpdateView *workingView = [[DPSoftwareUpdateView alloc] initWithFrame:NSMakeRect(0, 0, 560, 400)];
        expect(hasLabelText(workingView, @"Downloading…") && hasLabelText(workingView, @"12.3 MB of 48.0 MB"),
               @"a download shows the step in words and 12.3 MB of 48.0 MB");
        expect(DPFindView(workingView, ^BOOL(NSView *v) {
            return [v isKindOfClass:NSProgressIndicator.class] && !((NSProgressIndicator *)v).indeterminate && fabs(((NSProgressIndicator *)v).doubleValue - 12.3 / 48) < 0.01;
        }) != nil, @"a download shows a determinate bar at the reported fraction");
        [[NSFileManager defaultManager] removeItemAtPath:progressFile error:nil];
        pumpUntil(^BOOL { return !updates.checking && ![updates downloading:DPTweaks]; }, 5);

        writeStubCLI(cli, [NSString stringWithFormat:@"#!/bin/sh\necho \"$*\" >> \"%@\"\nsleep 0.2\nprintf '{\"dia\":null,\"tweaks\":{\"latest\":\"v1.2.0\",\"available\":true}}'\n", logFile]);
        [@"" writeToFile:logFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        __block int finished = 0;
        for (int i = 0; i < 4; i++) [updates check:^{ finished++; }];
        pumpUntil(^BOOL { return finished == 4; }, 5);
        NSString *checkLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        expect(finished == 4 && [checkLog componentsSeparatedByString:@"check --json"].count == 2, @"overlapping checks share one diapatch run and all hear back");
        expect(![checkLog containsString:@"--fresh"], @"Dia's own checks may reuse the last few minutes' answer");

        // Error text: capital first letter, without breaking macOS, iCloud or command names.
        expect([DPCapitalized(@"installing update failed (simulated): the disk is read-only") isEqualToString:@"Installing update failed (simulated): the disk is read-only"], @"a message from diapatch starts with a capital");
        expect([DPCapitalized(@"macOS wouldn't let DiaTweaks clear the mark") isEqualToString:@"macOS wouldn't let DiaTweaks clear the mark"], @"macOS keeps its lowercase m");
        expect([DPCapitalized(@"iCloud Passwords isn't installed") isEqualToString:@"iCloud Passwords isn't installed"], @"iCloud keeps its lowercase i");
        expect([DPCapitalized(@"diapatch is missing") isEqualToString:@"diapatch is missing"], @"a command name stays lowercase");
        expect([DPCapitalized(@"Couldn’t reach github.com.") isEqualToString:@"Couldn’t reach github.com."], @"a capitalised message is unchanged");
        expect([DPCapitalized(@"") isEqualToString:@""] && !DPCapitalized(nil), @"empty and missing messages stay as they are");
        expect([DPCapitalized(@"x") isEqualToString:@"X"], @"a one-letter message is capitalised");

        // Check for Updates and Check Now ask again; one asked during a background check waits for it, then runs fresh.
        [@"" writeToFile:logFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        __block BOOL nowDone = NO;
        [updates checkNow:^{ nowDone = YES; }];
        pumpUntil(^BOOL { return nowDone; }, 5);
        expect(nowDone && countInvocations(logFile, @"check --json --fresh") == 1, @"a check someone asked for passes --fresh");
        [@"" writeToFile:logFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        __block BOOL backgroundDone = NO, laterDone = NO;
        [updates check:^{ backgroundDone = YES; }];
        [updates checkNow:^{ laterDone = YES; }];
        pumpUntil(^BOOL { return laterDone; }, 5);
        NSString *nowLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        expect(backgroundDone && laterDone && countInvocations(logFile, @"check --json") == 2 && countInvocations(logFile, @"check --json --fresh") == 1
                   && [nowLog rangeOfString:@"--fresh"].location > [nowLog rangeOfString:@"check --json"].location,
               @"Check Now during a background check runs a fresh check after it");
        pumpUntil(^BOOL { return !updates.checking; }, 5);

        // Home and the launch ask for a check, so mine respect Pause and never run twice a minute; Check Now never waits.
        writeStubCLI(cli, [NSString stringWithFormat:@"#!/bin/sh\necho \"$*\" >> \"%@\"\nsleep 0.1\nprintf '{\"dia\":null,\"tweaks\":{\"latest\":\"v1.2.0\",\"available\":true}}'\n", logFile]);
        [@"" writeToFile:logFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        DPPaused = YES;
        __block BOOL pausedDone = NO;
        [updates checkAutomatically:^{ pausedDone = YES; }];
        usleep(300000);
        pumpUntil(^BOOL { return !updates.checking; }, 2);
        expect(pausedDone && countInvocations(logFile, @"check --json") == 0, @"an automatic check makes no calls while tweaks are paused and still finishes");
        DPPaused = NO;
        __block BOOL autoChecked = NO, autoCallback = NO;
        [updates checkAutomatically:^{ autoCallback = YES; }];
        pumpUntil(^BOOL {
            BOOL done = countInvocations(logFile, @"check --json") > 0 && !updates.checking && autoCallback;
            if (done) autoChecked = YES;
            return done;
        }, 5);
        expect(autoChecked, @"an automatic check runs when nothing is paused");
        __block BOOL throttledDone = NO;
        [updates checkAutomatically:^{ throttledDone = YES; }];
        usleep(300000);
        pumpUntil(^BOOL { return !updates.checking; }, 2);
        expect(throttledDone && countInvocations(logFile, @"check --json") == 1, @"a second automatic check within a minute is skipped and still calls done");
        __block BOOL manualChecked = NO;
        [updates check:^{ manualChecked = YES; }];
        pumpUntil(^BOOL { return manualChecked; }, 5);
        expect(countInvocations(logFile, @"check --json") == 2, @"Check Now is never throttled");

        for (NSString *garbage in @[ @"[1,2,3]", @"not json at all", @"", @"7", @"null", @"{\"dia\":\"text\",\"tweaks\":[1]}", @"{\"dia\":{\"latest\":[1],\"available\":\"yes\",\"staged\":7,\"size\":\"big\",\"error\":3}}" ]) {
            writeStubCLI(cli, [NSString stringWithFormat:@"#!/bin/sh\nprintf '%%s' '%@'\n", garbage]);
            checked = NO;
            [updates check:^{ checked = YES; }];
            pumpUntil(^BOOL { return checked; }, 5);
            expect(checked && !updates.checking && ![updates staged:DPDia] && ![updates staged:DPTweaks] && ![updates downloading:DPDia],
                   [NSString stringWithFormat:@"check output %@ never leaves a check pending or a part staged", garbage]);
            expect(![updates available:DPDia] && ![updates available:DPTweaks] && [updates progress:DPDia] <= 1,
                   [NSString stringWithFormat:@"check output %@ reads as nothing available", garbage]);
        }

        // The update windows: menu titles, status words, the offer's copy and the release notes.
        writeStubCLI(cli, @"#!/bin/sh\nprintf '{\"dia\":{\"installed\":\"1.58.0 (100)\",\"latest\":\"1.59.0 (200)\",\"size\":100,\"staged\":null,\"available\":true,\"error\":null,\"releaseNotes\":\"https://example.test/dia\"},\"tweaks\":{\"installed\":\"v1.2.4.4\",\"latest\":\"v1.2.4.5\",\"size\":10,\"staged\":null,\"available\":true,\"error\":null,\"releaseNotes\":\"https://example.test/tweaks\"}}'\n");
        checked = NO;
        [updates check:^{ checked = YES; }];
        pumpUntil(^BOOL { return checked; }, 5);
        DPUpdateState *state = DPUpdateStateNow(NO);
        expect(state.kind == DPUpdateAvailable && state.parts.count == 2, @"both updates found read as available");
        expect([DPUpdateMenuTitle(state) isEqual:@"Update Available: Dia 1.59.0 (200) and DiaTweaks v1.2.4.5…"], @"the menu names what is available");
        expect([DPUpdateOfferHeadline(@[ DPTweaks ]) isEqual:@"A new version of DiaTweaks is available!"], @"the offer's headline for one update");
        expect([DPUpdateOfferBody(@[ DPTweaks ]) isEqual:@"DiaTweaks v1.2.4.5 is now available—you have v1.2.4.4. Would you like to download it now?"], @"the offer's body for one update");
        expect([DPUpdateOfferHeadline(@[ DPDia, DPTweaks ]) isEqual:@"New versions of Dia and DiaTweaks are available!"], @"the offer's headline for both");
        expect([DPUpdateOfferBody(@[ DPDia, DPTweaks ]) hasSuffix:@"Would you like to download them now?"], @"the offer's body for both");
        [updates skip:DPTweaks];
        expect([updates skipped:DPTweaks] && DPUpdateStateNow(NO).parts.count == 1 && DPUpdateStateNow(YES).parts.count == 2, @"a skipped version is left out unless the check is manual");
        expect([DPUpdateMenuTitle(DPUpdateStateNow(NO)) isEqual:@"Update Available: Dia 1.59.0 (200)…"], @"a skipped version leaves the menu title");
        DPUpdateState *downloading = [DPUpdateState new];
        downloading.kind = DPUpdateDownloading;
        downloading.progress = 0.42;
        expect([DPUpdateMenuTitle(downloading) isEqual:@"Downloading Update… 42%"], @"the menu shows the download's percentage");
        DPUpdateState *ready = [DPUpdateState new];
        ready.kind = DPUpdateReady;
        ready.parts = @[ DPTweaks ];
        expect([DPUpdateMenuTitle(ready) isEqual:@"Restart to Update to DiaTweaks v1.2.4.5"], @"the menu offers the restart");
        expect([DPUpdateMenuTitle([DPUpdateState new]) isEqual:@"Check for Updates…"], @"nothing to do reads Check for Updates…");

        NSDictionary *checking = DPUpdateStatusPresentation(DPUpdateChecking, @[], -1, nil);
        expect([checking[@"windowTitle"] isEqual:@"Software Update"] && [checking[@"stepTitle"] isEqual:@"Checking for updates…"] && [checking[@"buttonTitle"] isEqual:@"Cancel"] && [checking[@"fraction"] doubleValue] < 0, @"status: checking");
        NSDictionary *getting = DPUpdateStatusPresentation(DPUpdateDownloading, @[ DPTweaks ], 0.4, @"1.3 MB of 3.1 MB");
        expect([getting[@"windowTitle"] isEqual:@"Updating DiaTweaks"] && [getting[@"stepTitle"] isEqual:@"Downloading update…"] && [getting[@"statusLine"] isEqual:@"1.3 MB of 3.1 MB"]
               && [getting[@"buttonTitle"] isEqual:@"Cancel"] && [getting[@"buttonEnabled"] boolValue], @"status: downloading");
        NSDictionary *extracting = DPUpdateStatusPresentation(DPUpdateDownloading, @[ DPDia ], 1, nil);
        expect([extracting[@"stepTitle"] isEqual:@"Extracting update…"] && [extracting[@"windowTitle"] isEqual:@"Updating Dia"] && ![extracting[@"buttonEnabled"] boolValue], @"status: extracting");
        NSDictionary *readyStatus = DPUpdateStatusPresentation(DPUpdateReady, @[ DPDia, DPTweaks ], 1, nil);
        expect([readyStatus[@"stepTitle"] isEqual:@"Ready to Install"] && [readyStatus[@"buttonTitle"] isEqual:@"Install and Relaunch"] && [readyStatus[@"windowTitle"] isEqual:@"Updating Dia and DiaTweaks"], @"status: ready");
        NSDictionary *installing = DPUpdateStatusPresentation(DPUpdateInstalling, @[ DPDia ], -1, nil);
        expect([installing[@"stepTitle"] isEqual:@"Installing update…"] && installing[@"buttonTitle"] == nil, @"status: installing");

        // Release notes: the real v1.2.4.4 body and the new format.
        NSString *fixtures = [[NSString stringWithUTF8String:__FILE__] stringByDeletingLastPathComponent];
        NSString *real = [NSString stringWithContentsOfFile:[fixtures stringByAppendingPathComponent:@"fixtures/release-v1.2.4.4.md"] encoding:NSUTF8StringEncoding error:nil];
        NSAttributedString *notes = DPReleaseNotesText(real);
        NSString *plain = notes.string;
        expect([plain hasPrefix:@"✨ New tweaks\n"] && [plain containsString:@"🐛 Fixes"], @"headings lose their ## marks");
        expect(![plain containsString:@"##"] && ![plain containsString:@"**"] && ![plain containsString:@"]("], @"no Markdown syntax is left on screen");
        NSRange heading = [plain rangeOfString:@"✨ New tweaks"];
        NSFont *headingFont = [notes attribute:NSFontAttributeName atIndex:heading.location effectiveRange:nil];
        expect(fabs(headingFont.pointSize - 19.5) < 0.01 && [NSFontManager.sharedFontManager traitsOfFont:headingFont] & NSBoldFontMask, @"## headings are 19.5 pt bold, as in mouse-master");
        NSRange link = [plain rangeOfString:@"Dark Mode for Websites"];
        NSURL *target = [notes attribute:NSLinkAttributeName atIndex:link.location effectiveRange:nil];
        expect([target.absoluteString isEqual:@"https://github.com/tajshaik24/DiaTweaks/wiki/Dark-Mode-for-Websites"], @"a link carries its address");
        NSFont *boldFont = [notes attribute:NSFontAttributeName atIndex:link.location effectiveRange:nil];
        expect([NSFontManager.sharedFontManager traitsOfFont:boldFont] & NSBoldFontMask, @"**bold** is bold");
        expect([plain containsString:@"Dark Mode for Websites\u2028"] || [plain containsString:@"Websites\u2028Draw light"], @"a trailing backslash is a hard line break");
        expect([plain containsString:@"•\tKeep Hide Sidebar Button steady"] && [plain containsString:@"◦"] == NO, @"list items get a bullet");
        NSRange item = [plain rangeOfString:@"Keep Hide Sidebar Button steady"];
        NSParagraphStyle *itemStyle = [notes attribute:NSParagraphStyleAttributeName atIndex:item.location effectiveRange:nil];
        expect(itemStyle.headIndent == 46 && itemStyle.firstLineHeadIndent == 28, @"list items sit in from the notes edge with a hanging indent");
        NSRange tail = [plain rangeOfString:@"All changes"];
        expect([[notes attribute:NSLinkAttributeName atIndex:tail.location effectiveRange:nil] isKindOfClass:NSURL.class], @"the final line's link works");

        NSString *fresh = [NSString stringWithContentsOfFile:[fixtures stringByAppendingPathComponent:@"fixtures/release-new-format.md"] encoding:NSUTF8StringEncoding error:nil];
        NSAttributedString *freshNotes = DPReleaseNotesText(fresh);
        for (NSString *title in @[ @"New tweaks", @"Improvements", @"Faster", @"Fixes" ]) {
            NSRange at = [freshNotes.string rangeOfString:title];
            NSFont *font = at.location == NSNotFound ? nil : [freshNotes attribute:NSFontAttributeName atIndex:at.location effectiveRange:nil];
            expect(font && fabs(font.pointSize - 19.5) < 0.01, [NSString stringWithFormat:@"the %@ heading renders as a heading", title]);
        }
        NSRange code = [freshNotes.string rangeOfString:@"diatweaks update"];
        NSFont *codeFont = [freshNotes attribute:NSFontAttributeName atIndex:code.location effectiveRange:nil];
        expect(codeFont.isFixedPitch, @"`code` is monospaced");
        expect([freshNotes.string containsString:@"Tested with Dia 1.61.0 · All changes"], @"the closing line reads as text with a link");
        expect(![DPReleaseNotesText(@"").string isEqual:@""] && [DPReleaseNotesText(@"").string isEqual:@"No release notes."], @"an empty body reads No release notes.");

        // Which releases an update spans.
        NSArray *all = @[
            @{ @"tag_name" : @"v1.2.4.5", @"body" : @"five" }, @{ @"tag_name" : @"v1.2.4.3", @"body" : @"three" }, @{ @"tag_name" : @"v1.2.4.4", @"body" : @"four" },
            @{ @"tag_name" : @"v1.2.4.6", @"body" : @"six (not offered yet)" }, @{ @"tag_name" : @"v1.2.4.2", @"body" : @"two" },
            @{ @"tag_name" : @"v1.2.4.4-draft", @"draft" : @YES, @"body" : @"draft" }, @{ @"tag_name" : @"v1.2.0-taj.2", @"body" : @"old" },
        ];
        NSArray *between = DPReleasesBetween(all, @"v1.2.4.2", @"v1.2.4.5");
        NSArray *tags = [between valueForKey:@"tag_name"];
        expect([tags isEqual:@[ @"v1.2.4.5", @"v1.2.4.4", @"v1.2.4.3" ]], @"every release after the installed one up to the offered one, newest first");
        expect([[DPReleasesBetween(all, @"v1.2.4.5", @"v1.2.4.5") valueForKey:@"tag_name"] isEqual:@[]], @"nothing between a release and itself");
        expect([[DPReleasesBetween(all, nil, @"v1.2.4.5") valueForKey:@"tag_name"] isEqual:@[ @"v1.2.4.5" ]], @"a source build sees only the offered release");
        expect([[DPReleasesBetween(all, @"v1.2.4.5 + 4 (fe48c73)", @"v1.2.4.5") valueForKey:@"tag_name"] isEqual:@[ @"v1.2.4.5" ]], @"a source build ahead of a release still sees the offered one");
        expect([[DPReleasesBetween(all, @"v1.2.0-taj.1", @"v1.2.0-taj.2") valueForKey:@"tag_name"] isEqual:@[ @"v1.2.0-taj.2" ]], @"the older -taj tags compare by their numbers");
        NSString *spanning = DPReleaseNotesMarkdown(between, @"https://example.test/tweaks");
        expect([spanning hasPrefix:@"# v1.2.4.5\n\nfive"] && [spanning containsString:@"# v1.2.4.3\n\nthree"] && ![spanning containsString:@"two"], @"several releases each sit under their version");
        expect([DPReleaseNotesMarkdown(@[ all[0] ], nil) isEqual:@"five"], @"one release shows its body alone");
        {
            NSArray *one = @[ @{ @"tag_name" : @"v1.2.4.5", @"body" : @"five" } ];
            expect([DPOfferNotesMarkdown(nil, NO, @"v1.2.4.4", @"v1.2.4.5", @"https://example.test/tweaks") isEqual:@""], @"while loading the notes are blank, with no fallback text or link");
            expect([DPOfferNotesMarkdown(one, NO, @"v1.2.4.4", @"v1.2.4.5", @"https://example.test/tweaks") isEqual:@"five"], @"loaded notes show the body");
            expect([DPOfferNotesMarkdown(@[], NO, @"v1.2.4.4", @"v1.2.4.5", @"https://example.test/tweaks") hasPrefix:@"No release notes."], @"loaded but empty shows the fallback");
            expect([DPOfferNotesMarkdown(nil, YES, @"v1.2.4.4", @"v1.2.4.5", @"https://example.test/tweaks") isEqual:@"No release notes.\n\n[Release Notes](https://example.test/tweaks)"], @"a failed fetch shows the fallback and the link");
        }
        expect([DPReleaseNotesMarkdown(@[], @"https://example.test/tweaks") isEqual:@"No release notes.\n\n[Release Notes](https://example.test/tweaks)"], @"no notes reads No release notes. with a link to the page");
        expect([DPReleaseNotesMarkdown(@[ @{ @"tag_name" : @"v9", @"body" : @"  " } ], nil) isEqual:@"No release notes."], @"a blank body counts as no notes");

        // The status window: checking comes before the download, so only the steps after it read as extracting.
        DPUpdateWindow *window = DPUpdateWindow.shared;
        NSString *childFile = [temp stringByAppendingPathComponent:@"child.pid"];
        NSString *tweaksFlag = [temp stringByAppendingPathComponent:@"tweaks.flag"];
        // Each download is a diapatch with a child of its own, as curl is. Tweaks finish at once when "quick".
        NSString *quickFile = [temp stringByAppendingPathComponent:@"quick.flag"];
        writeStubCLI(cli, [NSString stringWithFormat:
            @"#!/bin/sh\n"
            @"echo \"$*\" >> \"%@\"\n"
            @"if [ \"$1\" = self-update ] && [ -f \"%@\" ]; then touch \"%@\"; exit 0; fi\n"
            @"if [ \"$1\" = update ] || [ \"$1\" = self-update ]; then sleep 30 & echo $! > \"%@\"; wait; exit 1; fi\n"
            @"if [ \"$1\" = check ]; then\n"
            @"  staged=null; available=true\n"
            @"  if [ -f \"%@\" ]; then staged='\"v1.2.0\"'; available=false; fi\n"
            @"  printf '{\"dia\":{\"latest\":\"1.59.0 (200)\",\"staged\":null,\"available\":true},\"tweaks\":{\"latest\":\"v1.2.0\",\"staged\":%%s,\"available\":%%s}}' \"$staged\" \"$available\"\n"
            @"fi\n", logFile, quickFile, tweaksFlag, childFile, tweaksFlag]);
        checked = NO;
        [updates check:^{ checked = YES; }];
        pumpUntil(^BOOL { return checked; }, 5);
        __block pid_t child = 0;
        BOOL (^childStarted)(void) = ^BOOL {
            child = [NSString stringWithContentsOfFile:childFile encoding:NSUTF8StringEncoding error:nil].intValue;
            return child > 0;
        };
        BOOL (^childGone)(void) = ^BOOL { return kill(child, 0) != 0; };
        BOOL (^idle)(void) = ^BOOL { return !updates.checking && ![updates downloading:DPDia] && ![updates downloading:DPTweaks]; };
        void (^forgetChild)(void) = ^{
            child = 0;
            [NSFileManager.defaultManager removeItemAtPath:childFile error:nil];
        };

        [updates download:DPTweaks then:nil];
        pumpUntil(childStarted, 5);
        DPStatusView *status = [[DPStatusView alloc] initWithIcon:[NSView new]];
        [window setValue:status forKey:@"status"];
        [window setValue:@"getting" forKey:@"flow"];
        [window setValue:@[ DPTweaks ] forKey:@"offered"];
        for (NSArray *step in @[ @[ @"Checking for updates", @"Downloading update…", @YES ], @[ @"Downloading update", @"Downloading update…", @YES ],
                                 @[ @"Verifying the download", @"Extracting update…", @NO ], @[ @"Building patched Dia", @"Extracting update…", @NO ],
                                 @[ @"Signing update", @"Extracting update…", @NO ] ]) {
            NSDictionary *at = @{ @"version" : @1, @"command" : @"self-update", @"pid" : @(getpid()), @"state" : @"running", @"step" : @"s",
                                  @"steps" : @[ @{ @"id" : @"s", @"doing" : step[0] } ], @"fraction" : @(-1) };
            [[NSJSONSerialization dataWithJSONObject:at options:0 error:nil] writeToFile:progressFile atomically:YES];
            [window performSelector:@selector(render)];
            expect([status.stepTitle.stringValue isEqual:step[1]] && status.button.enabled == [step[2] boolValue],
                   [NSString stringWithFormat:@"the status window while diapatch is %@", step[0]]);
        }
        [window setValue:nil forKey:@"status"];
        [window setValue:nil forKey:@"flow"];
        [NSFileManager.defaultManager removeItemAtPath:progressFile error:nil];

        // Cancel takes diapatch's child with it.
        [updates cancelDownload:DPTweaks];
        pumpUntil(childGone, 3);
        expect(childGone(), @"Cancel stops the process doing the download");
        pumpUntil(idle, 5);
        expect(idle() && ![updates failed:DPTweaks], @"a cancelled download ends without a failure");

        // Update Both, then Cancel once DiaTweaks is ready and Dia is still downloading: nothing installs.
        forgetChild();
        [NSData.data writeToFile:quickFile atomically:YES];
        DPHandedOff = NO;
        int terminations = DPTerminateCount;
        [@"" writeToFile:logFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        DPSoftwareUpdateView *bothView = [[DPSoftwareUpdateView alloc] initWithFrame:NSMakeRect(0, 0, 560, 400)];
        pumpUntil(idle, 5);
        [bothView performSelector:@selector(updateAll:) withObject:nil];
        pumpUntil(^BOOL { return childStarted() && [updates staged:DPTweaks] && ![updates downloading:DPTweaks]; }, 5);
        [updates cancelDownload:DPDia];
        pumpUntil(idle, 5);
        expect(idle() && DPTerminateCount == terminations && !DPHandedOff && !countInvocations(logFile, @"apply"),
               @"cancelling Update Both never installs or quits Dia");

        // Installing one part stops the other's download first.
        forgetChild();
        __block BOOL heard = NO;
        [updates download:DPDia then:^{ heard = YES; }];
        pumpUntil(childStarted, 5);
        [updates installAndRelaunch:@[ DPTweaks ]];
        pumpUntil(childGone, 3);
        pumpUntil(^BOOL { return idle() && countInvocations(logFile, @"apply --tweaks"); }, 5);
        expect(childGone() && !heard && DPTerminateCount == terminations + 1, @"installing stops a running download before handing off");

        // So does the install on quit. Dia is still staged from above.
        forgetChild();
        DPHandedOff = NO;
        [updates download:DPDia then:nil];
        pumpUntil(childStarted, 5);
        DPInstallOnQuit();
        pumpUntil(childGone, 3);
        expect(childGone(), @"installing on quit stops a running download");
        pumpUntil(idle, 5);

        // Downloading again right after Cancel starts a new download once the cancelled one has ended.
        forgetChild();
        DPHandedOff = NO;
        [@"" writeToFile:logFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [updates download:DPDia then:nil];
        pumpUntil(childStarted, 5);
        pid_t first = child;
        [updates cancelDownload:DPDia];
        [updates download:DPDia then:nil];
        forgetChild();
        pumpUntil(^BOOL { return childStarted() && child != first; }, 5);
        expect(child && child != first && countInvocations(logFile, @"update") == 2 && [updates downloading:DPDia],
               @"a download asked for while a cancelled one ends starts again afterwards");
        [updates cancelDownload:DPDia];
        pumpUntil(idle, 5);

        // A quit Dia cancels (this test's terminate never quits) hands the buttons back once diapatch has given up.
        DPHandedOff = NO;
        NSTimeInterval giveUp = DPQuitGiveUp;
        DPQuitGiveUp = 0.3;
        [updates installAndRelaunch:@[ DPTweaks ]];
        expect(DPHandedOff && updates.installing, @"installing hands off to diapatch");
        pumpUntil(^BOOL { return !DPHandedOff; }, 3);
        expect(!DPHandedOff && !updates.installing, @"a cancelled quit ends the install so it can be tried again");
        DPQuitGiveUp = giveUp;

        // A release newer than the cached list is fetched again.
        __block int fetches = 0;
        __block NSArray *answer = nil;
        window.notesFetcher = ^(void (^done)(NSArray<NSDictionary *> *)) {
            fetches++;
            done(answer);
        };
        [window setValue:@[ @{ @"tag_name" : @"v1.1.9" } ] forKey:@"releases"];
        [window performSelector:@selector(fetchNotes:) withObject:@[ DPTweaks ]];
        expect(fetches == 1 && [[window valueForKey:@"releasesFailed"] boolValue], @"a list without the offered release is fetched again");
        answer = @[ @{ @"tag_name" : @"v1.2.0" } ];
        [window performSelector:@selector(fetchNotes:) withObject:@[ DPTweaks ]];
        expect(fetches == 2 && ![[window valueForKey:@"releasesFailed"] boolValue], @"a fetch that works clears the earlier failure");
        [window performSelector:@selector(fetchNotes:) withObject:@[ DPTweaks ]];
        expect(fetches == 2, @"a list with the offered release is kept");

        [NSUserDefaults.standardUserDefaults removePersistentDomainForName:DPTestDomain()];
        [NSFileManager.defaultManager removeItemAtPath:temp error:nil];
        (void)DPLaunchedArgs;
    }
    if (!failures) printf("all updates runtime checks passed\n");
    return failures ? 1 : 0;
}
