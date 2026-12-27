#import "Updates/Updates.h"
#import "SafeMode/SafeMode.h"
#import "Updates/UpdateWindow.h"
#include <sys/stat.h>
#include <sys/xattr.h>

NSString *const DPDia = @"dia", *const DPTweaks = @"tweaks";
NSNotificationName const DPUpdatesDidChangeNotification = @"DPUpdatesDidChange";

NSString *DPPartName(NSString *part) { return [part isEqual:DPDia] ? @"Dia" : @"DiaTweaks"; }

// Messages from diapatch start in lowercase; an alert or status line starts with a capital.
// Leaves words such as macOS and iCloud, and command names, as they are.
NSString *DPCapitalized(NSString *text) {
    if (!text.length) return text;
    NSRange word = [text rangeOfCharacterFromSet:[NSCharacterSet.letterCharacterSet invertedSet]];
    NSString *first = [text substringToIndex:word.location == NSNotFound ? text.length : word.location];
    if (!first.length || ![first isEqualToString:first.lowercaseString]) return text;
    if ([@[ @"diapatch", @"diatweaks", @"xattr", @"curl", @"codesign", @"git", @"ditto" ] containsObject:first]) return text;
    return [[text substringToIndex:1].uppercaseString stringByAppendingString:[text substringFromIndex:1]];
}

static NSArray<NSString *> *DPParts(void) {
    static NSArray<NSString *> *parts;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ parts = @[ DPDia, DPTweaks ]; });
    return parts;
}

static NSString *DPSupport(NSString *name) {
    return [DPAppSupport(@"DiaPatches") stringByAppendingPathComponent:name];
}

static NSTask *DPCLITask(NSArray<NSString *> *args) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:DPSupport(@"bin/diapatch")];
    task.arguments = args;
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    return task;
}

static BOOL DPLaunchCLIWithEnvironment(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *environment, void (^ended)(void)) {
    NSTask *task = DPCLITask(args);
    if (environment) {
        NSMutableDictionary *merged = [NSProcessInfo.processInfo.environment mutableCopy];
        [merged addEntriesFromDictionary:environment];
        task.environment = merged;
    }
    if (ended) task.terminationHandler = ^(NSTask *_) { dispatch_async(dispatch_get_main_queue(), ended); };
    task.standardOutput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    return [task launchAndReturnError:nil];
}

static BOOL DPLaunchCLI(NSArray<NSString *> *args, void (^ended)(void)) { return DPLaunchCLIWithEnvironment(args, nil, ended); }

static NSString *DPBytes(double count) {
    if (count < 1e6) return [NSString stringWithFormat:@"%.0f KB", count / 1e3];
    if (count < 1e9) return [NSString stringWithFormat:@"%.1f MB", count / 1e6];
    return [NSString stringWithFormat:@"%.2f GB", count / 1e9];
}

static NSDictionary *DPUpdateEntry(NSDictionary *found, NSString *part) {
    id entry = found[part];
    return [entry isKindOfClass:NSDictionary.class] ? entry : nil;
}

BOOL DPIsLocalBuild(NSString *part) {
    static BOOL local;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ local = ![[NSDictionary dictionaryWithContentsOfFile:DPSupport(@"release.plist")][@"tag"] isKindOfClass:NSString.class]; });
    return local && [part isEqual:DPTweaks];
}

static NSString *DPAutoKey(NSString *part) { return [part isEqual:DPDia] ? @"autoUpdateDia" : @"autoUpdateTweaks"; }

DPAutoLevel DPAutoLevelOf(NSString *part) {
    id level = [DPSettingsDefaults() objectForKey:DPAutoKey(part)];
    return level ? MIN(MAX([level integerValue], DPAutoOff), DPAutoInstall) : DPAutoInstall;
}

void DPSetAutoLevel(NSString *part, DPAutoLevel level) { [DPSettingsDefaults() setInteger:level forKey:DPAutoKey(part)]; }

static NSString *DPReasonIn(NSData *data) {
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSString *line = [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsSeparatedByString:@"\n"].lastObject;
    if ([line hasPrefix:@"diapatch: "]) line = [line substringFromIndex:10];
    return line.length ? line : nil;
}

static BOOL DPHandedOff;

