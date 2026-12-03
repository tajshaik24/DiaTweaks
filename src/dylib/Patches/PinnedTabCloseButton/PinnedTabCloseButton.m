#import "Patches/PinnedTabCloseButton/PinnedTabs.h"

enum { DPDisplayNever = 0, DPDisplayIfSpace = 1 };

static NSHashTable *DPCleared;
static char DPDisplayModeKey;

struct DPSwiftFieldRecord { uint32_t flags; int32_t mangledType; int32_t fieldName; };
struct DPSwiftFieldDescriptor { int32_t mangledType, superclass; uint16_t kind, recordSize; uint32_t numFields; struct DPSwiftFieldRecord fields[1]; };
struct DPSwiftStructDescriptor { uint32_t flags; int32_t parent, name, accessFn, fields; uint32_t numFields, fieldOffsetVectorOffset; };

static ptrdiff_t DPSwiftFieldOffset(const void *metadata, const char *target) {
    if (!metadata) return -1;
    const struct DPSwiftStructDescriptor *desc = ((const struct DPSwiftStructDescriptor *const *)metadata)[1];
    if (!desc || !desc->fields || !desc->fieldOffsetVectorOffset) return -1;
    const struct DPSwiftFieldDescriptor *fd = (const struct DPSwiftFieldDescriptor *)((const char *)&desc->fields + desc->fields);
    const uint32_t *offsets = (const uint32_t *)((const uintptr_t *)metadata + desc->fieldOffsetVectorOffset);
    for (uint32_t i = 0; i < fd->numFields && i < desc->numFields; i++) {
        const struct DPSwiftFieldRecord *rec = (const struct DPSwiftFieldRecord *)((const char *)fd->fields + i * fd->recordSize);
        if (rec->fieldName && strcmp((const char *)&rec->fieldName + rec->fieldName, target) == 0) return (ptrdiff_t)offsets[i];
    }
    return -1;
}

static BOOL DPCloseStatePointers(NSView *content, BOOL **hovered, BOOL **selected, uint8_t **mode) {
    id vm = DPSwiftValue(content, @"viewModel");
    id subject = DPSwiftValue(vm, @"stateSubject");
    if (!subject) {
        void **vmSlot = DPIvar(content, "viewModel");
        id rawVM = vmSlot && *vmSlot ? (__bridge id)*vmSlot : nil;
        void **subSlot = rawVM ? DPIvar(rawVM, "stateSubject") : NULL;
        if (subSlot && *subSlot) subject = (__bridge id)*subSlot;
    }
    if (!subject) return NO;
    BOOL *h = DPIvar(subject, "isTabHovered"), *s = DPIvar(subject, "isTabSelected");
    uint8_t *m = DPIvar(subject, "closeButtonDisplayMode");
    if (h && s && m) { *hovered = h; *selected = s; *mode = m; return YES; }
    uint8_t *cur = DPIvar(subject, "currentValue");
    if (!cur) return NO;
    static ptrdiff_t hovOff = -2, selOff = -2, modeOff = -2;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const uintptr_t *words = (const uintptr_t *)(__bridge const void *)object_getClass(subject);
        for (int i = 8; i < 28; i++) {
            uintptr_t w = words[i];
            if (w <= 0x100000000ULL || (w & 7) != 0) continue;
            if (*(const uint64_t *)w != 0x200) continue;
            const void *meta = (const void *)w;
            ptrdiff_t mo = DPSwiftFieldOffset(meta, "closeButtonDisplayMode");
            if (mo < 0) continue;
            hovOff = DPSwiftFieldOffset(meta, "isTabHovered");
            selOff = DPSwiftFieldOffset(meta, "isTabSelected");
            modeOff = mo;
            break;
        }
    });
    if (hovOff < 0 || selOff < 0 || modeOff < 0) return NO;
    *hovered = (BOOL *)(cur + hovOff);
    *selected = (BOOL *)(cur + selOff);
    *mode = cur + modeOff;
    return YES;
}

