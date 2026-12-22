#import "Updates/UpdateWindow.h"
#import "Settings/Settings.h"

@implementation DPUpdateState
@end

static NSArray<NSString *> *DPAllParts(void) { return @[ DPDia, DPTweaks ]; }

NSString *DPUpdateVersionText(NSString *part) {
    DPUpdates *updates = DPUpdates.shared;
    id version = updates.found[part][[updates staged:part] ? @"staged" : @"latest"];
    return [version isKindOfClass:NSString.class] ? [NSString stringWithFormat:@"%@ %@", DPPartName(part), version] : DPPartName(part);
}

static NSString *DPInstalledText(NSString *part) {
    id version = DPUpdates.shared.found[part][@"installed"];
    return [version isKindOfClass:NSString.class] ? version : nil;
}

DPUpdateState *DPUpdateStateNow(BOOL includeSkipped) {
    DPUpdates *updates = DPUpdates.shared;
    DPUpdateState *state = [DPUpdateState new];
    state.progress = -1;
    NSMutableArray<NSString *> *downloading = [NSMutableArray new], *staged = [NSMutableArray new], *available = [NSMutableArray new];
    for (NSString *part in DPAllParts()) {
        if ([updates downloading:part]) [downloading addObject:part];
        else if ([updates staged:part]) [staged addObject:part];
        else if ([updates available:part] && (includeSkipped || ![updates skipped:part])) [available addObject:part];
    }
    if (updates.installing) {
        state.kind = DPUpdateInstalling;
        state.parts = [staged arrayByAddingObjectsFromArray:downloading];
    } else if (downloading.count) {
        state.kind = DPUpdateDownloading;
        state.parts = downloading;
        state.progress = [updates progress:downloading.firstObject];
    } else if (staged.count) {
        state.kind = DPUpdateReady;
        state.parts = staged;
    } else if (available.count) {
        state.kind = DPUpdateAvailable;
        state.parts = available;
    } else {
        state.kind = updates.checking ? DPUpdateChecking : DPUpdateIdle;
        state.parts = @[];
    }
    return state;
}

static NSString *DPNames(NSArray<NSString *> *parts) {
    NSMutableArray *names = [NSMutableArray new];
    for (NSString *part in parts) [names addObject:DPPartName(part)];
    return [names componentsJoinedByString:@" and "];
}

NSString *DPUpdateMenuTitle(DPUpdateState *state) {
    switch (state.kind) {
        case DPUpdateDownloading:
            return state.progress >= 0 ? [NSString stringWithFormat:@"Downloading Update… %.0f%%", state.progress * 100] : @"Downloading Update…";
        case DPUpdateReady:
            return state.parts.count == 1 ? [@"Restart to Update to " stringByAppendingString:DPUpdateVersionText(state.parts[0])] : @"Restart to Update";
        case DPUpdateAvailable: {
            NSMutableArray *texts = [NSMutableArray new];
            for (NSString *part in state.parts) [texts addObject:DPUpdateVersionText(part)];
            return [NSString stringWithFormat:@"Update Available: %@…", [texts componentsJoinedByString:@" and "]];
        }
        default:
            return @"Check for Updates…";
    }
}

NSDictionary *DPUpdateStatusPresentation(DPUpdateKind kind, NSArray<NSString *> *parts, double progress, NSString *detail) {
    NSString *name = parts.count ? DPNames(parts) : @"Dia";
    switch (kind) {
        case DPUpdateDownloading:
            return @{ @"windowTitle" : [@"Updating " stringByAppendingString:name], @"stepTitle" : progress >= 1 ? @"Extracting update…" : @"Downloading update…",
                      @"statusLine" : progress >= 1 ? @"" : detail ?: @"", @"buttonTitle" : @"Cancel", @"buttonEnabled" : @(progress < 1), @"fraction" : @(progress) };
        case DPUpdateReady:
            return @{ @"windowTitle" : [@"Updating " stringByAppendingString:name], @"stepTitle" : @"Ready to Install", @"statusLine" : @"",
                      @"buttonTitle" : @"Install and Relaunch", @"buttonEnabled" : @YES, @"fraction" : @1 };
        case DPUpdateInstalling:
            return @{ @"windowTitle" : [@"Updating " stringByAppendingString:name], @"stepTitle" : @"Installing update…", @"statusLine" : @"",
                      @"buttonEnabled" : @NO, @"fraction" : @(-1) };
        default:
            return @{ @"windowTitle" : @"Software Update", @"stepTitle" : @"Checking for updates…", @"statusLine" : @"", @"buttonTitle" : @"Cancel",
                      @"buttonEnabled" : @YES, @"fraction" : @(-1) };
    }
}

