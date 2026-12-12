#import "Pinch.h"
#import <UIKit/UIKit.h>

@interface XCPointerEventPath : NSObject
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
@end
@interface XCSynthesizedEventRecord : NSObject
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(long long)orientation;
- (void)addPointerEventPath:(XCPointerEventPath *)path;
- (BOOL)synthesizeWithError:(NSError **)error;
@end

NSString *RBPinch(CGPoint a0, CGPoint a1, CGPoint b0, CGPoint b1, NSTimeInterval duration) {
    Class P = NSClassFromString(@"XCPointerEventPath"), R = NSClassFromString(@"XCSynthesizedEventRecord");
    if (!P || !R) return @"private event classes missing";
    XCSynthesizedEventRecord *record = [[R alloc] initWithName:@"pinch" interfaceOrientation:1];
    CGPoint starts[2] = {a0, b0}, ends[2] = {a1, b1};
    for (int i = 0; i < 2; i++) {
        XCPointerEventPath *path = [[P alloc] initForTouchAtPoint:starts[i] offset:0];
        for (int s = 1; s <= 20; s++) {
            CGFloat f = s / 20.0;
            CGPoint p = CGPointMake(starts[i].x + (ends[i].x - starts[i].x) * f, starts[i].y + (ends[i].y - starts[i].y) * f);
            [path moveToPoint:p atOffset:0.1 + duration * f];
        }
        [path liftUpAtOffset:0.2 + duration];
        [record addPointerEventPath:path];
    }
    if (![record respondsToSelector:@selector(synthesizeWithError:)]) return @"synthesizeWithError: missing";
    NSError *error = nil;
    return [record synthesizeWithError:&error] ? nil : (error.description ?: @"synthesis failed");
}