// The download itself is curl, a child of diapatch.
static void DPStopDownload(NSTask *task) {
    NSTask *children = [NSTask new];
    children.executableURL = [NSURL fileURLWithPath:@"/usr/bin/pkill"];
    children.arguments = @[ @"-TERM", @"-P", @(task.processIdentifier).stringValue ];
    if ([children launchAndReturnError:nil]) {
        // pkill finds curl through diapatch, so it has to finish first. No run loop: this also runs as Dia quits.
        NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:2];
        while (children.running && limit.timeIntervalSinceNow > 0) usleep(5000);
    }
    [task terminate];
}

void DPRunCLIReporting(NSArray<NSString *> *args, void (^completion)(NSString *output, NSString *reason)) {
    DPRunCLITracked(args, nil, completion);
}

void DPRunCLITracked(NSArray<NSString *> *args, void (^started)(NSTask *task), void (^completion)(NSString *output, NSString *reason)) {
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    dispatch_async(queue, ^{
        NSTask *task = DPCLITask(args);
        NSPipe *pipe = [NSPipe pipe], *errors = [NSPipe pipe];
        task.standardOutput = pipe;
        task.standardError = errors;
        NSString *output = nil, *reason = nil;
        NSError *launchError = nil;
        if ([task launchAndReturnError:&launchError]) {
            if (started) dispatch_async(dispatch_get_main_queue(), ^{ started(task); });
            // Drain stderr concurrently so verbose child output can't fill the pipe buffer and deadlock stdout.
            __block NSData *errData = nil;
            dispatch_group_t group = dispatch_group_create();
            dispatch_group_async(group, queue, ^{ errData = [errors.fileHandleForReading readDataToEndOfFile]; });
            NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
            dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
            [task waitUntilExit];
            if (task.terminationStatus == 0) output = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            else reason = DPReasonIn(errData);
        } else {
            reason = launchError.localizedDescription;
        }
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(output, reason); });
    });
}

void DPRunCLI(NSArray<NSString *> *args, void (^completion)(NSString *output)) {
    DPRunCLIReporting(args, ^(NSString *output, NSString *reason) { if (completion) completion(output); });
}

@interface DPUpdates (QuitCancelled)
- (void)quitCancelled;
@end

// diapatch waits a minute for Dia to quit and then installs nothing. Dia can cancel its quit (a page's "Leave site?"
// prompt), so if Dia is still here a little after that, the handoff is over and the buttons have to work again.
static NSTimeInterval DPQuitGiveUp = 65;
static NSUInteger DPHandOffs;

void DPHandOffAndQuit(NSArray<NSString *> *args) {
    if (DPHandedOff) return;
    NSUInteger handOff = DPHandOffs + 1;
    void (^cancelled)(void) = ^{
        if (handOff != DPHandOffs || !DPHandedOff) return;
        DPHandedOff = NO;
        [DPUpdates.shared quitCancelled];
    };
    // The helper outlives a Dia that quits, so if it ends first, Dia cancelled the quit and may try again.
    if (!DPLaunchCLI([args arrayByAddingObjectsFromArray:@[@"--wait", @(getpid()).stringValue, @"--relaunch"]], cancelled)) return;
    DPHandedOff = YES;
    DPHandOffs = handOff;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(DPQuitGiveUp * NSEC_PER_SEC)), dispatch_get_main_queue(), cancelled);
    [NSApp terminate:nil];
}

@implementation DPUpdates {
    BOOL _pretendFailure, _installing;
    NSMutableDictionary<NSString *, NSTask *> *_tasks;
    NSMutableSet<NSString *> *_cancelled;
    NSMutableDictionary<NSString *, NSMutableArray *> *_whenDownloaded;
    // Downloads asked for while a cancelled one was still ending; they start once it has.
    NSMutableDictionary<NSString *, NSMutableArray *> *_afterCancel;
    NSMutableArray *_checked, *_recheck;
    BOOL _freshNext;
    NSMutableDictionary<NSString *, NSString *> *_failed;
    NSString *_unpatchable;
    NSTimer *_progress;
    NSDictionary *_found;
    NSMutableDictionary<NSString *, id> *_pretend;
    CFTimeInterval _lastAutoCheck;
}

+ (instancetype)shared {
    static DPUpdates *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [DPUpdates new]; });
    return shared;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _whenDownloaded = [NSMutableDictionary new];
    _afterCancel = [NSMutableDictionary new];
    _checked = [NSMutableArray new];
    _recheck = [NSMutableArray new];
    _failed = [NSMutableDictionary new];
    _pretend = [NSMutableDictionary new];
    _tasks = [NSMutableDictionary new];
    _cancelled = [NSMutableSet new];
    return self;
}

- (void)changed { [NSNotificationCenter.defaultCenter postNotificationName:DPUpdatesDidChangeNotification object:self]; }