NSString *DPUpdateOfferHeadline(NSArray<NSString *> *parts) {
    return parts.count > 1 ? [NSString stringWithFormat:@"New versions of %@ are available!", DPNames(parts)]
                           : [NSString stringWithFormat:@"A new version of %@ is available!", DPNames(parts)];
}

NSString *DPUpdateOfferBody(NSArray<NSString *> *parts) {
    NSMutableArray *offered = [NSMutableArray new], *have = [NSMutableArray new];
    for (NSString *part in parts) {
        [offered addObject:DPUpdateVersionText(part)];
        NSString *installed = DPInstalledText(part);
        if (installed) [have addObject:installed];
    }
    BOOL many = parts.count > 1;
    NSString *now = [NSString stringWithFormat:@"%@ %@ now available", [offered componentsJoinedByString:@" and "], many ? @"are" : @"is"];
    NSString *you = have.count == parts.count ? [NSString stringWithFormat:@"—you have %@", [have componentsJoinedByString:@" and "]] : @"";
    return [NSString stringWithFormat:@"%@%@. Would you like to download %@ now?", now, you, many ? @"them" : @"it"];
}

// MARK: Release notes

static NSFont *DPNotesFont(CGFloat size, BOOL bold, BOOL italic, BOOL mono) {
    NSFont *font = mono ? [NSFont monospacedSystemFontOfSize:size * 0.85 weight:NSFontWeightRegular] : [NSFont systemFontOfSize:size weight:bold ? NSFontWeightBold : NSFontWeightRegular];
    if (bold && mono) font = [NSFont monospacedSystemFontOfSize:size * 0.85 weight:NSFontWeightBold];
    if (italic) font = [NSFontManager.sharedFontManager convertFont:font toHaveTrait:NSFontItalicTrait];
    return font;
}

static NSAttributedString *DPInline(NSString *text, CGFloat size, BOOL bold, NSParagraphStyle *style);

// A hard line break (U+2028) next to a closing ** stops the Markdown parser reading the bold, so each side is parsed alone.
static NSAttributedString *DPInlineWithBreaks(NSString *text, CGFloat size, BOOL bold, NSParagraphStyle *style) {
    NSMutableAttributedString *result = [NSMutableAttributedString new];
    NSArray<NSString *> *segments = [text componentsSeparatedByString:@"\u2028"];
    for (NSUInteger i = 0; i < segments.count; i++) {
        if (segments[i].length) [result appendAttributedString:DPInline(segments[i], size, bold, style)];
        if (i + 1 < segments.count)
            [result appendAttributedString:[[NSAttributedString alloc] initWithString:@"\u2028" attributes:@{ NSFontAttributeName : DPNotesFont(size, bold, NO, NO), NSParagraphStyleAttributeName : style }]];
    }
    return result;
}

static NSAttributedString *DPInline(NSString *text, CGFloat size, BOOL bold, NSParagraphStyle *style) {
    NSAttributedStringMarkdownParsingOptions *options = [NSAttributedStringMarkdownParsingOptions new];
    options.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxInlineOnlyPreservingWhitespace;
    NSAttributedString *parsed = [[NSAttributedString alloc] initWithMarkdownString:text options:options baseURL:nil error:NULL] ?: [[NSAttributedString alloc] initWithString:text];
    NSMutableAttributedString *result = [parsed mutableCopy];
    [parsed enumerateAttributesInRange:NSMakeRange(0, parsed.length) options:0 usingBlock:^(NSDictionary *attributes, NSRange range, BOOL *stop) {
        NSInlinePresentationIntent intent = [attributes[NSInlinePresentationIntentAttributeName] unsignedIntegerValue];
        BOOL strong = bold || (intent & NSInlinePresentationIntentStronglyEmphasized), emphasized = intent & NSInlinePresentationIntentEmphasized,
             code = intent & NSInlinePresentationIntentCode;
        [result addAttribute:NSFontAttributeName value:DPNotesFont(size, strong, emphasized, code) range:range];
        [result addAttribute:NSForegroundColorAttributeName value:NSColor.textColor range:range];
        [result addAttribute:NSParagraphStyleAttributeName value:style range:range];
    }];
    return result;
}

// Lines of one paragraph join with a space; a trailing backslash or two spaces is GitHub's hard line break.
static NSString *DPJoinLines(NSArray<NSString *> *lines) {
    NSMutableString *joined = [NSMutableString new];
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *line = lines[i];
        BOOL hard = [line hasSuffix:@"\\"];
        if (hard) line = [line substringToIndex:line.length - 1];
        [joined appendString:[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]];
        if (i + 1 < lines.count) [joined appendString:hard ? @"\u2028" : @" "];
    }
    return joined;
}

