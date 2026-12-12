//
//  PassthroughTouchHandler.m
//  Moonlight
//

#import "PassthroughTouchHandler.h"
#import "AbsoluteTouchHandler.h"

#include <Limelight.h>

@implementation PassthroughTouchHandler {
    StreamView* view;
    AbsoluteTouchHandler* fallback;
    
    // Host pointer IDs for the fingers that are down
    NSMapTable<UITouch*, NSNumber*>* pointerIds;
    uint32_t nextPointerId;
}

- (id)initWithView:(StreamView*)view {
    self = [self init];
    self->view = view;
    self->fallback = [[AbsoluteTouchHandler alloc] initWithView:view];
    self->pointerIds = [NSMapTable weakToStrongObjectsMapTable];
    return self;
}

- (BOOL)hostSupportsTouch {
    return (LiGetHostFeatureFlags() & LI_FF_PEN_TOUCH_EVENTS) != 0;
}

- (void)sendTouches:(NSSet*)touches type:(uint8_t)type {
    CGSize videoSize = [view getVideoAreaSize];
    if (videoSize.width <= 0 || videoSize.height <= 0) {
        return;
    }
    
    for (UITouch* touch in touches) {
        NSNumber* pointerId = [pointerIds objectForKey:touch];
        if (pointerId == nil) {
            if (type != LI_TOUCH_EVENT_DOWN) {
                continue;
            }
            pointerId = @(nextPointerId++);
            [pointerIds setObject:pointerId forKey:touch];
        }
        
        CGPoint location = [view adjustCoordinatesForVideoArea:[touch locationInView:view]];
        float pressure = touch.maximumPossibleForce > 0 ? touch.force / touch.maximumPossibleForce : 0.0f;
        
        // Contact area in video-relative units, from the touch radius
        float contact = touch.majorRadius * 2;
        LiSendTouchEvent(type, pointerId.unsignedIntValue,
                         location.x / videoSize.width, location.y / videoSize.height,
                         pressure,
                         contact / videoSize.width, contact / videoSize.height,
                         LI_ROT_UNKNOWN);
        
        if (type == LI_TOUCH_EVENT_UP || type == LI_TOUCH_EVENT_CANCEL) {
            [pointerIds removeObjectForKey:touch];
        }
    }
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    if ([self hostSupportsTouch]) {
        [self sendTouches:touches type:LI_TOUCH_EVENT_DOWN];
    }
    else {
        [fallback touchesBegan:touches withEvent:event];
    }
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    if ([self hostSupportsTouch]) {
        [self sendTouches:touches type:LI_TOUCH_EVENT_MOVE];
    }
    else {
        [fallback touchesMoved:touches withEvent:event];
    }
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if ([self hostSupportsTouch]) {
        [self sendTouches:touches type:LI_TOUCH_EVENT_UP];
    }
    else {
        [fallback touchesEnded:touches withEvent:event];
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    if ([self hostSupportsTouch]) {
        if (touches.count == 0) {
            // The handler is going away, so lift every finger it put down
            if (pointerIds.count > 0) {
                LiSendTouchEvent(LI_TOUCH_EVENT_CANCEL_ALL, 0, 0, 0, 0, 0, 0, LI_ROT_UNKNOWN);
                [pointerIds removeAllObjects];
            }
            [fallback touchesCancelled:touches withEvent:event];
            return;
        }
        [self sendTouches:touches type:LI_TOUCH_EVENT_CANCEL];
    }
    else {
        [fallback touchesCancelled:touches withEvent:event];
    }
}

@end