- (void)check:(void (^)(void))done {
    if (done) [_checked addObject:[done copy]];
    if (_checking) return;
    _checking = YES;
    [self changed];
    NSArray *command = _freshNext ? @[@"check", @"--json", @"--fresh"] : @[@"check", @"--json"];
    _freshNext = NO;
    DPRunCLI(command, ^(NSString *output) {
        NSData *json = [output dataUsingEncoding:NSUTF8StringEncoding];
        id raw = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
        NSMutableDictionary *parsed = nil;
        if ([raw isKindOfClass:NSDictionary.class]) {
            parsed = [NSMutableDictionary new];
            for (NSString *part in DPParts()) {
                NSDictionary *entry = DPUpdateEntry(raw, part);
                if (entry) parsed[part] = entry;
            }
        }
        self->_found = parsed;
        for (NSString *part in DPParts())
            if ([self staged:part]) [self->_failed removeObjectForKey:part];
        NSString *unpatchable = DPUpdateEntry(self->_found, DPDia)[@"unpatchable"];
        if ([unpatchable isKindOfClass:NSString.class]) {
            if (!self->_failed[DPDia] && !self->_whenDownloaded[DPDia]) self->_failed[DPDia] = self->_unpatchable = unpatchable;
        } else if (self->_unpatchable && [self->_failed[DPDia] isEqualToString:self->_unpatchable]) {
            [self->_failed removeObjectForKey:DPDia];
            self->_unpatchable = nil;
        }
        self->_checking = NO;
        NSArray *waiting = [self->_checked copy];
        [self->_checked removeAllObjects];
        NSArray *recheck = self->_recheck.count ? [self->_recheck copy] : nil;
        [self->_recheck removeAllObjects];
        [self changed];
        for (void (^block)(void) in waiting) block();
        if (recheck) {
            [self->_checked addObjectsFromArray:recheck];
            [self check:nil];
        }
    });
}

- (void)checkNow:(void (^)(void))done {
    _freshNext = YES;
    // A check already running may have reused a saved answer, so run another once it ends.
    if (_checking) [_recheck addObject:[done ?: ^{} copy]];
    else [self check:done];
}

- (void)checkAutomatically:(void (^)(void))done {
    if (DPPaused || DPSafeMode || DPPausedAtLaunch) {
        if (done) done();
        return;
    }
    // Home asks on every visit and launch asks once, so one check a minute covers both.
    CFTimeInterval now = CACurrentMediaTime();
    if (_lastAutoCheck && now - _lastAutoCheck < 60) {
        if (_checking && done) [_checked addObject:[done copy]];
        else if (done) done();
        return;
    }
    _lastAutoCheck = now;
    [self check:done];
}

- (NSDictionary *)found {
    if (!_pretend.count) return _found;
    NSMutableDictionary *found = [_found mutableCopy] ?: [NSMutableDictionary new];
    for (NSString *part in _pretend) {
        BOOL dia = [part isEqual:DPDia], staged = [_pretend[part] isEqual:@"staged"];
        NSString *latest = dia ? @"1.56.0 (90000)" : @"v1.1.0";
        NSMutableDictionary *entry = [DPUpdateEntry(found, part) ?: @{} mutableCopy];
        [entry addEntriesFromDictionary:@{
            @"latest" : latest, @"available" : @(!staged), @"staged" : staged ? latest : NSNull.null,
            @"size" : dia ? @704038560 : @960161,
            @"releaseNotes" : dia ? @"https://www.diabrowser.com/release-notes/latest" : @"https://github.com/tajshaik24/DiaTweaks/releases",
        }];
        found[part] = entry;
    }
    return found;
}

- (NSString *)checkProblem {
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSString *part in DPParts())
        if ([DPUpdateEntry(_found, part)[@"error"] isKindOfClass:NSString.class]) [names addObject:DPPartName(part)];
    if (names.count == 2) return @"Couldn’t check for updates";
    return names.count ? [NSString stringWithFormat:@"Couldn’t check for %@ updates", names[0]] : nil;
}

- (BOOL)available:(NSString *)part {
    id available = DPUpdateEntry(self.found, part)[@"available"];
    return [available isKindOfClass:NSNumber.class] && [available boolValue];
}
- (BOOL)staged:(NSString *)part { return [DPUpdateEntry(self.found, part)[@"staged"] isKindOfClass:NSString.class]; }
- (BOOL)downloading:(NSString *)part { return _whenDownloaded[part] != nil; }
- (BOOL)failed:(NSString *)part { return _failed[part] != nil; }
- (NSString *)failure:(NSString *)part { return _failed[part].length ? DPCapitalized(_failed[part]) : nil; }