NSAttributedString *DPReleaseNotesText(NSString *markdown) {
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    NSMutableArray<NSString *> *paragraph = [NSMutableArray new];
    __block BOOL first = YES;
    void (^append)(NSAttributedString *) = ^(NSAttributedString *block) {
        if (!first) [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]];
        first = NO;
        [out appendAttributedString:block];
    };
    NSParagraphStyle *(^style)(CGFloat, CGFloat) = ^NSParagraphStyle *(CGFloat firstIndent, CGFloat headIndent) {
        NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
        style.paragraphSpacing = 13;
        style.firstLineHeadIndent = firstIndent;
        style.headIndent = headIndent;
        style.tabStops = @[ [[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:headIndent options:@{}] ];
        return style;
    };
    void (^flush)(void) = ^{
        if (paragraph.count) append(DPInlineWithBreaks(DPJoinLines(paragraph), 13, NO, style(0, 0)));
        [paragraph removeAllObjects];
    };
    NSString *lastBullet = nil;
    NSInteger lastDepth = 0;
    for (NSString *line in [markdown componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!trimmed.length) {
            flush();
            lastBullet = nil;
        } else if ([trimmed hasPrefix:@"#"]) {
            flush();
            lastBullet = nil;
            NSUInteger level = 0;
            while (level < trimmed.length && [trimmed characterAtIndex:level] == '#') level++;
            NSString *text = [[trimmed substringFromIndex:level] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            append(DPInline(text, level <= 1 ? 26 : level == 2 ? 19.5 : 15, YES, style(0, 0)));
        } else if ([trimmed hasPrefix:@"- "] || [trimmed hasPrefix:@"* "]) {
            flush();
            NSUInteger spaces = 0;
            while (spaces < line.length && [line characterAtIndex:spaces] == ' ') spaces++;
            lastDepth = spaces / 2;
            lastBullet = [trimmed substringFromIndex:2];
            if ([lastBullet hasSuffix:@"\\"]) lastBullet = [[lastBullet substringToIndex:lastBullet.length - 1] stringByAppendingString:@"\u2028"];
            // Replaced below by the item's full text once continuation lines are in; appended at the next block.
            NSString *bullet = lastDepth == 0 ? @"•" : @"◦";
            CGFloat indent = 28 + lastDepth * 40;
            NSMutableAttributedString *item = [[NSMutableAttributedString alloc] initWithString:[bullet stringByAppendingString:@"\t"]
                attributes:@{ NSFontAttributeName : DPNotesFont(17, NO, NO, NO), NSForegroundColorAttributeName : NSColor.textColor, NSParagraphStyleAttributeName : style(indent, indent + 18) }];
            [item appendAttributedString:DPInlineWithBreaks(lastBullet, 13, NO, style(indent, indent + 18))];
            append(item);
        } else if (lastBullet && !paragraph.count && [line hasPrefix:@"  "]) {
            // A wrapped continuation line of the previous list item.
            NSUInteger length = out.length;
            CGFloat indent = 28 + lastDepth * 40;
            // After a hard break the next line starts fresh; otherwise it follows with a space.
            BOOL broke = [out.string hasSuffix:@"\u2028"];
            if (!broke) [out appendAttributedString:[[NSAttributedString alloc] initWithString:@" "]];
            NSString *continued = [trimmed hasSuffix:@"\\"] ? [[trimmed substringToIndex:trimmed.length - 1] stringByAppendingString:@"\u2028"] : trimmed;
            [out appendAttributedString:DPInlineWithBreaks(continued, 13, NO, style(indent, indent + 18))];
            (void)length;
        } else {
            lastBullet = nil;
            [paragraph addObject:[line hasSuffix:@"  "] ? [trimmed stringByAppendingString:@"\\"] : trimmed];
        }
    }
    flush();
    if (!out.length) return DPInline(@"No release notes.", 13, NO, style(0, 0));
    return out;
}

// MARK: Views

// Sparkle's status window, 400 × 114: the icon at (20, 4), the title at x 92 and 14 from the top, a 20 pt bar 8 below it,
// then a 28 pt row with the status line and the one button 20 from the right edge.
@interface DPStatusView : NSView
@property (nonatomic, readonly) NSTextField *stepTitle, *statusLine;
@property (nonatomic, readonly) NSProgressIndicator *bar;
@property (nonatomic, readonly) NSButton *button;
- (instancetype)initWithIcon:(NSView *)icon;
@end

@implementation DPStatusView
- (BOOL)isFlipped { return YES; }

- (instancetype)initWithIcon:(NSView *)icon {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 400, 114)])) return nil;
    icon.translatesAutoresizingMaskIntoConstraints = YES;
    icon.frame = NSMakeRect(20, 4, 64, 64);
    _stepTitle = [NSTextField labelWithString:@""];
    _stepTitle.font = [NSFont boldSystemFontOfSize:13];
    _stepTitle.frame = NSMakeRect(92, 14, 288, 16);
    _bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(92, 38, 288, 20)];
    _bar.style = NSProgressIndicatorStyleBar;
    _bar.minValue = 0;
    _bar.maxValue = 1;
    _statusLine = [NSTextField labelWithString:@""];
    _statusLine.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
    _statusLine.frame = NSMakeRect(92, 72, 200, 16);
    _button = [NSButton buttonWithTitle:@"Cancel" target:nil action:nil];
    _button.controlSize = NSControlSizeLarge;
    for (NSView *view in @[ icon, _stepTitle, _bar, _statusLine, _button ]) [self addSubview:view];
    return self;
}

