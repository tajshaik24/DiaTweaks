#import "Progress.h"
#include <signal.h>

NSString *const kProgressFile = @"progress.json";
const NSTimeInterval kProgressStall = 60;

NSString *RunProgressFile(NSString *runID) { return [NSString stringWithFormat:@"progress-%@.json", runID]; }

@implementation RunProgress {
    NSString *_path;
    NSMutableDictionary *_state;
    NSMutableArray<NSMutableDictionary *> *_steps;
    CFAbsoluteTime _written;
    long long _tenth;
}

- (instancetype)initWithPath:(NSString *)path command:(NSString *)command title:(NSString *)title steps:(NSArray<NSArray<NSString *> *> *)steps {
    if (!(self = [super init])) return nil;
    _path = path;
    _runID = NSUUID.UUID.UUIDString;
    _steps = [NSMutableArray new];
    for (NSArray<NSString *> *step in steps)
        [_steps addObject:[@{ @"id" : step[0], @"title" : step[1], @"doing" : step[2], @"state" : @"pending" } mutableCopy]];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    _state = [@{
        @"version" : @1, @"run" : _runID, @"command" : command, @"title" : title ?: @"", @"pid" : @(getpid()),
        @"started" : @(now), @"updated" : @(now), @"steps" : _steps, @"step" : NSNull.null, @"fraction" : @(-1),
        @"bytesDone" : @0, @"bytesTotal" : @0, @"state" : @"running",
    } mutableCopy];
    return self;
}

- (NSDictionary *)snapshot {
    @synchronized(self) { return [NSJSONSerialization JSONObjectWithData:[NSJSONSerialization dataWithJSONObject:_state options:0 error:NULL] options:0 error:NULL]; }
}

- (BOOL)running {
    @synchronized(self) { return [_state[@"state"] isEqual:@"running"]; }
}

- (NSMutableDictionary *)stepNamed:(NSString *)identifier {
    for (NSMutableDictionary *step in _steps)
        if ([step[@"id"] isEqual:identifier]) return step;
    return nil;
}

// Callers hold the lock.
- (void)write {
    _state[@"updated"] = @(NSDate.date.timeIntervalSince1970);
    _written = CFAbsoluteTimeGetCurrent();
    NSData *data = [NSJSONSerialization dataWithJSONObject:_state options:0 error:NULL];
    if (![_state[@"queued"] boolValue]) [self write:data to:_path];
    if (_ownPath) [self write:data to:_ownPath];
}

- (void)write:(NSData *)data to:(NSString *)path {
    NSString *temporary = [path stringByAppendingFormat:@".%d.tmp", getpid()];
    if ([data writeToFile:temporary options:0 error:NULL] && rename(temporary.fileSystemRepresentation, path.fileSystemRepresentation) != 0)
        [NSFileManager.defaultManager removeItemAtPath:temporary error:NULL];
}

- (void)queue:(BOOL)queued {
    @synchronized(self) {
        if (![_state[@"state"] isEqual:@"running"]) return;
        _state[@"queued"] = queued ? @YES : nil;
        if (!queued) _state[@"started"] = @(NSDate.date.timeIntervalSince1970);
        [self write];
    }
}

- (void)begin {
    @synchronized(self) {
        if (_steps.count) [self step:_steps.firstObject[@"id"]];
        else [self write];
    }
}

- (void)step:(NSString *)identifier {
    @synchronized(self) {
        NSMutableDictionary *next = [self stepNamed:identifier];
        if (!next || ![_state[@"state"] isEqual:@"running"]) return;
        NSMutableDictionary *current = [_state[@"step"] isKindOfClass:NSString.class] ? [self stepNamed:_state[@"step"]] : nil;
        // Steps only move forward.
        if (current && [_steps indexOfObject:next] <= [_steps indexOfObject:current]) return;
        BOOL before = YES;
        for (NSMutableDictionary *step in _steps) {
            if (step == next) before = NO;
            else if (before && ![step[@"state"] isEqual:@"failed"]) step[@"state"] = @"done";
        }
        next[@"state"] = @"active";
        _state[@"step"] = identifier;
        _state[@"fraction"] = @(-1);
        _state[@"bytesDone"] = @0;
        _state[@"bytesTotal"] = @0;
        _tenth = -1;
        [self write];
        if (_echo) _echo([NSString stringWithFormat:@"[%lu/%lu] %@…", (unsigned long)[_steps indexOfObject:next] + 1, (unsigned long)_steps.count, next[@"doing"]]);
    }
}

- (void)fraction:(long long)done of:(long long)total step:(NSString *)identifier {
    @synchronized(self) {
        if (![_state[@"step"] isEqual:identifier] || ![_state[@"state"] isEqual:@"running"]) return;
        double fraction = total > 0 ? MIN(MAX((double)done / (double)total, 0), 1) : -1;
        _state[@"fraction"] = @(fraction);
        _state[@"bytesDone"] = @(done);
        _state[@"bytesTotal"] = @(MAX(total, 0));
        if (fraction >= 0 && _echo) {
            long long tenth = (long long)(fraction * 10);
            if (tenth > _tenth) {
                _tenth = tenth;
                _echo([NSString stringWithFormat:@"      %3.0f%%  %@ of %@", fraction * 100, [RunProgress bytes:done], [RunProgress bytes:total]]);
            }
        }
        if (CFAbsoluteTimeGetCurrent() - _written >= 0.1) [self write];
    }
}

- (void)touch {
    @synchronized(self) {
        if ([_state[@"state"] isEqual:@"running"] && CFAbsoluteTimeGetCurrent() - _written >= 1) [self write];
    }
}

