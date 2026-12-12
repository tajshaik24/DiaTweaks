#import <Foundation/Foundation.h>

// What a diapatch run is doing, as a small JSON file other programs read: Settings' Software Update page, the progress
// window, `diatweaks update` and install.sh. One file per DiaPatches folder, replaced by each run:
//
//   {"version":1, "run":"<uuid>", "command":"apply", "title":"Updating Dia", "pid":123, "started":<unix>, "updated":<unix>,
//    "steps":[{"id":"download","title":"Download","doing":"Downloading","state":"pending|active|done|failed"}, ...],
//    "step":"download", "fraction":0.4 (-1 when unknown), "bytesDone":123, "bytesTotal":456,
//    "state":"running|done|failed", "result":"…", "error":"…"}
//
// Every write goes to a temporary file that is renamed over progress.json, so a reader never sees half a file.

extern NSString *const kProgressFile;

@interface RunProgress : NSObject
// steps: @[ @[ id, title, doing ], … ]
- (instancetype)initWithPath:(NSString *)path command:(NSString *)command title:(NSString *)title steps:(NSArray<NSArray<NSString *> *> *)steps;
@property(nonatomic, readonly) NSString *runID;
@property(nonatomic, readonly) NSDictionary *snapshot;
// Prints a line for each step and for every tenth of a download.
@property(nonatomic, copy) void (^echo)(NSString *line);
// Starts the run with its first step active.
- (void)begin;
// Makes this step active and marks the steps before it done. A step this run doesn't have is ignored.
- (void)step:(NSString *)identifier;
// Only counts while this step is the active one. total <= 0 means the size is unknown.
- (void)fraction:(long long)done of:(long long)total step:(NSString *)identifier;
// Shows the run is still alive during a wait.
- (void)touch;
- (void)finish:(NSString *)result;
- (void)fail:(NSString *)error;
@property(nonatomic, readonly) BOOL running;

+ (NSDictionary *)read:(NSString *)path;
// nil while the run looks alive, otherwise why it stopped: its process is gone, or it hasn't reported for too long.
+ (NSString *)stalled:(NSDictionary *)progress now:(NSDate *)now;
+ (NSString *)bytes:(long long)count;
+ (NSDictionary *)presentation:(NSDictionary *)progress now:(NSDate *)now;
+ (NSDictionary *)activeStep:(NSDictionary *)progress;
@end

extern const NSTimeInterval kProgressStall;

// The message with a capital first letter, unless it starts with a word such as macOS or a command name.
NSString *RunCapitalized(NSString *text);