- (void)apply:(NSDictionary *)presentation {
    _stepTitle.stringValue = presentation[@"stepTitle"];
    _statusLine.stringValue = presentation[@"statusLine"];
    double fraction = [presentation[@"fraction"] doubleValue];
    if (fraction < 0) {
        _bar.indeterminate = YES;
        [_bar startAnimation:nil];
    } else {
        [_bar stopAnimation:nil];
        _bar.indeterminate = NO;
        _bar.doubleValue = fraction;
    }
    NSString *title = presentation[@"buttonTitle"];
    _button.hidden = !title;
    if (title) {
        _button.title = title;
        [_button sizeToFit];
        CGFloat width = MAX(NSWidth(_button.frame) + 8, [title isEqual:@"Cancel"] ? 76 : 0);
        _button.frame = NSMakeRect(380 - width, 66, width, 28);
        _button.enabled = [presentation[@"buttonEnabled"] boolValue];
    }
}
@end

static NSView *DPUpdateIcon(NSArray<NSString *> *parts) {
    if (parts.count == 1 && [parts[0] isEqual:DPTweaks]) {
        NSView *tile = DPIconTileOfSize(@"wand.and.stars", NSColor.systemBlueColor, 64);
        tile.translatesAutoresizingMaskIntoConstraints = YES;
        return tile;
    }
    NSImage *icon = [NSWorkspace.sharedWorkspace iconForFile:NSBundle.mainBundle.bundlePath];
    icon.size = NSMakeSize(64, 64);
    NSImageView *view = [NSImageView imageViewWithImage:icon];
    view.translatesAutoresizingMaskIntoConstraints = YES;
    return view;
}

// MARK: Controller

@implementation DPUpdateWindow {
    NSWindow *_window;
    DPStatusView *_status;
    NSString *_flow;  // checking, offer, getting or installing
    NSArray<NSString *> *_offered;
    NSTextView *_notesView;
    NSArray<NSDictionary *> *_releases;
    BOOL _releasesFailed, _fetching;
}

+ (instancetype)shared {
    static DPUpdateWindow *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [DPUpdateWindow new]; });
    return shared;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updatesChanged) name:DPUpdatesDidChangeNotification object:nil];
    return self;
}

- (NSWindow *)window { return _window; }

- (void)present:(NSAlert *)alert {
    if (_alertPresenter) return _alertPresenter(alert);
    [NSApp activateIgnoringOtherApps:YES];
    [alert runModal];
}

- (void)closeWindow {
    [_window orderOut:nil];
    _window = nil;
    _status = nil;
    _notesView = nil;
}

- (void)alert:(NSString *)title text:(NSString *)text style:(NSAlertStyle)style {
    [self closeWindow];
    _flow = nil;
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = style;
    alert.messageText = title;
    alert.informativeText = text;
    // After this pass, so the alert doesn't run inside a notification.
    dispatch_async(dispatch_get_main_queue(), ^{ [self present:alert]; });
}

// MARK: Flows

- (void)checkManually {
    DPUpdateState *state = DPUpdateStateNow(YES);
    if (state.kind == DPUpdateReady) return [self install:state.parts];
    if (state.kind == DPUpdateDownloading || state.kind == DPUpdateInstalling) {
        _offered = state.parts;
        _flow = state.kind == DPUpdateInstalling ? @"installing" : @"getting";
        return [self showStatusActivating:YES];
    }
    if (state.kind == DPUpdateAvailable) return [self showOffer:state.parts activate:YES];
    _flow = @"checking";
    [self showStatusActivating:YES];
    [DPUpdates.shared checkNow:^{ [self checkFinished]; }];
}

