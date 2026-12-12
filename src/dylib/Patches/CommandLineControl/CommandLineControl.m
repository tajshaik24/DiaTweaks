#import "StdPatch/StdPatch.h"
#import "Updates/Updates.h"
#import <crt_externs.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <unistd.h>

extern DPPatch DPCommandLineControl;

// `diatweaks browser` reads this setting and refuses to send Dia commands while it's off. Dia only runs JavaScript
// from commands (`eval`, `read`) when its process was started with this flag. Dia reads it from the arguments the
// process began with, which the launch-flag list that Dark Mode for Websites uses doesn't reach, so the row starts
// Dia again with the flag added, before anything else has run. That needs no relaunch from the person: it happens
// as Dia opens, and the alert below only covers turning the row on or off while Dia is open.
static BOOL gAllowing;

static NSString *const DPScriptingFlag = @"--enable-applescript-javascript";

static void DPLogCommandLineControl(NSString *line) {
    const char *path = getenv("DIAPATCH_FLAG_LOG");
    if (!path) return;
    FILE *file = fopen(path, "a");
    if (!file) return;
    fprintf(file, "%s\n", line.UTF8String);
    fclose(file);
}

static NSString *const DPRestartedKey = @"DIAPATCH_RESTARTED_WITH_FLAG";

// Why Dia shouldn't be started again with the flag, or nil when it should. `folder` holds the saved pause and
// safe-mode state that DPBeginLaunch reads. It's read here instead of calling DPBeginLaunch, because that would count
// this process as a launch of its own, and the process started again would count as a second, quick one.
NSString *DPScriptingRestartBlocker(NSString *folder, NSArray<NSString *> *args, BOOL settingOn, BOOL alreadyRestarted) {
    if (!settingOn) return @"the setting is off";
    if ([args containsObject:DPScriptingFlag]) return @"Dia already has the flag";
    if (alreadyRestarted) return @"Dia was already started again once";
    if ([NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:@"paused"]]) return @"DiaTweaks is paused";
    NSDictionary *state = [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"safe-mode.plist"]];
    if ([state[@"level"] isKindOfClass:NSNumber.class] && [state[@"level"] integerValue] > 0) return @"Dia is starting in safe mode";
    return nil;
}

void DPRestartWithScriptingFlag(void) {
    BOOL on = [DPSettingsDefaults() boolForKey:@"commandLineControl"];
    if (!on) return;
    Dl_info info = { 0 };
    if (!dladdr((const void *)DPRestartWithScriptingFlag, &info) || !info.dli_fname) return;
    NSString *folder = @(info.dli_fname).stringByDeletingLastPathComponent;
    int argc = *_NSGetArgc();
    char **argv = *_NSGetArgv();
    NSMutableArray<NSString *> *args = [NSMutableArray array];
    for (int i = 0; i < argc; i++) [args addObject:@(argv[i])];
    NSString *blocker = DPScriptingRestartBlocker(folder, args, on, getenv(DPRestartedKey.UTF8String) != NULL);
    if (blocker) {
        DPLogCommandLineControl([@"doesn't start Dia again: " stringByAppendingString:blocker]);
        return;
    }
    char path[4096];
    uint32_t size = sizeof(path);
    if (_NSGetExecutablePath(path, &size) != 0) return;
    char **extended = calloc((size_t)argc + 2, sizeof(char *));
    memcpy(extended, argv, (size_t)argc * sizeof(char *));
    extended[argc] = (char *)DPScriptingFlag.UTF8String;
    setenv(DPRestartedKey.UTF8String, "1", 1);
    DPLogCommandLineControl(@"starts Dia again with the flag");
    execv(path, extended);
    DPLogCommandLineControl(@"couldn't start Dia again");  // execv only returns on failure; Dia carries on without the flag
}

static void DPInstallCommandLineControl(void) {
    gAllowing = DPCommandLineControl.on;
    // A relaunch Dia starts itself repeats the flags it ran with, so the flag comes out again when the row is off.
    if (gAllowing) DPAddLaunchFlag(DPScriptingFlag);
    else DPDropLaunchFlag(DPScriptingFlag);
    DPLogCommandLineControl(gAllowing ? @"adds the flag" : @"drops the flag");
}

static void DPApplyCommandLineControl(DPPatch *patch) {
    if (DPTesting || patch->on == gAllowing || patch->on != DPSavedOn(patch)) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = patch->on ? @"Relaunch Dia to let command-line tools read pages" : @"Relaunch Dia to stop command-line tools reading pages";
    alert.informativeText = patch->on ? @"Until then, diatweaks browser can list and open tabs but not read them or run JavaScript."
                                      : @"Until then, command-line tools can still read pages and run JavaScript.";
    [alert addButtonWithTitle:@"Relaunch"];
    [alert addButtonWithTitle:@"Later"];
    if ([alert runModal] == NSAlertFirstButtonReturn) DPHandOffAndQuit(@[ @"apply" ]);
}

DP_PATCH(DPCommandLineControl) {
    .key = @"commandLineControl",
    .order = 99,
    .title = @"Let Command-Line Tools Control Dia",
    .detail = @"Other apps you’ve allowed under Automation, such as your terminal, can read and control your tabs, including running JavaScript in them, with `diatweaks browser`. Relaunch to apply.",
    .symbol = @"cursorarrow.click.2",
    .tint = @"systemYellowColor",
    .section = @"App",
    .relaunch = YES,
    .install = DPInstallCommandLineControl,
    .apply = DPApplyCommandLineControl,
};
