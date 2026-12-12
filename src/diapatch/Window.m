#import "Window.h"
#import <AppKit/AppKit.h>
#import "Progress.h"

static const NSTimeInterval kNeverStarted = 20, kReopenWait = 25, kRunLimit = 15 * 60;

@interface RunProgressController : NSObject <NSWindowDelegate>
@end

@implementation RunProgressController {
    NSString *_home, *_runID, *_shown;
    BOOL _failuresOnly, _closing;
    BOOL (^_diaRunning)(void);
    NSDate *_launched, *_finishedAt;
    NSWindow *_window;
    NSTextField *_headline, *_detail, *_problem;
    NSProgressIndicator *_bar;
    NSStackView *_steps, *_buttons;
    NSTimer *_timer;
}

- (instancetype)initWithHome:(NSString *)home run:(NSString *)runID failuresOnly:(BOOL)failuresOnly diaRunning:(BOOL (^)(void))diaRunning {
    if (!(self = [super init])) return nil;
    _home = home;
    _runID = runID;
    _failuresOnly = failuresOnly;
    _diaRunning = diaRunning;
    _launched = NSDate.date;
    [self build];
    return self;
}

static NSTextField *label(CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *field = [NSTextField wrappingLabelWithString:@""];
    field.font = [NSFont systemFontOfSize:size weight:weight];
    field.textColor = color;
    field.selectable = NO;
    return field;
}

- (void)build {
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 380, 100) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                            backing:NSBackingStoreBuffered defer:NO];
    _window.delegate = self;
    _window.releasedWhenClosed = NO;
    _window.level = NSFloatingWindowLevel;
    _window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    _window.title = @"Updating";
    _headline = label(13, NSFontWeightSemibold, NSColor.labelColor);
    _detail = label(11, NSFontWeightRegular, NSColor.secondaryLabelColor);
    _problem = label(12, NSFontWeightRegular, NSColor.labelColor);
    _bar = [NSProgressIndicator new];
    _bar.style = NSProgressIndicatorStyleBar;
    _bar.minValue = 0;
    _bar.maxValue = 1;
    _bar.indeterminate = YES;
    _steps = [NSStackView stackViewWithViews:@[]];
    _steps.orientation = NSUserInterfaceLayoutOrientationVertical;
    _steps.alignment = NSLayoutAttributeLeading;
    _steps.spacing = 6;
    NSButton *log = [NSButton buttonWithTitle:@"Open Log" target:self action:@selector(openLog:)];
    NSButton *close = [NSButton buttonWithTitle:@"Close" target:self action:@selector(closeWindow:)];
    close.keyEquivalent = @"\r";
    NSView *spacer = [NSView new];
    [spacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _buttons = [NSStackView stackViewWithViews:@[ spacer, log, close ]];
    _buttons.hidden = YES;

    NSStackView *content = [NSStackView stackViewWithViews:@[ _headline, _steps, _bar, _detail, _problem, _buttons ]];
    content.orientation = NSUserInterfaceLayoutOrientationVertical;
    content.alignment = NSLayoutAttributeLeading;
    content.spacing = 12;
    content.edgeInsets = NSEdgeInsetsMake(18, 20, 16, 20);
    [content setCustomSpacing:6 afterView:_bar];
    for (NSView *view in @[ _headline, _bar, _detail, _problem, _buttons ]) [view.widthAnchor constraintEqualToAnchor:content.widthAnchor constant:-40].active = YES;
    [content.widthAnchor constraintEqualToConstant:380].active = YES;
    _window.contentView = content;
    [self refresh];
}

- (NSView *)rowFor:(NSDictionary *)step {
    NSString *state = step[@"state"];
    NSView *icon;
    if ([state isEqual:@"active"]) {
        // Work is in flight, so this one spins.
        NSProgressIndicator *spinner = [NSProgressIndicator new];
        spinner.style = NSProgressIndicatorStyleSpinning;
        spinner.controlSize = NSControlSizeSmall;
        spinner.displayedWhenStopped = YES;
        [spinner startAnimation:nil];
        icon = spinner;
    } else {
        NSString *symbol = @"circle";
        NSColor *tint = NSColor.tertiaryLabelColor;
        if ([state isEqual:@"done"]) { symbol = @"checkmark.circle.fill"; tint = NSColor.systemGreenColor; }
        else if ([state isEqual:@"failed"]) { symbol = @"xmark.circle.fill"; tint = NSColor.systemRedColor; }
        NSImageView *image = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:state]];
        image.contentTintColor = tint;
        icon = image;
    }
    [icon.widthAnchor constraintEqualToConstant:16].active = YES;
    [icon.heightAnchor constraintEqualToConstant:16].active = YES;
    NSTextField *title = [NSTextField labelWithString:step[@"title"]];
    BOOL pending = [state isEqual:@"pending"];
    title.font = [NSFont systemFontOfSize:12 weight:[state isEqual:@"active"] ? NSFontWeightSemibold : NSFontWeightRegular];
    title.textColor = pending ? NSColor.secondaryLabelColor : NSColor.labelColor;
    NSStackView *row = [NSStackView stackViewWithViews:@[ icon, title ]];
    row.spacing = 8;
    return row;
}