- (void)checkFinished {
    if (![_flow isEqual:@"checking"]) return;
    DPUpdates *updates = DPUpdates.shared;
    DPUpdateState *state = DPUpdateStateNow(YES);
    if (state.kind == DPUpdateReady) {
        _offered = state.parts;
        _flow = @"getting";
        return [self render];
    }
    if (state.kind == DPUpdateAvailable) return [self showOffer:state.parts activate:YES];
    if (!updates.found || updates.checkProblem) return [self alert:@"Update Error!" text:updates.checkProblem ?: @"Couldn’t check for updates." style:NSAlertStyleWarning];
    NSMutableArray *have = [NSMutableArray new];
    for (NSString *part in DPAllParts()) {
        NSString *installed = DPInstalledText(part);
        if (installed) [have addObject:[NSString stringWithFormat:@"%@ %@", DPPartName(part), installed]];
    }
    NSString *text = have.count ? [NSString stringWithFormat:@"%@ %@ currently the newest version%@ available.", [have componentsJoinedByString:@" and "],
                                   have.count > 1 ? @"are" : @"is", have.count > 1 ? @"s" : @""] : @"Dia and DiaTweaks are up to date.";
    [self alert:@"You’re up to date!" text:text style:NSAlertStyleInformational];
}

- (void)announce:(NSArray<NSString *> *)parts {
    if (_window.visible || !parts.count) return;
    [self showOffer:parts activate:NO];
}

- (void)install:(NSArray<NSString *> *)parts {
    _offered = parts;
    _flow = @"installing";
    [DPUpdates.shared installAndRelaunch:parts];
    if (!DPUpdates.shared.installing) {
        // Nothing handed off (a pretended update, or the launch failed): leave the window out of it.
        _flow = nil;
        [self closeWindow];
        return;
    }
    [self showStatusActivating:YES];
}

- (void)installUpdate:(id)sender {
    DPUpdates *updates = DPUpdates.shared;
    _flow = @"getting";
    for (NSString *part in _offered)
        if (![updates staged:part] && ![updates downloading:part]) [updates download:part then:nil];
    [self showStatusActivating:YES];
}

- (void)skipVersion:(id)sender {
    for (NSString *part in _offered) [DPUpdates.shared skip:part];
    _flow = nil;
    [self closeWindow];
}

- (void)remindLater:(id)sender {
    _flow = nil;
    [self closeWindow];
}

- (void)autoChanged:(NSButton *)sender {
    for (NSString *part in _offered) DPSetAutoLevel(part, sender.state == NSControlStateValueOn ? DPAutoInstall : DPAutoNotify);
}

- (void)statusButton:(id)sender {
    DPUpdateState *state = DPUpdateStateNow(YES);
    if (state.kind == DPUpdateReady) return [self install:state.parts];
    for (NSString *part in _offered) [DPUpdates.shared cancelDownload:part];
    _flow = nil;
    [self closeWindow];
}

- (void)updatesChanged {
    if (_status) [self render];
}

// MARK: Status window

