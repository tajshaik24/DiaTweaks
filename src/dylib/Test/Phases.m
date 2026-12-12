#import <objc/runtime.h>
#import "Test/Test.h"

// The test covers both tab layouts by sending Dia's own View > Show Tabs in Sidebar and View > Auto-Hide Tabs items to
// the items' own targets. Dia only enables its menu for a key window, which a Dia started for testing doesn't get while
// another app is in front, so each send makes AppKit report the test window as key and main for that one call.
// (Dia's AppleScript `tab layout` would do without a key window, but since Dia 1.61 it refuses every Apple event sent
// from Dia's own process or from a process in its sandbox, with "A privilege violation occurred".)

NSMutableArray<NSString *> *DPSwitchLog;

static NSString *DPSendMenuItem(NSString *title);

BOOL DPAutoHideRun(void) { return getenv("DIAPATCH_TEST_AUTOHIDE") != NULL; }

// Whether the front window's tabs are auto-hidden: the sidebar then waits off the window's left edge, and the top
// strip shrinks to a sliver, until the pointer reaches it.
static BOOL DPTabsHidden(void) {
    for (NSWindow *window in NSApp.orderedWindows) {
        NSView *root = window.contentView.superview ?: window.contentView;
        if (!window.isVisible || !DPFindView(root, ^BOOL(NSView *view) { return DPIsKind(view, DPDiaContentPane); })) continue;
        NSView *footer = DPFindView(root, ^BOOL(NSView *view) { return DPIsKind(view, DPDiaSidebarFooter); });
        if (footer) return NSMinX([footer convertRect:footer.bounds toView:nil]) < 0;
        NSView *clip = DPFindView(root, ^BOOL(NSView *view) { return DPIsKind(view, "_TtC6Window20TabStripClippingView"); });
        return clip && NSHeight(clip.frame) < 20;
    }
    return NO;
}

// nil when the tabs are auto-hidden exactly when this run expects them to be.
NSString *DPCheckAutoHide(void) {
    if (DPTabsHidden() == DPAutoHideRun()) return nil;
    return DPAutoHideRun() ? @"the tabs show, but this run saved Auto-Hide Tabs on" : @"the tabs are hidden, but this run saved Auto-Hide Tabs off";
}

NSString *DPPhaseName(void) {
    NSString *tabs = [DPTabLayout() isEqualToString:@"vertical"] ? @"sidebar" : @"top";
    return DPAutoHideRun() ? [tabs stringByAppendingString:@", auto-hide"] : tabs;
}

// Moves every window's tabs to the other layout, then waits for Dia to settle. `moved` says whether it took.
void DPSwitchLayout(void (^done)(BOOL moved)) {
    NSString *layout = DPTabLayout();
    NSString *said = DPSendMenuItem(@"Show Tabs in Sidebar");
    __block int waits = 0;
    [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        BOOL moved = ![DPTabLayout() isEqualToString:layout];
        if (!moved && ++waits < 40) return;
        [timer invalidate];
        if (!moved) {
            if (!DPSwitchLog) DPSwitchLog = [NSMutableArray array];
            [DPSwitchLog addObject:[NSString stringWithFormat:@"View > Show Tabs in Sidebar: %@; the tabs are still %@", said ?: @"sent, but nothing changed", DPTabLayout()]];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ done(moved); });
    }];
}

// With tabs auto-hidden, each patch on its own is enough to catch what hiding the tabs breaks.
NSArray<NSArray<NSString *> *> *DPAutoHideScenarios(NSArray<NSArray<NSString *> *> *all) {
    NSMutableArray<NSArray<NSString *> *> *some = [NSMutableArray array];
    for (NSArray<NSString *> *scenario in all)
        if (![scenario[0] hasPrefix:@"pairwise"] && ![scenario[0] isEqualToString:@"at launch"]) [some addObject:scenario];
    return some;
}

// A View menu item by its title.
static NSMenuItem *DPMenuItemTitled(NSMenu *menu, NSString *title) {
    for (NSMenuItem *item in menu.itemArray) {
        if (item.action && [item.title isEqualToString:title]) return item;
        NSMenuItem *found = item.submenu ? DPMenuItemTitled(item.submenu, title) : nil;
        if (found) return found;
    }
    return nil;
}

static NSWindow *DPFrontBrowserWindow(void) {
    for (NSWindow *window in NSApp.orderedWindows) {
        NSView *root = window.contentView.superview ?: window.contentView;
        if (window.isVisible && DPFindView(root, ^BOOL(NSView *view) { return DPIsKind(view, DPDiaContentPane); })) return window;
    }
    return nil;
}

// Sends a menu item the way a click would, but to the item's own target. Dia applies its items to the key window, and
// only enables them while Dia is the front app. A test Dia in the background has no key window, so for this one call
// AppKit reports the test window as key and main. nil when something took it, else what went wrong.
static NSString *DPSendMenuItem(NSString *title) {
    NSMenuItem *item = DPMenuItemTitled(NSApp.mainMenu, title);
    if (!item) return [NSString stringWithFormat:@"found no \"%@\" menu item", title];
    NSWindow *window = DPFrontBrowserWindow();
    Method key = class_getInstanceMethod(NSApplication.class, @selector(keyWindow));
    Method main = class_getInstanceMethod(NSApplication.class, @selector(mainWindow));
    IMP oldKey = method_getImplementation(key), oldMain = method_getImplementation(main);
    IMP ours = imp_implementationWithBlock(^NSWindow *(id app) { return window; });
    method_setImplementation(key, ours);
    method_setImplementation(main, ours);
    BOOL sent = item.target && [NSApp sendAction:item.action to:item.target from:item];
    method_setImplementation(key, oldKey);
    method_setImplementation(main, oldMain);
    return sent ? nil : [NSString stringWithFormat:@"found nothing to take %@", NSStringFromSelector(item.action)];
}

static void DPLog(NSString *line) {
    if (!DPSwitchLog) DPSwitchLog = [NSMutableArray array];
    [DPSwitchLog addObject:line];
}

// Readies the window a run tests in, so it needn't come from saved state: a web page in front, for the checks that
// need a real tab, and Auto-Hide Tabs set the way this run wants it.
void DPPrepareWindow(void (^done)(void)) {
    if (!DPFindViews(DPDiaRenderWidget).count) {
        NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
        configuration.activates = NO;
        [NSWorkspace.sharedWorkspace openURLs:@[[NSURL URLWithString:@"https://example.com"]] withApplicationAtURL:NSBundle.mainBundle.bundleURL
                                configuration:configuration completionHandler:nil];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (DPTabsHidden() == DPAutoHideRun()) return done();
        NSString *problem = DPSendMenuItem(@"Auto-Hide Tabs");
        if (problem) DPLog([NSString stringWithFormat:@"Auto-Hide Tabs: %@", problem]);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (DPTabsHidden() != DPAutoHideRun()) DPLog(@"Auto-Hide Tabs didn't change when the test set it");
            done();
        });
    });
}
