#import <AppKit/AppKit.h>

// The window that follows a run's progress file after Dia has quit, laid out like Sparkle's status window:
// titled "Updating Dia", no close button, 400 × 114 content, the app's icon, a bold step title, a bar and a status
// line. A failure replaces it with an "Update Error!" alert carrying Open Log and OK.
// It belongs to the diapatch process `diapatch window` starts, so it outlives Dia, and it never writes to the run.
// With failuresOnly it stays hidden unless the run fails or stalls. run is the run it follows; nil follows progress.json.
int RunProgressWindow(NSString *home, NSString *app, NSString *run, BOOL failuresOnly, BOOL (^diaRunning)(void));

// The pieces of the status window, so a test can lay out the same views.
@interface RunStatusView : NSView
- (instancetype)initWithIcon:(NSImage *)icon;
@property(nonatomic, readonly) NSTextField *stepTitle, *statusLine;
@property(nonatomic, readonly) NSProgressIndicator *bar;
@property(nonatomic, readonly) NSButton *button;
@end
