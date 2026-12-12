#import <Foundation/Foundation.h>
#import "Progress.h"

static int failures;
static void expect(BOOL ok, NSString *what) {
    if (ok) return;
    failures++;
    printf("FAIL %s\n", what.UTF8String);
}

static NSArray *steps(void) {
    return @[ @[ @"check", @"Check", @"Checking" ], @[ @"download", @"Download", @"Downloading" ], @[ @"verify", @"Verify", @"Verifying" ], @[ @"install", @"Install", @"Installing" ] ];
}

static NSString *states(NSDictionary *p) {
    NSMutableArray *list = [NSMutableArray new];
    for (NSDictionary *step in p[@"steps"]) [list addObject:[step[@"state"] substringToIndex:1]];
    return [list componentsJoinedByString:@""];
}

int main(void) {
    @autoreleasepool {
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"progress-test-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *path = [dir stringByAppendingPathComponent:kProgressFile];

        expect([RunProgress read:path] == nil, @"a missing file reads as nil");
        [@"{not json" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        expect([RunProgress read:path] == nil, @"a half-written file reads as nil");
        [@"{\"version\":2,\"run\":\"x\",\"steps\":[],\"state\":\"running\"}" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        expect([RunProgress read:path] == nil, @"an unknown version reads as nil");

        RunProgress *run = [[RunProgress alloc] initWithPath:path command:@"update" title:@"Updating Dia" steps:steps()];
        NSMutableArray *echoed = [NSMutableArray new];
        run.echo = ^(NSString *line) { [echoed addObject:line]; };
        [run begin];
        NSDictionary *read = [RunProgress read:path];
        expect([read[@"run"] isEqual:run.runID] && [read[@"state"] isEqual:@"running"] && [read[@"step"] isEqual:@"check"], @"begin writes a running run on its first step");
        expect([states(read) isEqual:@"appp"], @"first step is active, the rest pending");
        expect([read[@"pid"] intValue] == getpid() && [read[@"title"] isEqual:@"Updating Dia"], @"the file names its process and title");

        [run step:@"verify"];
        read = [RunProgress read:path];
        expect([states(read) isEqual:@"ddap"], @"jumping ahead marks the steps before it done");
        [run step:@"nowhere"];
        expect([[RunProgress read:path][@"step"] isEqual:@"verify"], @"a step the run doesn't have is ignored");
        [run step:@"download"];
        expect([[RunProgress read:path][@"step"] isEqual:@"verify"] && [states([RunProgress read:path]) isEqual:@"ddap"], @"steps never move backwards");
        [run step:@"install"];

        // Downloads
        run = [[RunProgress alloc] initWithPath:path command:@"self-update" title:@"" steps:steps()];
        echoed = [NSMutableArray new];
        run.echo = ^(NSString *line) { [echoed addObject:line]; };
        [run begin];
        [run step:@"download"];
        [run fraction:10 of:100 step:@"verify"];
        expect([[RunProgress read:path][@"bytesTotal"] intValue] == 0, @"bytes for a step that isn't active are ignored");
        [run fraction:12300000 of:48000000 step:@"download"];
        [run fraction:24000000 of:48000000 step:@"download"];
        NSDictionary *p = run.snapshot;
        expect(fabs([p[@"fraction"] doubleValue] - 0.5) < 1e-9 && [p[@"bytesDone"] longLongValue] == 24000000, @"a download reports its fraction and bytes");
        NSDictionary *view = [RunProgress presentation:p now:NSDate.date];
        expect([view[@"detail"] isEqual:@"24.0 MB of 48.0 MB"] && [view[@"headline"] isEqual:@"Downloading…"], @"the view says the step and the bytes");
        [run fraction:5 of:0 step:@"download"];
        expect([[run.snapshot[@"fraction"] description] isEqual:@"-1"], @"an unknown size leaves the bar indeterminate");
        view = [RunProgress presentation:run.snapshot now:NSDate.date];
        expect([view[@"detail"] isEqual:@"5 bytes"], @"unknown size still shows what arrived");
        expect([RunProgress bytes:48000000].length && [[RunProgress bytes:48000000] isEqual:@"48.0 MB"] && [[RunProgress bytes:12300000] isEqual:@"12.3 MB"], @"bytes keep one decimal");
        expect(echoed.count >= 2 && [echoed[0] hasPrefix:@"[1/4]"] && [echoed[1] hasPrefix:@"[2/4]"], @"echo prints each step");

        // Finish and fail
        [run finish:@"installed"];
        read = [RunProgress read:path];
        expect([read[@"state"] isEqual:@"done"] && [states(read) isEqual:@"dddd"] && [read[@"result"] isEqual:@"installed"], @"finish marks everything done");
        [run fail:@"too late"];
        expect([[RunProgress read:path][@"state"] isEqual:@"done"], @"a finished run can't fail afterwards");
        expect(![run running], @"a finished run isn't running");

        run = [[RunProgress alloc] initWithPath:path command:@"apply" title:@"" steps:steps()];
        [run begin];
        [run step:@"verify"];
        [run fail:@"cannot sign: nope"];
        read = [RunProgress read:path];
        expect([read[@"state"] isEqual:@"failed"] && [states(read) isEqual:@"ddfp"] && [read[@"error"] isEqual:@"cannot sign: nope"], @"fail marks the active step failed and keeps the message");
        view = [RunProgress presentation:read now:NSDate.date];
        expect([view[@"problem"] isEqual:@"cannot sign: nope"] && [view[@"headline"] isEqual:@"The update didn’t finish"], @"a failed run shows its message");
        [run step:@"install"];
        expect([[RunProgress read:path][@"state"] isEqual:@"failed"], @"a failed run takes no more steps");
        run = [[RunProgress alloc] initWithPath:path command:@"apply" title:@"" steps:steps()];
        [run begin];
        [run fail:nil];
        expect([[RunProgress read:path][@"error"] length] > 0, @"a failure without a message still says something");

        // Timeouts: a dead process and a silent one
        run = [[RunProgress alloc] initWithPath:path command:@"apply" title:@"" steps:steps()];
        [run begin];
        NSMutableDictionary *alive = [[RunProgress read:path] mutableCopy];
        expect([RunProgress stalled:alive now:NSDate.date] == nil, @"a live run that just reported isn't stalled");
        expect([RunProgress stalled:alive now:[NSDate dateWithTimeIntervalSinceNow:kProgressStall + 5]] != nil, @"a run silent for a minute is stalled");
        alive[@"pid"] = @(getpid() + 3000000);
        expect([[RunProgress stalled:alive now:NSDate.date] containsString:@"stopped"], @"a run whose process is gone is stalled");
        view = [RunProgress presentation:alive now:NSDate.date];
        expect(view[@"problem"] != nil, @"the view shows a stalled run as a problem");
        alive[@"state"] = @"done";
        expect([RunProgress stalled:alive now:[NSDate dateWithTimeIntervalSinceNow:9999]] == nil, @"a finished run is never stalled");

        // Atomic writes leave no temporary files and no torn reads
        run = [[RunProgress alloc] initWithPath:path command:@"update" title:@"" steps:steps()];
        [run begin];
        [run step:@"download"];
        __block BOOL torn = NO, stop = NO;
        dispatch_group_t group = dispatch_group_create();
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            while (!stop) if (![RunProgress read:path]) torn = YES;
        });
        for (int i = 0; i < 400; i++) {
            [run fraction:i of:400 step:@"download"];
            usleep(2000);
            if (i % 50 == 0) [run touch];
        }
        stop = YES;
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        expect(!torn, @"a reader never sees a missing or half-written file while the run writes");
        NSArray *left = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil];
        expect(left.count == 1, @"no temporary files are left behind");

        [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
    }
    // Error text: capital first letter, without breaking macOS, iCloud or command names.
    expect([RunCapitalized(@"installing update failed (simulated): the disk is read-only") isEqualToString:@"Installing update failed (simulated): the disk is read-only"], @"a message from diapatch starts with a capital");
    expect([RunCapitalized(@"macOS wouldn't let DiaTweaks clear the mark") isEqualToString:@"macOS wouldn't let DiaTweaks clear the mark"], @"macOS keeps its lowercase m");
    expect([RunCapitalized(@"iCloud Passwords isn't installed") isEqualToString:@"iCloud Passwords isn't installed"], @"iCloud keeps its lowercase i");
    expect([RunCapitalized(@"diapatch is missing") isEqualToString:@"diapatch is missing"], @"a command name stays lowercase");
    expect([RunCapitalized(@"Couldn’t reach github.com.") isEqualToString:@"Couldn’t reach github.com."], @"a capitalised message is unchanged");
    expect([RunCapitalized(@"") isEqualToString:@""] && !RunCapitalized(nil), @"empty and missing messages stay as they are");
    expect([RunCapitalized(@"x") isEqualToString:@"X"], @"a one-letter message is capitalised");
    if (!failures) puts("all progress checks passed");
    return failures ? 1 : 0;
}