- (void)show:(NSDictionary *)view {
    double fraction = [view[@"fraction"] doubleValue];
    // The fraction moves every tick; the rest only when something changes.
    NSMutableDictionary *rest = [view mutableCopy];
    [rest removeObjectForKey:@"fraction"];
    [rest removeObjectForKey:@"detail"];
    NSString *shape = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rest options:NSJSONWritingSortedKeys error:NULL] encoding:NSUTF8StringEncoding];
    if (![shape isEqual:_shown]) {
        _shown = shape;
        _headline.stringValue = view[@"headline"];
        for (NSView *row in _steps.arrangedSubviews) [row removeFromSuperview];
        for (NSDictionary *step in view[@"steps"]) [_steps addArrangedSubview:[self rowFor:step]];
        NSString *problem = view[@"problem"];
        _problem.stringValue = problem ?: @"";
        _problem.hidden = !problem;
        _buttons.hidden = !problem;
        _bar.hidden = problem != nil;
        _detail.hidden = problem != nil;
        [_window layoutIfNeeded];
        [_window setContentSize:_window.contentView.fittingSize];
    }
    _detail.stringValue = view[@"detail"];
    if (fraction < 0) {
        _bar.indeterminate = YES;
        [_bar startAnimation:nil];
    } else {
        [_bar stopAnimation:nil];
        _bar.indeterminate = NO;
        _bar.doubleValue = fraction;
    }
}

- (void)problem:(NSString *)text steps:(NSArray *)steps {
    [self show:@{ @"headline" : @"The update didn’t finish", @"detail" : @"", @"fraction" : @(-1), @"steps" : steps ?: @[], @"problem" : text, @"finished" : @NO }];
    [self reveal];
}

- (void)reveal {
    if (_window.visible) return;
    [_window center];
    [_window orderFrontRegardless];
}

- (void)refresh {
    NSDate *now = NSDate.date;
    NSDictionary *progress = [RunProgress read:[_home stringByAppendingPathComponent:kProgressFile]];
    if (!progress) {
        if ([now timeIntervalSinceDate:_launched] > kNeverStarted) [self problem:@"The update never started." steps:nil];
        else if (!_window.visible && !_failuresOnly) {
            [self show:@{ @"headline" : @"Starting…", @"detail" : @"", @"fraction" : @(-1), @"steps" : @[] }];
            [self reveal];
        }
        return;
    }
    if ([progress[@"title"] length]) _window.title = progress[@"title"];
    NSDictionary *view = [RunProgress presentation:progress now:now];
    NSTimeInterval started = [progress[@"started"] doubleValue];
    if (!view[@"problem"] && [progress[@"state"] isEqual:@"running"] && started > 0 && now.timeIntervalSince1970 - started > kRunLimit) {
        [self problem:@"The update is taking too long." steps:view[@"steps"]];
        return;
    }
    if (view[@"problem"]) {
        [self show:view];
        [self reveal];
        return;
    }
    if ([view[@"finished"] boolValue]) {
        [self finished:view progress:progress];
        return;
    }
    if (!_failuresOnly) {
        [self show:view];
        [self reveal];
    }
}

- (void)finished:(NSDictionary *)view progress:(NSDictionary *)progress {
    if (!_finishedAt) _finishedAt = NSDate.date;
    BOOL relaunches = NO;
    for (NSDictionary *step in progress[@"steps"]) relaunches |= [step[@"id"] isEqual:@"relaunch"];
    NSTimeInterval since = -_finishedAt.timeIntervalSinceNow;
    if (!relaunches) {
        if (_window.visible) [self show:view];
        if (since > 1.2 || !_window.visible) [self leave];
        return;
    }
    if (_diaRunning()) {
        if (since > 1) [self leave];
        else if (_window.visible) [self show:view];
        return;
    }
    if (since > kReopenWait) {
        [self problem:@"Dia didn’t reopen. Open it from the Applications folder." steps:view[@"steps"]];
        return;
    }
    if (!_failuresOnly) {
        NSMutableDictionary *waiting = [view mutableCopy];
        waiting[@"headline"] = @"Reopening Dia…";
        waiting[@"fraction"] = @(-1);
        [self show:waiting];
        [self reveal];
    }
}

- (void)leave {
    if (_closing) return;
    _closing = YES;
    [_timer invalidate];
    [_window orderOut:nil];
    exit(0);
}

- (void)start {
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *timer) { [self refresh]; }];
}

- (void)openLog:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:[_home stringByAppendingPathComponent:@"diapatch.log"]]];
}

- (void)closeWindow:(id)sender { [self leave]; }
- (BOOL)windowShouldClose:(NSWindow *)sender { [self leave]; return NO; }
@end

int RunProgressWindow(NSString *home, NSString *runID, BOOL failuresOnly, BOOL (^diaRunning)(void)) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        RunProgressController *controller = [[RunProgressController alloc] initWithHome:home run:runID failuresOnly:failuresOnly diaRunning:diaRunning];
        [controller start];
        [app run];
    }
    return 0;
}