- (NSDictionary *)run:(NSString *)part {
    if ([_pretend[part] isKindOfClass:NSDate.class]) {
        double fraction = MIN(-[_pretend[part] timeIntervalSinceNow] / 3, 1), total = [part isEqual:DPDia] ? 704038560 : 960161;
        return @{ @"doing" : fraction < 1 ? @"Downloading" : @"Verifying the download", @"fraction" : @(fraction),
                  @"detail" : [NSString stringWithFormat:@"%@ of %@", DPBytes(fraction * total), DPBytes(total)] };
    }
    NSData *data = [NSData dataWithContentsOfFile:DPSupport(@"progress.json")];
    id raw = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![raw isKindOfClass:NSDictionary.class] || ![raw[@"version"] isEqual:@1] || ![raw[@"state"] isEqual:@"running"]) return nil;
    if (![raw[@"command"] isEqual:[part isEqual:DPDia] ? @"update" : @"self-update"]) return nil;
    int pid = [raw[@"pid"] intValue];
    if (pid > 0 && kill(pid, 0) != 0 && errno == ESRCH) return nil;
    NSArray *steps = [raw[@"steps"] isKindOfClass:NSArray.class] ? raw[@"steps"] : @[];
    NSDictionary *active = nil;
    for (NSDictionary *step in steps)
        if ([step isKindOfClass:NSDictionary.class] && [step[@"id"] isEqual:raw[@"step"]]) active = step;
    double total = [raw[@"bytesTotal"] doubleValue], done = [raw[@"bytesDone"] doubleValue];
    NSString *detail = total > 0 ? [NSString stringWithFormat:@"%@ of %@", DPBytes(done), DPBytes(total)]
        : done > 0 ? DPBytes(done) : active ? [NSString stringWithFormat:@"Step %lu of %lu", (unsigned long)[steps indexOfObject:active] + 1, (unsigned long)steps.count] : @"";
    return @{ @"doing" : active[@"doing"] ?: @"Working", @"detail" : detail, @"fraction" : total > 0 ? @(MIN(done / total, 1)) : @(-1) };
}

- (double)progress:(NSString *)part {
    if ([_pretend[part] isKindOfClass:NSDate.class]) return MIN(-[_pretend[part] timeIntervalSinceNow] / 3, 1);
    NSDictionary *run = [self run:part];
    if (run) return [run[@"fraction"] doubleValue];
    static NSString *cacheDir;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cacheDir = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"DiaPatches"];
    });
    NSString *file = [cacheDir stringByAppendingPathComponent:[part isEqual:DPDia] ? @"download/Dia.zip" : @"release/DiaTweaks.zip"];
    id rawSize = DPUpdateEntry(self.found, part)[@"size"];
    double size = [rawSize isKindOfClass:NSNumber.class] ? [rawSize doubleValue] : 0;
    struct stat info;
    double got = stat(file.fileSystemRepresentation, &info) == 0 ? info.st_size : 0;
    if (size > 0 && got < size) return got / size;
    return got > 0 ? -1 : 0;
}

- (void)download:(NSString *)part then:(void (^)(void))done {
    // Joining a cancelled download that hasn't ended yet would only hear that it stopped.
    if (_whenDownloaded[part] && [_cancelled containsObject:part]) {
        if (!_afterCancel[part]) _afterCancel[part] = [NSMutableArray new];
        [_afterCancel[part] addObject:done ? [done copy] : NSNull.null];
        return;
    }
    if (_whenDownloaded[part]) {
        if (done) [_whenDownloaded[part] addObject:[done copy]];
        return;
    }
    _whenDownloaded[part] = done ? [NSMutableArray arrayWithObject:[done copy]] : [NSMutableArray new];
    [_failed removeObjectForKey:part];
    if (!_progress) _progress = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *_) { [self tick]; }];
    [self changed];
    if (_pretend[part]) {
        _pretend[part] = NSDate.date;
        return;
    }
    [_cancelled removeObject:part];
    DPRunCLITracked(@[[part isEqual:DPDia] ? @"update" : @"self-update"], ^(NSTask *task) {
        self->_tasks[part] = task;
        // Cancelled before diapatch had started.
        if ([self->_cancelled containsObject:part]) DPStopDownload(task);
    }, ^(NSString *output, NSString *reason) {
        [self->_tasks removeObjectForKey:part];
        BOOL cancelled = [self->_cancelled containsObject:part];
        [self->_cancelled removeObject:part];
        if (!output && !cancelled) self->_failed[part] = reason ?: @"";
        [self finishDownload:part];
        NSArray *again = self->_afterCancel[part];
        [self->_afterCancel removeObjectForKey:part];
        for (id block in again) [self download:part then:block == NSNull.null ? nil : block];
    });
}

