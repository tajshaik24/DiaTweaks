#import "StdPatch/Hide.h"

extern DPPatch DPHideSidebarButton;
static char DPButtonKey, DPRetriesKey, DPToolbarFrameKey, DPToolbarMovedKey, DPToolbarGapKey;
static void DPCloseToolbarGap(NSView *toolbar);
static NSHashTable<NSView *> *DPHeaders;
static NSMapTable<NSView *, NSView *> *DPToolbarLights;
// Retries past this mean the header has no toggle (Peek's, Little Dia's), so its layouts stop looking for one.
static const NSUInteger DPMaxRetries = 8;

static BOOL DPIsSidebarButton(NSView *view) { return DPHasLabel(view, @"Toggle sidebar"); }

// A hidden view keeps its slot in a stack, so the header's buttons would sit apart where the toggle was: let the stack drop it.
// Dropped, it isn't a subview, so the header keeps it.
static void DPSidebarHeader_layout(NSView *self, SEL _cmd) {
    NSArray *held = DPGet(self, &DPButtonKey);
    if (!DPHideSidebarButton.on && !held) return DPCallOriginal(DPSidebarHeader_layout, self);
    if (DPHideSidebarButton.on) [DPHeaders addObject:self];
    // Dia can rebuild the header's stack, which leaves the remembered toggle behind: look for the new one.
    NSStackView *heldStack = held.lastObject;
    if (held && (heldStack.superview == nil || ![heldStack isDescendantOf:self]
                 || !([heldStack.views containsObject:held.firstObject] || [heldStack.detachedViews containsObject:held.firstObject]))) {
        DPSet(self, &DPButtonKey, held = nil);
        DPSet(self, &DPRetriesKey, nil);
    }
    if (!held && DPHideSidebarButton.on && [DPGet(self, &DPRetriesKey) unsignedIntegerValue] < DPMaxRetries) {
        NSView *button = DPFindView(self, ^BOOL(NSView *view) { return DPIsSidebarButton(view); });
        if ([button.superview isKindOfClass:NSStackView.class]) DPSet(self, &DPButtonKey, held = @[ button, button.superview ]);
        // At launch Dia can lay the header out before the toggle has its label, and nothing lays it out again.
        NSUInteger retries = [DPGet(self, &DPRetriesKey) unsignedIntegerValue];
        if (held) {
            if (retries) DPSet(self, &DPRetriesKey, nil);
        } else if (self.window && retries < DPMaxRetries) {
            DPSet(self, &DPRetriesKey, @(retries + 1));
            __weak NSView *header = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{ header.needsLayout = YES; });
        }
    }
    NSStackView *stack = held.lastObject;
    // A dropped view is listed in detachedViews, not always in views.
    if (stack && ([stack.views containsObject:held.firstObject] || [stack.detachedViews containsObject:held.firstObject])) {
        // Writing a priority the stack already has re-invalidates its layout, so only write a new one.
        NSStackViewVisibilityPriority priority = DPHideSidebarButton.on ? NSStackViewVisibilityPriorityNotVisible : NSStackViewVisibilityPriorityMustHold;
        if ([stack visibilityPriorityForView:held.firstObject] != priority) {
            [stack setVisibilityPriority:priority forView:held.firstObject];
            // Dia sizes the corner header from its stack only when the header's parent lays out, and the toolbar beside it
            // lines up with the window buttons after that.
            self.superview.superview.needsLayout = YES;
            __weak NSWindow *window = self.window;
            dispatch_async(dispatch_get_main_queue(), ^{
                for (NSView *toolbar in DPFindViews(DPDiaToolbar)) if (toolbar.window == window) DPCloseToolbarGap(toolbar);
            });
        }
    }
    if (!DPHideSidebarButton.on) DPSet(self, &DPButtonKey, nil);
    DPCallOriginal(DPSidebarHeader_layout, self);
}