static void DPSyncContentCloseDisplay(NSView *content) {
    NSView *tab = DPEnclosingTab(content);
    __attribute__((objc_precise_lifetime)) id controller = tab ? DPViewModelDelegate(tab) : nil;
    if (!controller || DPIvar(controller, "suppressesCloseButton")) return;
    BOOL *hovered = NULL, *selected = NULL;
    uint8_t *mode = NULL;
    if (!DPCloseStatePointers(content, &hovered, &selected, &mode)) return;
    __attribute__((objc_precise_lifetime)) id attributes = DPAttributes(content);
    BOOL *pinned = DPPinnedIvar(attributes);
    BOOL wantHoverClose = DPPinnedTabCloseButton.on && pinned && *pinned && *hovered && !*selected;
    if (wantHoverClose) {
        if (*mode == DPDisplayNever) {
            *mode = DPDisplayIfSpace;
            DPSet(content, &DPDisplayModeKey, @YES);
        }
    } else if ([DPGet(content, &DPDisplayModeKey) boolValue]) {
        if (*mode == DPDisplayIfSpace) *mode = DPDisplayNever;
        DPSet(content, &DPDisplayModeKey, nil);
    }
}

static void DPCloseContent_layout(NSView *self, SEL _cmd) {
    DPSyncContentCloseDisplay(self);
    DPCallOriginal(DPCloseContent_layout, self);
}

static void DPAllowClose(NSView *tab) {
    __attribute__((objc_precise_lifetime)) id controller = DPViewModelDelegate(tab);
    BOOL *suppress = DPIvar(controller, "suppressesCloseButton");
    if (!suppress || !*suppress) return;
    *suppress = NO;
    [DPCleared addObject:controller];
}

static void DPSyncHoverTracker(id tracker) {
    __autoreleasing id *slot = (__autoreleasing id *)DPIvar(tracker, "view");
    NSView *tab = slot ? DPEnclosingTab(objc_loadWeak(slot)) : nil;
    if (!tab) return;
    Class cls = objc_getClass(DPDiaTabContentView);
    if (!cls) return;
    DPFindView(tab, ^BOOL(NSView *content) {
        if ([content isKindOfClass:cls]) {
            BOOL *h = NULL, *s = NULL;
            uint8_t *m = NULL;
            BOOL hadKey = [DPGet(content, &DPDisplayModeKey) boolValue];
            uint8_t before = DPCloseStatePointers(content, &h, &s, &m) ? *m : 255;
            DPSyncContentCloseDisplay(content);
            BOOL hasKey = [DPGet(content, &DPDisplayModeKey) boolValue];
            if ((m && *m != before) || hadKey != hasKey) content.needsLayout = YES;
        }
        return NO;
    });
}

static void DPTracker_mouseEntered(id self, SEL _cmd, NSEvent *event) {
    if (DPPinnedTabCloseButton.on) {
        __autoreleasing id *view = (__autoreleasing id *)DPIvar(self, "view");
        if (view) DPAllowClose(DPEnclosingTab(objc_loadWeak(view)));
    }
    DPCallOriginal(DPTracker_mouseEntered, self, event);
    if (DPPinnedTabCloseButton.on) DPSyncHoverTracker(self);
}

static void DPTracker_mouseExited(id self, SEL _cmd, NSEvent *event) {
    DPCallOriginal(DPTracker_mouseExited, self, event);
    DPSyncHoverTracker(self);
}

static void DPTab_layout(NSView *self, SEL _cmd) {
    DPCallOriginal(DPTab_layout, self);
    if (DPPinnedTabCloseButton.on) DPAllowClose(self);
}

static void DPCollectViewsIn(NSView *view, Class cls, NSMutableArray<NSView *> *out, NSHashTable *seen) {
    if ([view isKindOfClass:cls] && ![seen containsObject:view]) {
        [seen addObject:view];
        [out addObject:view];
    }
    for (NSView *sub in view.subviews) DPCollectViewsIn(sub, cls, out, seen);
}

static NSArray<NSView *> *DPAllWindowViews(const char *className) {
    NSMutableArray<NSView *> *out = [DPFindViews(className) mutableCopy];
    Class cls = objc_getClass(className);
    if (!cls) return out;
    NSHashTable *seen = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    for (NSView *v in out) [seen addObject:v];
    for (NSWindow *window in NSApp.windows) DPCollectViewsIn(window.contentView, cls, out, seen);
    return out;
}

