#import "StdPatch/StdPatch.h"

void DPInstallUpdates(void);
void DPRunCLI(NSArray<NSString *> *args, void (^completion)(NSString *output));
void DPRunCLIReporting(NSArray<NSString *> *args, void (^completion)(NSString *output, NSString *reason));
// started gets the running task, so a caller can stop it.
void DPRunCLITracked(NSArray<NSString *> *args, void (^started)(NSTask *task), void (^completion)(NSString *output, NSString *reason));
void DPHandOffAndQuit(NSArray<NSString *> *args);

extern NSString *const DPDia, *const DPTweaks;
NSString *DPPartName(NSString *part);
NSString *DPCapitalized(NSString *text);

typedef NS_ENUM(NSInteger, DPAutoLevel) { DPAutoOff, DPAutoNotify, DPAutoDownload, DPAutoInstall };
DPAutoLevel DPAutoLevelOf(NSString *part);
void DPSetAutoLevel(NSString *part, DPAutoLevel level);
BOOL DPIsLocalBuild(NSString *part);

extern NSNotificationName const DPUpdatesDidChangeNotification;

@interface DPUpdates : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly) NSDictionary *found;
@property (nonatomic, readonly) BOOL checking;
@property (nonatomic, readonly) NSString *checkProblem;
- (void)check:(void (^)(void))done;
// A check someone asked for: asks GitHub and Dia's feed again rather than reusing the last few minutes' answer.
- (void)checkNow:(void (^)(void))done;
// For launch and Home: nothing while paused or in Safe Mode, and at most one check a minute.
- (void)checkAutomatically:(void (^)(void))done;
- (BOOL)available:(NSString *)part;
- (BOOL)staged:(NSString *)part;
- (BOOL)downloading:(NSString *)part;
- (BOOL)failed:(NSString *)part;
- (NSString *)failure:(NSString *)part;
- (double)progress:(NSString *)part;
// What diapatch reports for this part's download, from DiaPatches/progress.json: @"doing" (the step in plain words),
// @"detail" ("12.3 MB of 48.0 MB" or "Step 2 of 5") and @"fraction" (-1 when unknown). nil when nothing is running.
- (NSDictionary *)run:(NSString *)part;
- (void)download:(NSString *)part then:(void (^)(void))done;
- (void)installAndRelaunch:(NSArray<NSString *> *)parts;
// Stops this part's download without reporting a failure.
- (void)cancelDownload:(NSString *)part;
// True from the moment an install is handed to diapatch until Dia quits.
@property (nonatomic, readonly) BOOL installing;
// "Skip This Version": the version found now isn't offered again by an automatic check, only by a manual one.
- (BOOL)skipped:(NSString *)part;
- (void)skip:(NSString *)part;

- (void)pretend:(NSString *)part;
- (void)stopPretending;
// The next pretend download fails partway, and installing a pretended update shows the progress window with a failure.
@property (nonatomic) BOOL pretendFailure;
@end