- (void)finish:(NSString *)result {
    @synchronized(self) {
        if (![_state[@"state"] isEqual:@"running"]) return;
        for (NSMutableDictionary *step in _steps) step[@"state"] = @"done";
        _state[@"state"] = @"done";
        _state[@"step"] = NSNull.null;
        _state[@"fraction"] = @1;
        if (result.length) _state[@"result"] = result;
        [self write];
    }
}

- (void)fail:(NSString *)error {
    @synchronized(self) {
        if (![_state[@"state"] isEqual:@"running"]) return;
        NSMutableDictionary *active = [self stepNamed:_state[@"step"]];
        if (!active) active = _steps.firstObject;
        active[@"state"] = @"failed";
        _state[@"state"] = @"failed";
        _state[@"error"] = error.length ? error : @"Something went wrong";
        [self write];
    }
}

+ (NSDictionary *)read:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path];
    id object = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![object isKindOfClass:NSDictionary.class] || ![object[@"version"] isEqual:@1] || ![object[@"steps"] isKindOfClass:NSArray.class]
        || ![object[@"run"] isKindOfClass:NSString.class] || ![@[ @"running", @"done", @"failed" ] containsObject:object[@"state"]])
        return nil;
    return object;
}

+ (NSString *)stalled:(NSDictionary *)progress now:(NSDate *)now {
    if (![progress[@"state"] isEqual:@"running"]) return nil;
    int pid = [progress[@"pid"] intValue];
    if (pid > 0 && kill(pid, 0) != 0 && errno == ESRCH) return @"The update stopped before it finished.";
    // A queued run is blocked on the other one, so only its process says whether it is still there.
    if ([progress[@"queued"] boolValue]) return nil;
    NSTimeInterval updated = [progress[@"updated"] doubleValue];
    if (updated > 0 && [now timeIntervalSince1970] - updated > kProgressStall) return @"The update hasn’t made progress for a minute.";
    return nil;
}

+ (NSString *)bytes:(long long)count {
    // One decimal from megabytes up, so "48.0 MB" doesn't turn into "48 MB" halfway through a download.
    double value = (double)count;
    if (count < 1000) return [NSString stringWithFormat:@"%lld bytes", count];
    if (count < 1000 * 1000) return [NSString stringWithFormat:@"%.0f KB", value / 1000];
    if (count < 1000LL * 1000 * 1000) return [NSString stringWithFormat:@"%.1f MB", value / 1e6];
    return [NSString stringWithFormat:@"%.2f GB", value / 1e9];
}

// What a view shows for this file: headline, detail under the bar, bar fraction (-1 is unknown), step rows and a problem if any.
+ (NSDictionary *)presentation:(NSDictionary *)progress now:(NSDate *)now {
    NSArray *steps = progress[@"steps"];
    NSString *state = progress[@"state"], *problem = nil, *headline, *detail = @"";
    NSString *stalled = [self stalled:progress now:now];
    NSDictionary *active = [self activeStep:progress];
    if (stalled) problem = stalled;
    else if ([state isEqual:@"failed"]) problem = [progress[@"error"] isKindOfClass:NSString.class] ? progress[@"error"] : @"Something went wrong.";
    if (problem) headline = @"The update didn’t finish";
    else if ([state isEqual:@"done"]) headline = @"Done";
    else if ([progress[@"queued"] boolValue]) headline = @"Waiting for another update…";
    else headline = [NSString stringWithFormat:@"%@…", active[@"doing"] ?: @"Working"];
    double fraction = [progress[@"fraction"] doubleValue];
    long long total = [progress[@"bytesTotal"] longLongValue];
    if (!problem && [state isEqual:@"running"] && ![progress[@"queued"] boolValue]) {
        if (total > 0) detail = [NSString stringWithFormat:@"%@ of %@", [self bytes:[progress[@"bytesDone"] longLongValue]], [self bytes:total]];
        else if ([progress[@"bytesDone"] longLongValue] > 0) detail = [self bytes:[progress[@"bytesDone"] longLongValue]];
        else if (active) detail = [NSString stringWithFormat:@"Step %lu of %lu", (unsigned long)[steps indexOfObject:active] + 1, (unsigned long)steps.count];
    }
    if (![state isEqual:@"running"] || total <= 0) fraction = [state isEqual:@"done"] ? 1 : -1;
    NSMutableArray *rows = [NSMutableArray new];
    for (NSDictionary *step in steps) [rows addObject:@{ @"title" : step[@"title"] ?: @"", @"state" : step[@"state"] ?: @"pending" }];
    NSMutableDictionary *result = [@{ @"headline" : headline, @"detail" : detail, @"fraction" : @(fraction), @"steps" : rows,
                                      @"finished" : @([state isEqual:@"done"]) } mutableCopy];
    if (problem) result[@"problem"] = problem;
    return result;
}

+ (NSDictionary *)activeStep:(NSDictionary *)progress {
    for (NSDictionary *step in progress[@"steps"])
        if ([step[@"id"] isEqual:progress[@"step"]]) return step;
    return nil;
}
@end

// Messages from diapatch start in lowercase; an alert or status line starts with a capital.
// Leaves words such as macOS and iCloud, and command names, as they are.
NSString *RunCapitalized(NSString *text) {
    if (!text.length) return text;
    NSRange word = [text rangeOfCharacterFromSet:[NSCharacterSet.letterCharacterSet invertedSet]];
    NSString *first = [text substringToIndex:word.location == NSNotFound ? text.length : word.location];
    if (!first.length || ![first isEqualToString:first.lowercaseString]) return text;
    if ([@[ @"diapatch", @"diatweaks", @"xattr", @"curl", @"codesign", @"git", @"ditto" ] containsObject:first]) return text;
    return [[text substringToIndex:1].uppercaseString stringByAppendingString:[text substringFromIndex:1]];
}
