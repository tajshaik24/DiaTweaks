#import "Window.h"
#import <AppKit/AppKit.h>
#import "Progress.h"

static const NSTimeInterval kNeverStarted = 20, kReopenWait = 25, kRunLimit = 15 * 60;

// Sparkle's status window, 400 × 114: the icon at (20, 4), the title at x 92 and 14 from the top, a 20 pt bar 8 below it,
// then a 28 pt row with the status line and the one button 20 from the right edge.
@implementation RunStatusView
- (BOOL)isFlipped { return YES; }

- (instancetype)initWithIcon:(NSImage *)icon {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 400, 114)])) return nil;
    NSImageView *image = [NSImageView imageViewWithImage:icon];
    image.frame = NSMakeRect(20, 4, 64, 64);
    _stepTitle = [NSTextField labelWithString:@""];
    _stepTitle.font = [NSFont boldSystemFontOfSize:13];
    _stepTitle.frame = NSMakeRect(92, 14, 288, 16);
    _stepTitle.lineBreakMode = NSLineBreakByTruncatingTail;
    _bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(92, 38, 288, 20)];
    _bar.style = NSProgressIndicatorStyleBar;
    _bar.minValue = 0;
    _bar.maxValue = 1;
    _bar.indeterminate = YES;
    _statusLine = [NSTextField labelWithString:@""];
    _statusLine.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
    _statusLine.frame = NSMakeRect(92, 72, 288, 16);
    _statusLine.lineBreakMode = NSLineBreakByTruncatingTail;
    _button = [NSButton buttonWithTitle:@"" target:nil action:nil];
    _button.controlSize = NSControlSizeLarge;
    _button.hidden = YES;
    for (NSView *view in @[ image, _stepTitle, _bar, _statusLine, _button ]) [self addSubview:view];
    return self;
}
@end

@interface RunProgressController : NSObject
@end

@implementation RunProgressController {
    NSString *_home, *_app, *_file;
    BOOL _failuresOnly, _closing;
    BOOL (^_diaRunning)(void);
    NSDate *_launched, *_finishedAt;
    NSWindow *_window;
    RunStatusView *_view;
    BOOL _alerting;
}

- (instancetype)initWithHome:(NSString *)home app:(NSString *)app run:(NSString *)run failuresOnly:(BOOL)failuresOnly diaRunning:(BOOL (^)(void))diaRunning {
    if (!(self = [super init])) return nil;
    _home = home;
    _app = app;
    _file = [home stringByAppendingPathComponent:run ? RunProgressFile(run) : kProgressFile];
    _failuresOnly = failuresOnly;
    _diaRunning = diaRunning;
    _launched = NSDate.date;
    NSImage *icon = [NSWorkspace.sharedWorkspace iconForFile:app];
    icon.size = NSMakeSize(64, 64);
    _view = [[RunStatusView alloc] initWithIcon:icon];
    // Titled with no close button, like Sparkle's.
    _window = [[NSWindow alloc] initWithContentRect:_view.bounds styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    _window.releasedWhenClosed = NO;
    _window.level = NSFloatingWindowLevel;
    _window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    _window.title = @"Updating Dia";
    _window.contentView = _view;
    return self;
}

// The run's own file has nothing left to tell once its window closes.
- (void)quit {
    if (![_file.lastPathComponent isEqual:kProgressFile]) [NSFileManager.defaultManager removeItemAtPath:_file error:NULL];
    exit(0);
}

- (void)reveal {
    if (_window.visible) return;
    [_window center];
    [_window orderFrontRegardless];
}

- (void)show:(NSDictionary *)view title:(NSString *)title {
    if (title.length) _window.title = title;
    _view.stepTitle.stringValue = view[@"headline"];
    _view.statusLine.stringValue = view[@"detail"] ?: @"";
    double fraction = [view[@"fraction"] doubleValue];
    if (fraction < 0) {
        _view.bar.indeterminate = YES;
        [_view.bar startAnimation:nil];
    } else {
        [_view.bar stopAnimation:nil];
        _view.bar.indeterminate = NO;
        _view.bar.doubleValue = fraction;
    }
    [self reveal];
}

// Sparkle ends a failed update with an alert in place of its window.
- (void)problem:(NSString *)text {
    if (_alerting) return;
    _alerting = YES;
    [_window orderOut:nil];
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.icon = [NSWorkspace.sharedWorkspace iconForFile:_app];
    alert.messageText = @"Update Error!";
    alert.informativeText = RunCapitalized(text);
    [alert addButtonWithTitle:@"Open Log"];
    [alert addButtonWithTitle:@"OK"];
    [NSApp activateIgnoringOtherApps:YES];
    if ([alert runModal] == NSAlertFirstButtonReturn)
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:[_home stringByAppendingPathComponent:@"diapatch.log"]]];
    [self quit];
}

- (void)refresh {
    if (_alerting) return;
    NSDate *now = NSDate.date;
    NSDictionary *progress = [RunProgress read:_file];
    if (!progress) {
        if ([now timeIntervalSinceDate:_launched] > kNeverStarted) [self problem:@"The update never started."];
        else if (!_failuresOnly) [self show:@{ @"headline" : @"Starting…", @"detail" : @"", @"fraction" : @(-1) } title:nil];
        return;
    }
    NSDictionary *view = [RunProgress presentation:progress now:now];
    NSTimeInterval started = [progress[@"started"] doubleValue];
    if (view[@"problem"]) return [self problem:view[@"problem"]];
    if ([progress[@"state"] isEqual:@"running"] && ![progress[@"queued"] boolValue] && started > 0 && now.timeIntervalSince1970 - started > kRunLimit)
        return [self problem:@"The update is taking too long."];
    NSString *title = [progress[@"title"] length] ? progress[@"title"] : nil;
    if ([view[@"finished"] boolValue]) return [self finished:view progress:progress title:title];
    if (!_failuresOnly) [self show:view title:title];
}

- (void)finished:(NSDictionary *)view progress:(NSDictionary *)progress title:(NSString *)title {
    if (!_finishedAt) _finishedAt = NSDate.date;
    BOOL relaunches = NO;
    for (NSDictionary *step in progress[@"steps"]) relaunches |= [step[@"id"] isEqual:@"relaunch"];
    NSTimeInterval since = -_finishedAt.timeIntervalSinceNow;
    if (!relaunches) {
        if (since > 1.2 || !_window.visible) [self quit];
        return;
    }
    if (_diaRunning()) {
        if (since > 1 || !_window.visible) [self quit];
        return;
    }
    if (since > kReopenWait) return [self problem:@"Dia didn’t reopen. Open it from the Applications folder."];
    if (!_failuresOnly) [self show:@{ @"headline" : @"Reopening Dia…", @"detail" : @"", @"fraction" : @(-1) } title:title];
}

- (void)start {
    [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *timer) { [self refresh]; }];
}
@end

int RunProgressWindow(NSString *home, NSString *app, NSString *run, BOOL failuresOnly, BOOL (^diaRunning)(void)) {
    @autoreleasepool {
        NSApplication *application = NSApplication.sharedApplication;
        application.activationPolicy = NSApplicationActivationPolicyAccessory;
        RunProgressController *controller = [[RunProgressController alloc] initWithHome:home app:app run:run failuresOnly:failuresOnly diaRunning:diaRunning];
        [controller start];
        [application run];
    }
    return 0;
}