// The window buttons beside this toolbar, when Dia draws them over its leading edge (tabs auto-hidden, or in full screen).
static BOOL DPLightsOver(NSView *lights, NSView *toolbar, NSRect bar) {
    if (!lights || lights.window != toolbar.window || lights.hiddenOrHasHiddenAncestor) return NO;
    NSRect r = [lights convertRect:lights.bounds toView:nil];
    return NSMinX(r) >= NSMinX(bar) && NSMaxX(r) < NSMidX(bar) && NSMinY(r) < NSMaxY(bar) && NSMaxY(r) > NSMinY(bar);
}

static NSView *DPLightsBeside(NSView *toolbar) {
    NSRect bar = [toolbar convertRect:toolbar.bounds toView:nil];
    // The toolbar lays out far more often than the window buttons change, so check last time's before walking the headers.
    NSView *known = [DPToolbarLights objectForKey:toolbar];
    if (DPLightsOver(known, toolbar, bar)) return known;
    for (NSView *header in DPHeaders.allObjects) {
        if (header.window != toolbar.window || header.hiddenOrHasHiddenAncestor) continue;
        NSView *lights = DPFindView(header, ^BOOL(NSView *view) { return DPIsKind(view, DPDiaTrafficLights); });
        if (DPLightsOver(lights, toolbar, bar)) {
            [DPToolbarLights setObject:lights forKey:toolbar];
            return lights;
        }
    }
    [DPToolbarLights removeObjectForKey:toolbar];
    return nil;
}

// How far the toolbar's leading items move: from where Dia starts them, past the corner header's full width, to where the
// hidden toggle sat after the window buttons.
CGFloat DPToolbarGap(CGFloat leading, CGFloat lightsEnd, CGFloat spacing) {
    CGFloat gap = leading - (lightsEnd + spacing);
    return gap > 0.5 ? gap : 0;
}

// Leading items move left by the gap; one that reaches past the middle (the address field) keeps its trailing edge.
static NSRect DPShifted(NSRect dia, CGFloat leading, CGFloat gap, CGFloat mid) {
    if (gap <= 0 || NSWidth(dia) <= 0 || NSMinX(dia) < leading - 0.5 || NSMinX(dia) >= mid) return dia;
    NSRect target = dia;
    target.origin.x -= gap;
    if (NSMaxX(dia) > mid) target.size.width += gap;
    return target;
}

// Dia starts the toolbar after the corner header's width as it was with the toggle, so with the toggle dropped the back
// button and the rest of the leading items move up into its place, and the address field keeps its trailing edge.
static void DPCloseToolbarGap(NSView *toolbar) {
    if (!DPHideSidebarButton.on && !DPGet(toolbar, &DPToolbarMovedKey)) return;
    NSMutableArray<NSView *> *items = [NSMutableArray new];
    for (NSView *row in toolbar.subviews)
        for (NSView *item in row.subviews)
            if (!item.hidden || DPGet(item, &DPToolbarFrameKey)) [items addObject:item];
    CGFloat mid = NSMidX(toolbar.bounds), leading = CGFLOAT_MAX;
    for (NSView *item in items) {
        NSRect dia = [DPDiaValue(item, &DPToolbarFrameKey, @(item.frame)) rectValue];
        if (!item.hidden && NSWidth(dia) > 0 && NSMinX(dia) >= 0 && NSMinX(dia) < mid) leading = MIN(leading, NSMinX(dia));
    }
    // In a layout storm, keep the last gap rather than measure again, so the items don't go back for one pass and move the next.
    NSArray *last = DPGet(toolbar, &DPToolbarGapKey);
    BOOL storm = !DPMayAdjust(toolbar);
    NSView *lights = !storm && DPHideSidebarButton.on && leading < CGFLOAT_MAX ? DPLightsBeside(toolbar) : nil;
    CGFloat gap = 0;
    if (storm) {
        if (DPHideSidebarButton.on && last) leading = [last[0] doubleValue], gap = [last[1] doubleValue];
    } else if (lights) {
        NSRect r = [toolbar convertRect:[lights convertRect:lights.bounds toView:nil] fromView:nil];
        NSStackView *stack = [lights.superview isKindOfClass:NSStackView.class] ? (NSStackView *)lights.superview : nil;
        CGFloat spacing = stack ? [stack customSpacingAfterView:lights] : 10;
        if (stack && spacing == NSStackViewSpacingUseDefault) spacing = stack.spacing;
        gap = DPToolbarGap(leading, NSMaxX(r), spacing);
    }
    // Before any frame changes: the address field's own setFrame: hook reads it.
    DPSet(toolbar, &DPToolbarGapKey, gap > 0 ? @[ @(leading), @(gap), @(mid) ] : nil);
    BOOL moved = NO;
    for (NSView *item in items) {
        NSRect dia = [DPDiaValue(item, &DPToolbarFrameKey, @(item.frame)) rectValue];
        NSRect target = item.hidden ? dia : DPShifted(dia, leading, gap, mid);
        if (NSEqualRects(dia, target)) {
            if (DPGet(item, &DPToolbarFrameKey)) {
                DPSet(item, &DPToolbarFrameKey, nil);
                if (!NSEqualRects(item.frame, dia)) item.frame = dia;
            }
            continue;
        }
        DPOverride(item, &DPToolbarFrameKey, @(dia), @(target));
        if (!NSEqualRects(item.frame, target)) item.frame = target;
        moved = YES;
    }
    DPSet(toolbar, &DPToolbarMovedKey, moved ? @YES : nil);
}