- (void)showStatusActivating:(BOOL)activate {
    if (!_status) {
        [self closeWindow];
        _status = [[DPStatusView alloc] initWithIcon:DPUpdateIcon(_offered ?: @[ DPDia ])];
        _status.button.target = self;
        _status.button.action = @selector(statusButton:);
        // Titled and nothing else, so there is no close button, as in Sparkle's.
        _window = [[NSWindow alloc] initWithContentRect:_status.bounds styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        _window.releasedWhenClosed = NO;
        _window.contentView = _status;
        [_window center];
    }
    [self render];
    if (activate) {
        [NSApp activateIgnoringOtherApps:YES];
        [_window makeKeyAndOrderFront:nil];
    } else [_window orderFrontRegardless];
}

- (void)render {
    DPUpdates *updates = DPUpdates.shared;
    DPUpdateKind kind = DPUpdateChecking;
    double progress = -1;
    NSString *detail = nil;
    if ([_flow isEqual:@"installing"]) kind = DPUpdateInstalling;
    else if ([_flow isEqual:@"getting"]) {
        DPUpdateState *state = DPUpdateStateNow(YES);
        NSString *failure = nil;
        BOOL failed = NO;
        for (NSString *part in _offered)
            if ([updates failed:part]) { failed = YES; failure = failure ?: [updates failure:part]; }
        BOOL allStaged = YES;
        for (NSString *part in _offered) allStaged &= [updates staged:part];
        if (state.kind != DPUpdateDownloading && failed) {
            return [self alert:@"Update Error!" text:failure.length ? failure : [NSString stringWithFormat:@"Couldn’t download %@.", DPNames(_offered)] style:NSAlertStyleWarning];
        }
        if (state.kind == DPUpdateDownloading) {
            kind = DPUpdateDownloading;
            progress = state.progress;
            NSDictionary *run = [updates run:state.parts.firstObject];
            detail = run[@"detail"];
            // diapatch's own steps after the download are "Extracting update…" here. Checking comes before it, so Cancel stays on.
            for (NSString *step in @[ @"Verifying", @"Building", @"Signing" ])
                if ([run[@"doing"] hasPrefix:step]) progress = 1;
        } else if (allStaged) kind = DPUpdateReady;
        else return;
    }
    [_status apply:DPUpdateStatusPresentation(kind, _offered, progress, detail)];
    _window.title = DPUpdateStatusPresentation(kind, _offered, progress, detail)[@"windowTitle"];
}

// MARK: Offer window

// "v1.2.4.4" and the older "v1.2.0-taj.1" both read as their numbers.
static NSArray<NSNumber *> *DPTagNumbers(NSString *tag) {
    NSMutableArray *numbers = [NSMutableArray new];
    NSScanner *scanner = [NSScanner scannerWithString:tag ?: @""];
    scanner.charactersToBeSkipped = nil;
    while (!scanner.atEnd) {
        NSInteger value;
        if ([scanner scanInteger:&value]) [numbers addObject:@(value)];
        else scanner.scanLocation++;
    }
    return numbers;
}

static NSComparisonResult DPCompareTags(NSString *a, NSString *b) {
    NSArray *x = DPTagNumbers(a), *y = DPTagNumbers(b);
    for (NSUInteger i = 0; i < MAX(x.count, y.count); i++) {
        NSInteger left = i < x.count ? [x[i] integerValue] : 0, right = i < y.count ? [y[i] integerValue] : 0;
        if (left != right) return left < right ? NSOrderedAscending : NSOrderedDescending;
    }
    return NSOrderedSame;
}

NSArray<NSDictionary *> *DPReleasesBetween(NSArray<NSDictionary *> *releases, NSString *installed, NSString *latest) {
    // A source build reads "v1.2.4.5 + 4 (abc1234)": it isn't any release, so only the one on offer is shown.
    if ([installed containsString:@"+"] || [installed containsString:@"("]) installed = nil;
    NSMutableArray<NSDictionary *> *picked = [NSMutableArray new];
    for (NSDictionary *release in releases) {
        NSString *tag = release[@"tag_name"];
        if (![release isKindOfClass:NSDictionary.class] || ![tag isKindOfClass:NSString.class] || [release[@"draft"] boolValue] || [release[@"prerelease"] boolValue]) continue;
        if (latest && DPCompareTags(tag, latest) == NSOrderedDescending) continue;
        if (installed && DPCompareTags(tag, installed) != NSOrderedDescending) continue;
        [picked addObject:release];
    }
    [picked sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return DPCompareTags(b[@"tag_name"], a[@"tag_name"]); }];
    // Without an installed release (a source build) only the one on offer.
    if (!installed && picked.count > 1) return @[ picked.firstObject ];
    return picked;
}

