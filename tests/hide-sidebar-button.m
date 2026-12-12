#import <AppKit/AppKit.h>
#import "StdPatch/StdPatch.h"
#import "StdPatch/Hide.h"

extern DPPatch DPHideSidebarButton;
CGFloat DPToolbarGap(CGFloat leading, CGFloat lightsEnd, CGFloat spacing);

BOOL DPTesting = YES;
static int gApplyHidesCalls;
void DPApplyHides(DPPatch *patch) { gApplyHidesCalls++; }
NSString *DPVerifyHides(DPPatch *patch) { return nil; }

@interface _TtC10TabSidebar17SidebarHeaderView : NSView
@end
@implementation _TtC10TabSidebar17SidebarHeaderView
@end
@interface _TtC5ARCUI21WindowStandardButtons : NSView
@end
@implementation _TtC5ARCUI21WindowStandardButtons
@end

// Dia's toolbar places its items in layout from where it thinks the corner header ends, as here from a fixed leading edge.
@interface _TtC13NavigationBar17NavigationBarView : NSView
@property NSView *row, *back, *reload, *trailing;
@property NSView *field;
@property CGFloat diaLeading;
@end
@interface _TtC13NavigationBar16AssistantBarView : NSView
@end
@implementation _TtC13NavigationBar16AssistantBarView
@end
@implementation _TtC13NavigationBar17NavigationBarView
- (void)layout {
    CGFloat x = self.diaLeading;
    self.back.frame = NSMakeRect(x, 6, 30, 30);
    self.reload.frame = NSMakeRect(x + 35, 6, 30, 30);
    self.field.frame = NSMakeRect(x + 70, 6, NSWidth(self.bounds) - 40 - (x + 70), 30);
    self.trailing.frame = NSMakeRect(NSWidth(self.bounds) - 36, 6, 30, 30);
}
@end

@interface DPVisibleWindow : NSWindow
@end
@implementation DPVisibleWindow
- (BOOL)isVisible { return YES; }
@end

static NSArray<NSWindow *> *gWindows;
static NSArray<NSWindow *> *DPApp_windows(NSApplication *self, SEL _cmd) { return gWindows; }

static int failures;
#define CHECK(cond, msg) do { if (!(cond)) { printf("FAIL: %s\n", msg); failures++; } } while (0)

static void Spin(void) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]]; }

