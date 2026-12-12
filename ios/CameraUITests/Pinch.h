#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

/**
 * Two separate touches, one dragged from a0 to a1 and the other from b0 to b1, in screen points (portrait only).
 * XCUIElement.pinch can't say where a finger lands, so this uses XCTest's private event classes.
 * Returns nil on success, else why nothing was sent.
 */
NSString * _Nullable RBPinch(CGPoint a0, CGPoint a1, CGPoint b0, CGPoint b1, NSTimeInterval duration);
