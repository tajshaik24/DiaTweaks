#import "StdPatch/StdPatch.h"
#import "Updates/Updates.h"

extern DPPatch DPDarkModeForWebsites;

// Chromium reads its feature list once, as Dia starts, so turning this on or off takes a relaunch.
static BOOL gDarkening;

static NSString *const DPDarkModeFlag = @"--enable-features=WebContentsForceDark";

static void DPInstallDarkModeForWebsites(void) {
    gDarkening = DPDarkModeForWebsites.on;
    if (gDarkening) DPAddLaunchFlag(DPDarkModeFlag);
    else DPDropLaunchFlag(DPDarkModeFlag);
}

static void DPApplyDarkModeForWebsites(DPPatch *patch) {
    if (DPTesting || patch->on == gDarkening || patch->on != DPSavedOn(patch)) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = patch->on ? @"Relaunch Dia to draw light websites dark" : @"Relaunch Dia to draw websites as they are";
    alert.informativeText = patch->on ? @"Until then, websites keep their own colors." : @"Until then, light websites stay dark.";
    [alert addButtonWithTitle:@"Relaunch"];
    [alert addButtonWithTitle:@"Later"];
    if ([alert runModal] == NSAlertFirstButtonReturn) DPHandOffAndQuit(@[ @"apply" ]);
}

DP_PATCH(DPDarkModeForWebsites) {
    .key = @"darkModeForWebsites",
    .order = 13,
    .title = @"Dark Mode for Websites",
    .detail = @"Draw light websites dark. Relaunch to apply.",
    .symbol = @"circle.lefthalf.filled",
    .tint = @"systemBlueColor",
    .section = @"Page",
    .relaunch = YES,
    .install = DPInstallDarkModeForWebsites,
    .apply = DPApplyDarkModeForWebsites,
};