- (void)cancelDownload:(NSString *)part {
    if (![self downloading:part]) return;
    if (_pretend[part]) {
        [self stopPretending];
        return;
    }
    [_cancelled addObject:part];
    // Whoever was waiting meant to install this download, so they must not hear that it ended.
    [_whenDownloaded[part] removeAllObjects];
    if (_tasks[part]) DPStopDownload(_tasks[part]);
}

// A running download holds diapatch's lock, so an install would wait behind it with Dia closed.
// The next launch downloads again.
- (void)cancelDownloads {
    for (NSString *part in DPParts())
        if (!_pretend[part]) [self cancelDownload:part];
}

- (BOOL)installing { return _installing; }

- (void)quitCancelled {
    _installing = NO;
    [self changed];
}

- (BOOL)skipped:(NSString *)part {
    id latest = DPUpdateEntry(self.found, part)[@"latest"];
    return [latest isKindOfClass:NSString.class] && [[DPSettingsDefaults() stringForKey:[@"skippedUpdate." stringByAppendingString:part]] isEqual:latest];
}

- (void)skip:(NSString *)part {
    id latest = DPUpdateEntry(self.found, part)[@"latest"];
    if ([latest isKindOfClass:NSString.class]) [DPSettingsDefaults() setObject:latest forKey:[@"skippedUpdate." stringByAppendingString:part]];
    [self changed];
}

- (void)stopTickingIfIdle {
    if (_whenDownloaded.count) return;
    [_progress invalidate];
    _progress = nil;
}

- (void)finishDownload:(NSString *)part {
    NSArray *waiting = _whenDownloaded[part];
    [_whenDownloaded removeObjectForKey:part];
    [self stopTickingIfIdle];
    if (_pretend[part]) {
        _pretend[part] = _failed[part] ? @"available" : @"staged";
        [self changed];
        for (void (^block)(void) in waiting) block();
    } else {
        void (^notify)(void) = ^{ for (void (^block)(void) in waiting) block(); };
        // A check started before the download finished holds a stale snapshot, so schedule a fresh check after it.
        if (_checking) [_recheck addObject:[notify copy]];
        else [self check:notify];
    }
}

- (void)tick {
    for (NSString *part in _pretend.allKeys)
        if ([_pretend[part] isKindOfClass:NSDate.class] && [self progress:part] >= (_pretendFailure ? 0.6 : 1)) {
            if (_pretendFailure) _failed[part] = @"Couldn’t reach releases.diabrowser.com. Check your internet connection.";
            [self finishDownload:part];
        }
    [self changed];
}

- (void)installAndRelaunch:(NSArray<NSString *> *)parts {
    // Dia quits while diapatch installs, so diapatch shows its own window until Dia is back.
    NSMutableArray *args = [NSMutableArray arrayWithObject:@"apply"];
    BOOL pretended = NO;
    for (NSString *part in parts) {
        if (_pretend[part]) {
            [_pretend removeObjectForKey:part];
            pretended = YES;
        } else [args addObject:[part isEqual:DPDia] ? @"--dia" : @"--tweaks"];
    }
    if (args.count > 1) {
        _installing = YES;
        [self cancelDownloads];
        [self changed];
        DPHandOffAndQuit([args arrayByAddingObject:@"--window"]);
        // Still here: the handoff didn't start.
        if (!DPHandedOff) _installing = NO;
        [self changed];
    }
    else {
        // A pretended install only walks the steps: Dia stays open and nothing changes.
        if (pretended) DPLaunchCLIWithEnvironment(@[@"apply", @"--dry-run", @"--relaunch", @"--window"],
                                                  _pretendFailure ? @{ @"DIAPATCH_DRY_RUN_FAIL" : @"install" } : nil, nil);
        [self changed];
    }
}

- (void)pretend:(NSString *)part {
    _pretend[part] = @"available";
    [self changed];
}

- (void)stopPretending {
    for (NSString *part in _pretend.allKeys)
        if ([_pretend[part] isKindOfClass:NSDate.class]) [_whenDownloaded removeObjectForKey:part];
    [_pretend removeAllObjects];
    [self stopTickingIfIdle];
    [self changed];
}
@end