NSString *DPReleaseNotesMarkdown(NSArray<NSDictionary *> *releases, NSString *pageURL) {
    NSMutableArray<NSString *> *sections = [NSMutableArray new];
    for (NSDictionary *release in releases) {
        NSString *body = [release[@"body"] isKindOfClass:NSString.class] ? [release[@"body"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
        if (!body.length) continue;
        [sections addObject:releases.count > 1 ? [NSString stringWithFormat:@"# %@\n\n%@", release[@"tag_name"], body] : body];
    }
    if (sections.count) return [sections componentsJoinedByString:@"\n\n"];
    return pageURL.length ? [NSString stringWithFormat:@"No release notes.\n\n[Release Notes](%@)", pageURL] : @"No release notes.";
}

// Loading (no answer yet) is blank; the fallback only appears once the fetch has finished empty or failed.
NSString *DPOfferNotesMarkdown(NSArray<NSDictionary *> *releases, BOOL failed, NSString *installed, NSString *latest, NSString *pageURL) {
    if (!releases && !failed) return @"";
    if (!releases) return DPReleaseNotesMarkdown(@[], pageURL);
    return DPReleaseNotesMarkdown(DPReleasesBetween(releases, installed, latest), pageURL);
}

- (void)loadNotesFor:(NSArray<NSString *> *)parts {
    NSMutableArray<NSString *> *sections = [NSMutableArray new];
    for (NSString *part in parts) {
        id url = DPUpdates.shared.found[part][@"releaseNotes"];
        NSString *page = [url isKindOfClass:NSString.class] ? url : nil;
        NSString *markdown;
        if ([part isEqual:DPTweaks]) {
            id latest = DPUpdates.shared.found[part][@"latest"];
            markdown = DPOfferNotesMarkdown(_releases, _releasesFailed, DPInstalledText(part), [latest isKindOfClass:NSString.class] ? latest : nil, page);
        } else {
            // Dia publishes its notes on a web page, not as text.
            markdown = DPReleaseNotesMarkdown(@[], page);
        }
        if (parts.count > 1) markdown = [NSString stringWithFormat:@"# %@\n\n%@", DPUpdateVersionText(part), markdown];
        [sections addObject:markdown];
    }
    [_notesView.textStorage setAttributedString:DPReleaseNotesText([sections componentsJoinedByString:@"\n\n"])];
}

- (void)fetchNotes:(NSArray<NSString *> *)parts {
    if (![parts containsObject:DPTweaks] || _fetching) return;
    if (_releases) {
        // A release published since the list was fetched isn't in it, so fetch again.
        id latest = DPUpdates.shared.found[DPTweaks][@"latest"];
        BOOL listed = ![latest isKindOfClass:NSString.class];
        for (id release in _releases)
            listed |= [release isKindOfClass:NSDictionary.class] && [release[@"tag_name"] isEqual:latest];
        if (listed) return;
        _releases = nil;
    }
    _fetching = YES;
    void (^done)(NSArray<NSDictionary *> *) = ^(NSArray<NSDictionary *> *releases) {
        self->_fetching = NO;
        self->_releases = releases;
        self->_releasesFailed = !releases;
        if (self->_notesView) [self loadNotesFor:self->_offered];
    };
    if (_notesFetcher) _notesFetcher(done);
    else DPFetchReleases(done);
}

// The fork's releases, the repository the update check reads (DIAPATCH_RELEASES points a test elsewhere).
static NSString *DPReleasesRepository(void) {
    const char *override = getenv("DIAPATCH_RELEASES");
    NSString *url = override ? @(override) : @"";
    NSRange range = [url rangeOfString:@"github.com/"];
    if (range.location != NSNotFound) {
        NSArray *parts = [[url substringFromIndex:NSMaxRange(range)] componentsSeparatedByString:@"/"];
        if (parts.count >= 2) return [NSString stringWithFormat:@"%@/%@", parts[0], parts[1]];
    }
    return @"tajshaik24/DiaTweaks";
}

static void DPFetchReleases(void (^done)(NSArray<NSDictionary *> *)) {
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases?per_page=30", DPReleasesRepository()]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:8];
    [request setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ done([json isKindOfClass:NSArray.class] ? json : nil); });
    }] resume];
}