static void Set(BOOL on, NSView *header, NSView *toolbar) {
    DPHideSidebarButton.on = on;
    DPHideSidebarButton.apply(&DPHideSidebarButton);
    [header layout];
    [header layoutSubtreeIfNeeded];  // Where a stack detaches or takes back a view, as Dia's layout pass does.
    Spin();
    [toolbar layout];
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        DPHookClass(NSApplication.class, @selector(windows), (IMP)DPApp_windows);
        DPHideSidebarButton.install();

        CHECK(DPToolbarGap(127, 74, 10) == 43, "the toolbar moves from Dia's start to where the toggle sat");
        CHECK(DPToolbarGap(80, 74, 10) == 0, "a toolbar already past the window buttons doesn't move");

        NSWindow *window = [[DPVisibleWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1000, 600) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        gWindows = @[ window ];
        NSView *content = window.contentView;

        // The corner header over the toolbar's leading edge: window buttons, the sidebar toggle, then another button.
        _TtC10TabSidebar17SidebarHeaderView *header = [[_TtC10TabSidebar17SidebarHeaderView alloc] initWithFrame:NSMakeRect(0, 550, 128, 50)];
        NSStackView *stack = [[NSStackView alloc] initWithFrame:NSMakeRect(14, 8, 104, 34)];
        stack.spacing = 2;
        _TtC5ARCUI21WindowStandardButtons *lights = [[_TtC5ARCUI21WindowStandardButtons alloc] initWithFrame:NSMakeRect(0, 0, 60, 34)];
        NSButton *toggle = [NSButton buttonWithTitle:@"" target:nil action:nil];
        toggle.accessibilityLabel = @"Toggle sidebar";
        NSButton *profile = [NSButton buttonWithTitle:@"P" target:nil action:nil];
        [stack addArrangedSubview:lights];
        [stack addArrangedSubview:toggle];
        [stack addArrangedSubview:profile];
        [stack setCustomSpacing:10 afterView:lights];
        [header addSubview:stack];

        _TtC13NavigationBar17NavigationBarView *toolbar = [[_TtC13NavigationBar17NavigationBarView alloc] initWithFrame:NSMakeRect(0, 558, 1000, 42)];
        toolbar.row = [[NSView alloc] initWithFrame:toolbar.bounds];
        toolbar.back = [[NSView alloc] initWithFrame:NSZeroRect];
        toolbar.reload = [[NSView alloc] initWithFrame:NSZeroRect];
        toolbar.field = [[_TtC13NavigationBar16AssistantBarView alloc] initWithFrame:NSZeroRect];
        toolbar.trailing = [[NSView alloc] initWithFrame:NSZeroRect];
        for (NSView *item in @[ toolbar.back, toolbar.reload, toolbar.field, toolbar.trailing ]) [toolbar.row addSubview:item];
        [toolbar addSubview:toolbar.row];
        toolbar.diaLeading = 127;
        [content addSubview:toolbar];
        [content addSubview:header];
        [toolbar layout];
        [stack layoutSubtreeIfNeeded];
        CGFloat fieldEnd = NSMaxX(toolbar.field.frame), trailingX = NSMinX(toolbar.trailing.frame);

        Set(YES, header, toolbar);
        CGFloat lightsEnd = NSMaxX([lights convertRect:lights.bounds toView:toolbar]);  // Where they sit once the toggle's gone.
        CHECK(gApplyHidesCalls == 1, "turning it on still applies the hide");
        CHECK([stack.detachedViews containsObject:toggle] && [stack visibilityPriorityForView:toggle] == NSStackViewVisibilityPriorityNotVisible,
              "the header's stack drops the hidden toggle, so its buttons close up");
        CHECK(fabs(NSMinX(toolbar.back.frame) - (lightsEnd + 10)) < 0.5,
              ([NSString stringWithFormat:@"the back button moves into the toggle's place (x %.1f)", NSMinX(toolbar.back.frame)].UTF8String));
        CHECK(fabs(NSMinX(toolbar.reload.frame) - (NSMinX(toolbar.back.frame) + 35)) < 0.5, "the other leading buttons move with it");
        CHECK(fabs(NSMaxX(toolbar.field.frame) - fieldEnd) < 0.5, "the address field keeps its trailing edge");
        CHECK(NSMinX(toolbar.trailing.frame) == trailingX, "the trailing buttons stay put");

        [toolbar layout];
        CHECK(fabs(NSMinX(toolbar.back.frame) - (lightsEnd + 10)) < 0.5, "another toolbar layout keeps it there");
        toolbar.field.frame = NSMakeRect(197, 6, NSWidth(toolbar.bounds) - 40 - 197, 30);
        CHECK(fabs(NSMinX(toolbar.field.frame) - (NSMinX(toolbar.back.frame) + 70)) < 0.5 && fabs(NSMaxX(toolbar.field.frame) - fieldEnd) < 0.5,
              "Dia setting the address field's frame on its own still gets the move");

        CGFloat shiftedX = NSMinX(toolbar.back.frame);
        for (int i = 0; i < 40; i++) [toolbar layout];
        CHECK(NSMinX(toolbar.back.frame) == shiftedX, "a storm of layouts in one turn leaves the toolbar where it was, not back and forth");
        Spin();

        // Dia rebuilds the header's stack with a new toggle: the new one is dropped too.
        NSStackView *rebuilt = [[NSStackView alloc] initWithFrame:stack.frame];
        rebuilt.spacing = 2;
        NSButton *newToggle = [NSButton buttonWithTitle:@"" target:nil action:nil];
        newToggle.accessibilityLabel = @"Toggle sidebar";
        [stack removeFromSuperview];
        [rebuilt addArrangedSubview:lights];
        [rebuilt addArrangedSubview:newToggle];
        [rebuilt setCustomSpacing:10 afterView:lights];
        [header addSubview:rebuilt];
        header.needsLayout = YES;
        [header layout];
        [header layoutSubtreeIfNeeded];
        CHECK([rebuilt.detachedViews containsObject:newToggle], "a rebuilt header stack drops its new toggle as well");
        [rebuilt removeFromSuperview];
        [stack insertArrangedSubview:lights atIndex:0];
        [stack setCustomSpacing:10 afterView:lights];
        [header addSubview:stack];
        header.needsLayout = YES;
        [header layout];
        [header layoutSubtreeIfNeeded];
        Spin();
        [toolbar layout];

        Set(NO, header, toolbar);
        CHECK(![stack.detachedViews containsObject:toggle], "turning it off puts the toggle back in the stack");
        CHECK(NSMinX(toolbar.back.frame) == 127 && NSMinX(toolbar.field.frame) == 197 && NSMaxX(toolbar.field.frame) == fieldEnd,
              "and the toolbar back where Dia put it");
        toolbar.field.frame = NSMakeRect(197, 6, NSWidth(toolbar.bounds) - 40 - 197, 30);
        CHECK(NSMinX(toolbar.field.frame) == 197, "Dia's own address field frame is left alone while it's off");

        // With the sidebar docked, the toolbar starts after the sidebar and the window buttons aren't beside it.
        Set(YES, header, toolbar);
        toolbar.frame = NSMakeRect(190, 558, 810, 42);
        toolbar.row.frame = toolbar.bounds;
        [toolbar layout];
        CHECK(NSMinX(toolbar.back.frame) == 127, "a toolbar with no window buttons over its leading edge doesn't move");
        Set(NO, header, toolbar);

        if (failures) return 1;
        puts("hide-sidebar-button: all checks passed");
    }
    return 0;
}