// Dia also sets the address field's frame outside the toolbar's layout, as the page or the trailing buttons change.
static void DPAddressField_setFrame(NSView *self, SEL _cmd, NSRect frame) {
    NSArray *gap = DPGet(self.superview.superview, &DPToolbarGapKey);
    if (!gap && !DPGet(self, &DPToolbarFrameKey)) return DPCallOriginal(DPAddressField_setFrame, self, frame);
    NSRect dia = [DPDiaValue(self, &DPToolbarFrameKey, @(frame)) rectValue];
    NSRect target = gap ? DPShifted(dia, [gap[0] doubleValue], [gap[1] doubleValue], [gap[2] doubleValue]) : dia;
    if (NSEqualRects(dia, target)) DPSet(self, &DPToolbarFrameKey, nil);
    else DPOverride(self, &DPToolbarFrameKey, @(dia), @(target));
    DPCallOriginal(DPAddressField_setFrame, self, target);
}

static void DPToolbar_layout(NSView *self, SEL _cmd) {
    DPCallOriginal(DPToolbar_layout, self);
    DPCloseToolbarGap(self);
}

// Hides apply once per change, not each frame, so the headers drop or take back the toggle then.
static void DPApplyHideSidebarButton(DPPatch *patch) {
    DPApplyHides(patch);
    for (NSView *header in DPFindViews(DPDiaSidebarHeader)) {
        DPSet(header, &DPRetriesKey, nil);
        header.needsLayout = YES;
    }
    // After the headers, which find the window buttons the toolbar lines up with.
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSView *toolbar in DPFindViews(DPDiaToolbar)) DPCloseToolbarGap(toolbar);
    });
}

static void DPInstallHideSidebarButton(void) {
    DPHeaders = [NSHashTable weakObjectsHashTable];
    DPToolbarLights = [NSMapTable weakToWeakObjectsMapTable];
    DPHook(DPDiaSidebarHeader, @selector(layout), (IMP)DPSidebarHeader_layout);
    DPHook(DPDiaToolbar, @selector(layout), (IMP)DPToolbar_layout);
    DPHook(DPDiaAddressField, @selector(setFrame:), (IMP)DPAddressField_setFrame);
}

DP_PATCH(DPHideSidebarButton) {
    .key = @"hideSidebarButton",
    .order = 50,
    .title = @"Hide Sidebar Button",
    .detail = @"Hide the sidebar toggle at the top left of the toolbar.",
    .symbol = @"rectangle.lefthalf.filled",
    .tint = @"systemIndigoColor",
    .section = @"Toolbar",
    .classes = DPClasses(DPDiaToolbar),
    .disabledBy = @"hideToolbar",
    .hides = DPIsSidebarButton,
    .install = DPInstallHideSidebarButton,
    .apply = DPApplyHideSidebarButton,
};