- (void)showOffer:(NSArray<NSString *> *)parts activate:(BOOL)activate {
    [self closeWindow];
    _flow = @"offer";
    _offered = parts;
    NSView *icon = DPUpdateIcon(parts);
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [icon.widthAnchor constraintEqualToConstant:64].active = YES;
    [icon.heightAnchor constraintEqualToConstant:64].active = YES;

    NSTextField *headline = [NSTextField wrappingLabelWithString:DPUpdateOfferHeadline(parts)];
    headline.font = [NSFont boldSystemFontOfSize:13];
    NSTextField *body = [NSTextField wrappingLabelWithString:DPUpdateOfferBody(parts)];
    body.font = [NSFont systemFontOfSize:11];
    NSStackView *texts = [NSStackView stackViewWithViews:@[ headline, body ]];
    texts.orientation = NSUserInterfaceLayoutOrientationVertical;
    texts.alignment = NSLayoutAttributeLeading;
    texts.spacing = 8;
    NSStackView *top = [NSStackView stackViewWithViews:@[ icon, texts ]];
    top.alignment = NSLayoutAttributeTop;
    top.spacing = 8;
    top.edgeInsets = NSEdgeInsetsMake(13, 0, 0, 0);

    NSScrollView *scroll = [NSScrollView new];
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;
    // The notes sit in a bordered, rounded box on the text background, as in Sparkle's web view.
    NSBox *frame = [NSBox new];
    frame.boxType = NSBoxCustom;
    frame.titlePosition = NSNoTitle;
    frame.borderWidth = 1;
    frame.borderColor = NSColor.separatorColor;
    frame.cornerRadius = 5;
    frame.fillColor = NSColor.textBackgroundColor;
    frame.contentViewMargins = NSZeroSize;
    frame.contentView = scroll;
    NSTextView *notes = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 500, 100)];
    notes.editable = NO;
    notes.richText = YES;
    notes.selectable = YES;  // links open in the browser
    notes.drawsBackground = NO;
    notes.textContainerInset = NSMakeSize(8, 8);
    notes.verticallyResizable = YES;
    notes.horizontallyResizable = NO;
    notes.autoresizingMask = NSViewWidthSizable;
    notes.textContainer.widthTracksTextView = YES;
    scroll.documentView = notes;
    _notesView = notes;
    // Fetch first: a stale list is dropped, and the notes stay blank until the new one arrives.
    [self fetchNotes:parts];
    [self loadNotesFor:parts];

    NSButton *automatic = [NSButton checkboxWithTitle:@"Automatically download and install updates in the future" target:self action:@selector(autoChanged:)];
    automatic.controlSize = NSControlSizeSmall;
    automatic.font = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeSmall]];
    BOOL all = YES;
    for (NSString *part in parts) all &= DPAutoLevelOf(part) == DPAutoInstall;
    automatic.state = all ? NSControlStateValueOn : NSControlStateValueOff;

    NSButton *skip = [NSButton buttonWithTitle:@"Skip This Version" target:self action:@selector(skipVersion:)];
    NSButton *later = [NSButton buttonWithTitle:@"Remind Me Later" target:self action:@selector(remindLater:)];
    NSButton *install = [NSButton buttonWithTitle:@"Install Update" target:self action:@selector(installUpdate:)];
    later.keyEquivalent = @"\e";
    install.keyEquivalent = @"\r";
    NSView *spacer = [NSView new];
    [spacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *buttons = [NSStackView stackViewWithViews:@[ skip, spacer, later, install ]];
    buttons.spacing = 12;
    for (NSButton *button in @[ skip, later, install ]) button.controlSize = NSControlSizeLarge;
    // Sparkle gives the two right-hand buttons the same width.
    [later.widthAnchor constraintEqualToAnchor:install.widthAnchor].active = YES;
    [later.widthAnchor constraintGreaterThanOrEqualToConstant:126].active = YES;

    NSStackView *content = [NSStackView stackViewWithViews:@[ top, frame, automatic, buttons ]];
    content.orientation = NSUserInterfaceLayoutOrientationVertical;
    content.alignment = NSLayoutAttributeLeading;
    content.spacing = 12;
    [content setCustomSpacing:8 afterView:automatic];
    content.edgeInsets = NSEdgeInsetsMake(0, 20, 20, 20);
    for (NSView *view in @[ top, frame, buttons ]) [view.widthAnchor constraintEqualToAnchor:content.widthAnchor constant:-40].active = YES;
    [frame setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    [frame setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    [frame.heightAnchor constraintGreaterThanOrEqualToConstant:100].active = YES;
    // Untitled, closable and resizable, 573 × 370 content, no smaller than 462 wide.
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 573, 370)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    _window.releasedWhenClosed = NO;
    _window.titleVisibility = NSWindowTitleHidden;
    _window.titlebarAppearsTransparent = YES;
    _window.title = @"Software Update";
    _window.contentView = content;
    _window.contentMinSize = NSMakeSize(462, 300);
    [_window setContentSize:NSMakeSize(573, 370)];
    [_window center];
    if (activate) {
        [NSApp activateIgnoringOtherApps:YES];
        [_window makeKeyAndOrderFront:nil];
    } else [_window orderFrontRegardless];
}
@end

// MARK: Menu item

static NSMenuItem *DPCheckItem;

static void DPRefreshMenuTitle(void) {
    if (!DPCheckItem) return;
    NSString *title = DPUpdateMenuTitle(DPUpdateStateNow(NO));
    if (![DPCheckItem.title isEqual:title]) DPCheckItem.title = title;
}

void DPInstallUpdateMenuItem(void) {
    NSMenu *menu = NSApp.mainMenu.itemArray.firstObject.submenu;
    for (NSMenuItem *item in menu.itemArray)
        if ([item.title hasPrefix:@"Check for Updates"]) DPCheckItem = item;
    // A ready update installs straight from the menu; anything else opens the window.
    DPOnMenuItem(nil, @"Check for Updates", ^{ [DPUpdateWindow.shared checkManually]; });
    [NSNotificationCenter.defaultCenter addObserverForName:DPUpdatesDidChangeNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *_) { DPRefreshMenuTitle(); }];
    DPRefreshMenuTitle();
}
