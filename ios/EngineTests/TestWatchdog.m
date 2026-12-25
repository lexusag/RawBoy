#import <TargetConditionals.h>
#if TARGET_OS_OSX
#import <Foundation/Foundation.h>
#import <XCTest/XCTest.h>
#include <unistd.h>

/**
 * Ends a test that hangs. On GitHub's Macs a stuck test would otherwise run until the job's time is up, and nobody would
 * know which one it was. After [kLimit] seconds in one test this prints its name and what every thread is doing, as
 * "error:" lines (ci.yml shows those), and ends the process: Xcode counts the test as failed and goes on with the next.
 *
 * Objective-C because a constructor runs when the bundle is loaded, before any test, with nothing to set up anywhere.
 * Only on GitHub's Macs (their user is "runner"; xcodebuild hands no CI variables on to tests): with a debugger a test may
 * well take longer.
 */
static const NSTimeInterval kLimit = 240;

@interface RBTestWatchdog : NSObject <XCTestObservation>
@property (atomic, copy) NSString *running;
@property (atomic, strong) NSDate *since;
@end

@implementation RBTestWatchdog

- (void)testCaseWillStart:(XCTestCase *)testCase {
    self.since = [NSDate date];
    self.running = testCase.name;
}

- (void)testCaseDidFinish:(XCTestCase *)testCase {
    self.running = nil;
}

- (void)watch {
    for (;;) {
        sleep(5);
        NSString *name = self.running;
        if (name == nil || -[self.since timeIntervalSinceNow] < kLimit) continue;
        fprintf(stderr, "\nerror: %s hangs: no end after %.0f s. What its threads do:\n", name.UTF8String, kLimit);
        [self printThreads];
        fflush(stderr);
        _exit(1);
    }
}

/** `sample` looks at the process from outside, so it works whatever is locked in here. */
- (void)printThreads {
    NSString *file = [NSTemporaryDirectory() stringByAppendingPathComponent:@"rawboy-hang.txt"];
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/sample"];
    task.arguments = @[ [NSString stringWithFormat:@"%d", getpid()], @"1", @"-file", file ];
    task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) {
        fprintf(stderr, "error: sample: %s\n", error.localizedDescription.UTF8String);
        return;
    }
    [task waitUntilExit];
    NSString *text = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
    NSUInteger printed = 0;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"Binary Images"] || printed++ > 600) break;
        fprintf(stderr, "error: | %s\n", line.UTF8String);
    }
}

@end

__attribute__((constructor)) static void RBStartTestWatchdog(void) {
    if (![NSUserName() isEqualToString:@"runner"]) return;
    static RBTestWatchdog *dog;
    dog = [[RBTestWatchdog alloc] init];
    [[XCTestObservationCenter sharedTestObservationCenter] addTestObserver:dog];
    [NSThread detachNewThreadWithBlock:^{ [dog watch]; }];
}
#endif