static void DPInstallOnQuit(void) {
    if (DPHandedOff) return;
    NSFileManager *files = NSFileManager.defaultManager;
    BOOL dia = DPAutoLevelOf(DPDia) == DPAutoInstall && [files fileExistsAtPath:DPSupport(@"staged/Dia.app")] && [files fileExistsAtPath:DPSupport(@"staged/ready")];
    BOOL tweaks = DPAutoLevelOf(DPTweaks) == DPAutoInstall && !DPIsLocalBuild(DPTweaks) && [files fileExistsAtPath:DPSupport(@"staged/DiaTweaks/release.plist")];
    if (!dia && !tweaks) return;
    [DPUpdates.shared cancelDownloads];
    NSMutableArray *args = [NSMutableArray arrayWithObjects:@"apply", @"--wait", @(getpid()).stringValue, nil];
    if (dia) [args addObject:@"--dia"];
    if (tweaks) [args addObject:@"--tweaks"];
    // The person quit Dia on purpose and nothing reopens it, so a window only appears if the install fails.
    [args addObject:@"--window-on-failure"];
    DPLaunchCLI(args, nil);
}

@protocol DPSparkleUpdater <NSObject>
@property (nonatomic, readonly) NSURL *feedURL;
@end

static void DPSaveDiaFeed(id<DPSparkleUpdater> updater) {
    NSString *feed = [updater respondsToSelector:@selector(feedURL)] ? updater.feedURL.absoluteString : nil;
    if (feed) [DPSettingsDefaults() setObject:feed forKey:@"diaFeed"];
}

static BOOL DPUpdater_startUpdater(id self, SEL _cmd, NSError **error) {
    DPSaveDiaFeed(self);
    return DPCallOriginal(DPUpdater_startUpdater, self, error);
}

static void DPUpdater_checkForUpdates(id self, SEL _cmd) {
    DPSaveDiaFeed(self);
    [DPUpdateWindow.shared checkManually];
}

static void DPUpdater_checkForUpdatesInBackground(id self, SEL _cmd) {
    DPSaveDiaFeed(self);
}

// Sparkle's own schedule skips the hooks above, and Dia's "Automatically update Dia" can turn it on.
static BOOL DPUpdater_automaticallyChecksForUpdates(id self, SEL _cmd) { return NO; }

// Older diapatch runs from Dia left their files quarantined, so macOS won't run them.
static void DPLiftQuarantine(void) {
    for (NSString *name in @[ @"bin/diapatch", @"bin/diatweaks", @"DiaPatches.dylib", @"patches.json" ])
        removexattr(DPSupport(name).fileSystemRepresentation, "com.apple.quarantine", 0);
}

void DPInstallUpdates(void) {
    DPLiftQuarantine();
    DPHook("SPUUpdater", @selector(startUpdater:), (IMP)DPUpdater_startUpdater);
    DPHook("SPUUpdater", @selector(checkForUpdates), (IMP)DPUpdater_checkForUpdates);
    DPHook("SPUUpdater", @selector(checkForUpdatesInBackground), (IMP)DPUpdater_checkForUpdatesInBackground);
    DPHook("SPUUpdater", @selector(automaticallyChecksForUpdates), (IMP)DPUpdater_automaticallyChecksForUpdates);
    DPOnLaunch(^{
        DPInstallUpdateMenuItem();
        if (DPAutoLevelOf(DPDia) == DPAutoOff && DPAutoLevelOf(DPTweaks) == DPAutoOff) return;
        // Dia builds its windows and tabs first, and a paused launch never reaches the network at all.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            DPUpdates *updates = DPUpdates.shared;
            [updates checkAutomatically:^{
                NSMutableArray<NSString *> *offer = [NSMutableArray new];
                for (NSString *part in DPParts()) {
                    if (![updates available:part] || [updates failed:part] || DPIsLocalBuild(part)) continue;
                    if (DPAutoLevelOf(part) >= DPAutoDownload) [updates download:part then:nil];
                    // Notify: the offer comes up without taking focus. A skipped version waits for a manual check.
                    else if (DPAutoLevelOf(part) == DPAutoNotify && ![updates skipped:part]) [offer addObject:part];
                }
                if (offer.count) [DPUpdateWindow.shared announce:offer];
            }];
        });
    });
    DPOnQuit(^{ DPInstallOnQuit(); });
}