static void DPApplyPinnedTabCloseButton(DPPatch *patch) {
    DPRelayoutTabContents();
    if (patch->on) {
        for (NSView *tab in DPAllWindowViews(DPDiaTabView)) DPAllowClose(tab);
        return;
    }
    for (NSView *content in DPAllWindowViews(DPDiaTabContentView)) {
        if ([DPGet(content, &DPDisplayModeKey) boolValue]) {
            DPSyncContentCloseDisplay(content);
            content.needsLayout = YES;
        }
    }
    if (!DPCleared.count) return;
    NSMutableSet *unpinned = [NSMutableSet set];
    for (NSView *content in DPAllWindowViews(DPDiaTabContentView)) {
        __attribute__((objc_precise_lifetime)) id attributes = DPAttributes(content);
        BOOL *pinned = DPPinnedIvar(attributes);
        id controller = pinned && !*pinned ? DPViewModelDelegate(DPEnclosingTab(content)) : nil;
        if (controller) [unpinned addObject:controller];
    }
    for (id controller in DPCleared.allObjects) {
        BOOL *suppress = [unpinned containsObject:controller] ? NULL : DPIvar(controller, "suppressesCloseButton");
        if (suppress) *suppress = YES;
    }
    [DPCleared removeAllObjects];
}

static NSString *DPVerifyPinnedTabCloseButton(DPPatch *patch) {
    for (NSView *tab in DPFindViews(DPDiaTabView)) {
        __attribute__((objc_precise_lifetime)) id controller = DPViewModelDelegate(tab);
        if (!controller || tab.needsLayout) continue;
        BOOL *suppress = DPIvar(controller, "suppressesCloseButton");
        if (suppress) {
            if (patch->on && *suppress) return @"pinned tab hides its close button";
        } else if (!DPIvar(controller, "requestedCloseButtonStyle")) {
            // Dia 1.59+ replaced suppressesCloseButton with TabContentViewModel.State.closeButtonDisplayMode.
            return @"tab has no close button setting";
        }
    }
    for (NSView *content in DPFindViews(DPDiaTabContentView)) {
        if (content.needsLayout) continue;
        NSView *tab = DPEnclosingTab(content);
        __attribute__((objc_precise_lifetime)) id controller = tab ? DPViewModelDelegate(tab) : nil;
        if (!controller || DPIvar(controller, "suppressesCloseButton")) continue;
        BOOL *hovered = NULL, *selected = NULL;
        uint8_t *mode = NULL;
        if (!DPCloseStatePointers(content, &hovered, &selected, &mode)) continue;
        __attribute__((objc_precise_lifetime)) id attributes = DPAttributes(content);
        BOOL *pinned = DPPinnedIvar(attributes);
        if (patch->on && pinned && *pinned && *hovered && !*selected && *mode == DPDisplayNever)
            return @"hovered pinned tab hides its close button";
        if (!patch->on && [DPGet(content, &DPDisplayModeKey) boolValue])
            return @"pinned tab keeps its hover close button override";
    }
    return nil;
}

static void DPInstallPinnedTabCloseButton(void) {
    DPCleared = [NSHashTable weakObjectsHashTable];
    DPHook(DPDiaHoverTracker, @selector(mouseEntered:), (IMP)DPTracker_mouseEntered);
    DPHook(DPDiaHoverTracker, @selector(mouseExited:), (IMP)DPTracker_mouseExited);
    DPHook(DPDiaTabView, @selector(layout), (IMP)DPTab_layout);
    DPHook(DPDiaTabContentView, @selector(layout), (IMP)DPCloseContent_layout);
}

DP_PATCH(DPPinnedTabCloseButton) {
    .key = @"pinnedTabCloseButton",
    .order = 83,
    .section = @"Sidebar & Tab Bar",
    .group = @"pinnedTabs",
    .title = @"Close Button on Pinned Tabs",
    .detail = @"Show the close button when you point at a pinned tab outside a folder, as Dia does for tabs in a pinned folder.",
    .symbol = @"xmark.circle.fill",
    .tint = @"systemTealColor",
    .classes = DPClasses(DPDiaTabView, DPDiaTabContentView, DPDiaHoverTracker),
    .install = DPInstallPinnedTabCloseButton,
    .apply = DPApplyPinnedTabCloseButton,
    .verify = DPVerifyPinnedTabCloseButton,
};
