#import "Updates/Updates.h"

// The update windows, laid out from Sparkle 2's own: the offer (an untitled, resizable 573 × 370 window with the release
// notes and Skip This Version / Remind Me Later / Install Update), then the status window (400 × 114: a bold step
// title, a bar, a status line and one button). Up to date and errors are alerts that replace the window.
// Every step is drawn from DPUpdates, so the windows, the menu item and Settings never disagree.

typedef NS_ENUM(NSInteger, DPUpdateKind) {
    DPUpdateIdle,
    DPUpdateChecking,
    DPUpdateAvailable,
    DPUpdateDownloading,
    DPUpdateReady,
    DPUpdateInstalling,
};

@interface DPUpdateState : NSObject
@property (nonatomic) DPUpdateKind kind;
@property (nonatomic, copy) NSArray<NSString *> *parts;
@property (nonatomic) double progress;  // -1 when unknown
@end

// What DPUpdates holds now. Skipped versions count as available only when includeSkipped.
DPUpdateState *DPUpdateStateNow(BOOL includeSkipped);
// "Check for Updates…", "Update Available: DiaTweaks v1.2…", "Downloading Update… 42%" or "Restart to Update to v1.2".
NSString *DPUpdateMenuTitle(DPUpdateState *state);
// "DiaTweaks v1.2.4.5" or "Dia 1.59.0 (200)": the version a part is offered at.
NSString *DPUpdateVersionText(NSString *part);

// The status window's words for a state: windowTitle, stepTitle, statusLine, buttonTitle (nil for no button),
// buttonEnabled and fraction (-1 for an indeterminate bar). `step` is diapatch's word for what it's doing, if it says.
NSDictionary *DPUpdateStatusPresentation(DPUpdateKind kind, NSArray<NSString *> *parts, double progress, NSString *detail);
// The offer's headline and body.
NSString *DPUpdateOfferHeadline(NSArray<NSString *> *parts);
NSString *DPUpdateOfferBody(NSArray<NSString *> *parts);
// The release body, GitHub Markdown, drawn like Sparkle's web view draws it: 13 pt text, headings at 2, 1.5 and 1.17 em,
// list items 40 pt in.
NSAttributedString *DPReleaseNotesText(NSString *markdown);

// The releases an update spans, newest first: every one after `installed` up to and including `latest`. Drafts and
// pre-releases are left out. Without an installed release (a source build) it is just `latest`.
NSArray<NSDictionary *> *DPReleasesBetween(NSArray<NSDictionary *> *releases, NSString *installed, NSString *latest);
// The Markdown the offer shows for those releases: each under its version when there is more than one, "No release notes."
// and a "Release Notes" link when none has a body.
NSString *DPReleaseNotesMarkdown(NSArray<NSDictionary *> *releases, NSString *pageURL);
NSString *DPOfferNotesMarkdown(NSArray<NSDictionary *> *releases, BOOL failed, NSString *installed, NSString *latest, NSString *pageURL);

void DPInstallUpdateMenuItem(void);

@interface DPUpdateWindow : NSObject
+ (instancetype)shared;
// Check for Updates…: a ready update installs straight away, anything else opens a window.
- (void)checkManually;
// The automatic check found these: the offer comes up without taking focus.
- (void)announce:(NSArray<NSString *> *)parts;
@property (nonatomic, readonly) NSWindow *window;
// Replaceable so a test never reaches the network: the GitHub releases of the fork (newest first, as the API lists them),
// or nil when the fetch failed.
@property (nonatomic, copy) void (^notesFetcher)(void (^done)(NSArray<NSDictionary *> *releases));
// What the alerts do, replaceable by a test.
@property (nonatomic, copy) void (^alertPresenter)(NSAlert *alert);
@end
