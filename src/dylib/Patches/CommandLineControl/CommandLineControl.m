#import "StdPatch/StdPatch.h"

// Nothing in Dia changes when this is on. `diatweaks browser` reads the setting and refuses to send Dia commands
// while it's off, so the row is the one place the user says command-line tools may control their tabs.
DP_PATCH(DPCommandLineControl) {
    .key = @"commandLineControl",
    .order = 99,
    .title = @"Let Command-Line Tools Control Dia",
    .detail = @"Let scripts and coding agents list, open and close your tabs with `diatweaks browser`. Reading pages and running JavaScript also needs Dia to be started with --enable-applescript-javascript. macOS asks you to allow it the first time a tool does.",
    .symbol = @"terminal",
    .tint = @"systemYellowColor",
    .section = @"App",
};
