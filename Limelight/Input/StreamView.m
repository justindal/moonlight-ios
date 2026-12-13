//
//  StreamView.m
//  Moonlight
//
//  Created by Cameron Gutman on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamView.h"
#include <Limelight.h>
@import AVFoundation;
#import "DataManager.h"
#import "ControllerSupport.h"
#import "KeyboardSupport.h"
#import "RelativeTouchHandler.h"
#import "InputPreferences.h"
#import "AbsoluteTouchHandler.h"
#if !TARGET_OS_TV
#import "PassthroughTouchHandler.h"
#endif
#import "KeyboardInputField.h"

static const double X1_MOUSE_SPEED_DIVISOR = 2.5;

@implementation StreamView {
    OnScreenControls* onScreenControls;
    // A shortcut's key, whose release stays off the PC
    NSInteger suppressedKeyCode;
    
    KeyboardInputField* keyInputField;
    BOOL isInputingText;
    NSMutableSet* keysDown;
#if !TARGET_OS_TV
    KeyboardBarController* keyboardBar;
    dispatch_queue_t keyQueue;
    
    // Apple Pencil state
    NSMutableSet<UITouch*>* ignoredTouches;
    BOOL pencilDown;
    BOOL pencilHovering;
    BOOL pencilEraser;
    BOOL squeezeEraser;
    BOOL squeezeButton;
    BOOL nextStrokeButton;
    // The last hover, sent again when the tool or button changes
    float lastHoverX, lastHoverY, lastHoverDistance;
    uint16_t lastHoverRotation;
    uint8_t lastHoverTilt;
#endif
    
    float streamAspectRatio;
    CGSize lastLayoutSize;
    
    // iOS 13.4 mouse support
    NSInteger lastMouseButtonMask;
    float lastMouseX;
    float lastMouseY;
    CGPoint lastScrollTranslation;
    
    // Citrix X1 mouse support
    X1Mouse* x1mouse;
    double accumulatedMouseDeltaX;
    double accumulatedMouseDeltaY;
    
    UIResponder* touchHandler;
    
    id<UserInteractionDelegate> interactionDelegate;
    NSTimer* interactionTimer;
    BOOL hasUserInteracted;
    
    NSDictionary<NSString *, NSNumber *> *dictCodes;
}

- (void) setupStreamView:(ControllerSupport*)controllerSupport
     interactionDelegate:(id<UserInteractionDelegate>)interactionDelegate
                  config:(StreamConfiguration*)streamConfig {
    self->interactionDelegate = interactionDelegate;
    self->streamAspectRatio = (float)streamConfig.width / (float)streamConfig.height;
    
    TemporarySettings* settings = [[[DataManager alloc] init] getSettings];
    InputPreferencesReload();
    
    keysDown = [[NSMutableSet alloc] init];
#if !TARGET_OS_TV
    ignoredTouches = [[NSMutableSet alloc] init];
#endif
    keyInputField = [[KeyboardInputField alloc] initWithFrame:CGRectZero];
    [keyInputField setKeyboardType:UIKeyboardTypeDefault];
    [keyInputField setAutocorrectionType:UITextAutocorrectionTypeNo];
    [keyInputField setAutocapitalizationType:UITextAutocapitalizationTypeNone];
    [keyInputField setSpellCheckingType:UITextSpellCheckingTypeNo];
    [self addSubview:keyInputField];
    
#if TARGET_OS_TV
    // tvOS requires RelativeTouchHandler to manage Apple Remote input
    self->touchHandler = [[RelativeTouchHandler alloc] initWithView:self];
#else
    // iOS uses RelativeTouchHandler or AbsoluteTouchHandler depending on user preference
    if (settings.absoluteTouchMode && [[NSUserDefaults standardUserDefaults] boolForKey:@"multitouchPassthrough"]) {
        self->touchHandler = [[PassthroughTouchHandler alloc] initWithView:self];
    }
    else if (settings.absoluteTouchMode) {
        self->touchHandler = [[AbsoluteTouchHandler alloc] initWithView:self];
    }
    else {
        self->touchHandler = [[RelativeTouchHandler alloc] initWithView:self];
    }
    
    onScreenControls = [[OnScreenControls alloc] initWithView:self controllerSup:controllerSupport streamConfig:streamConfig];
    OnScreenControlsLevel level = (OnScreenControlsLevel)[settings.onscreenControls integerValue];
    if (settings.absoluteTouchMode) {
        Log(LOG_I, @"On-screen controls disabled in absolute touch mode");
        [onScreenControls setLevel:OnScreenControlsLevelOff];
    }
    else if (level == OnScreenControlsLevelAuto) {
        [controllerSupport initAutoOnScreenControlMode:onScreenControls];
    }
    else {
        Log(LOG_I, @"Setting manual on-screen controls level: %d", (int)level);
        [onScreenControls setLevel:level];
    }
    
    // It would be nice to just use GCMouse on iOS 14+ and the older API on iOS 13
    // but unfortunately that isn't possible today. GCMouse doesn't recognize many
    // mice correctly, but UIKit does. We will register for both and ignore UIKit
    // events if a GCMouse is connected.
    if (@available(iOS 13.4, *)) {
        [self addInteraction:[[UIPointerInteraction alloc] initWithDelegate:self]];
        
        UIPanGestureRecognizer *discreteMouseWheelRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(mouseWheelMovedDiscrete:)];
        discreteMouseWheelRecognizer.maximumNumberOfTouches = 0;
        discreteMouseWheelRecognizer.allowedScrollTypesMask = UIScrollTypeMaskDiscrete;
        discreteMouseWheelRecognizer.allowedTouchTypes = @[@(UITouchTypeIndirectPointer)];
        [self addGestureRecognizer:discreteMouseWheelRecognizer];
        
        UIPanGestureRecognizer *continuousMouseWheelRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(mouseWheelMovedContinuous:)];
        continuousMouseWheelRecognizer.maximumNumberOfTouches = 0;
        continuousMouseWheelRecognizer.allowedScrollTypesMask = UIScrollTypeMaskContinuous;
        continuousMouseWheelRecognizer.allowedTouchTypes = @[@(UITouchTypeIndirectPointer)];
        [self addGestureRecognizer:continuousMouseWheelRecognizer];
    }
    
#if defined(__IPHONE_16_1) || defined(__TVOS_16_1)
    if (@available(iOS 16.1, *)) {
        UIHoverGestureRecognizer *stylusHoverRecognizer = [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(sendStylusHoverEvent:)];
        stylusHoverRecognizer.allowedTouchTypes = @[@(UITouchTypePencil)];
        [self addGestureRecognizer:stylusHoverRecognizer];
    }
#endif
    
    [self addInteraction:[[UIPencilInteraction alloc] initWithDelegate:self]];
#endif
    
    x1mouse = [[X1Mouse alloc] init];
    x1mouse.delegate = self;
    
    if (settings.btMouseSupport) {
        [x1mouse start];
    }
    
    // This is critical to ensure keyboard events are delivered to this
    // StreamView and not our parent UIView, especially on tvOS.
    [self becomeFirstResponder];
}

- (void)startInteractionTimer {
    // Restart user interaction tracking
    hasUserInteracted = NO;
    
    BOOL timerAlreadyRunning = interactionTimer != nil;
    
    // Start/restart the timer
    [interactionTimer invalidate];
    interactionTimer = [NSTimer scheduledTimerWithTimeInterval:2.0
                        target:self
                        selector:@selector(interactionTimerExpired:)
                        userInfo:nil
                        repeats:NO];
    
    // Notify the delegate if this was a new user interaction
    if (!timerAlreadyRunning) {
        [interactionDelegate userInteractionBegan];
    }
}

- (void)interactionTimerExpired:(NSTimer *)timer {
    if (!hasUserInteracted) {
        // User has finished touching the screen
        interactionTimer = nil;
        [interactionDelegate userInteractionEnded];
    }
    else {
        // User is still touching the screen. Restart the timer.
        [self startInteractionTimer];
    }
}

- (void) showOnScreenControls {
#if !TARGET_OS_TV
    [onScreenControls show];
#endif
}

- (void) setOnScreenControlsLevel:(OnScreenControlsLevel)level {
#if !TARGET_OS_TV
    if ([self supportsOnScreenControls]) {
        [onScreenControls setLevel:level];
        [onScreenControls show];
    }
#endif
}

- (void) reloadOnScreenControlsLayout {
#if !TARGET_OS_TV
    [onScreenControls reloadLayout];
#endif
}

- (BOOL) supportsOnScreenControls {
#if TARGET_OS_TV
    return NO;
#else
    return onScreenControls != nil && [touchHandler isKindOfClass:[RelativeTouchHandler class]];
#endif
}

- (NSInteger) touchMode {
#if !TARGET_OS_TV
    if ([touchHandler isKindOfClass:[PassthroughTouchHandler class]]) {
        return 2;
    }
    if ([touchHandler isKindOfClass:[AbsoluteTouchHandler class]]) {
        return 1;
    }
#endif
    return 0;
}

- (void) setTouchMode:(NSInteger)mode {
#if !TARGET_OS_TV
    if (mode == [self touchMode]) {
        return;
    }
    // End any touch the old handler is tracking before it goes away
    [touchHandler touchesCancelled:[NSSet set] withEvent:nil];
    
    switch (mode) {
        case 2:
            touchHandler = [[PassthroughTouchHandler alloc] initWithView:self];
            break;
        case 1:
            touchHandler = [[AbsoluteTouchHandler alloc] initWithView:self];
            break;
        default:
            touchHandler = [[RelativeTouchHandler alloc] initWithView:self];
            break;
    }
    
    if (mode != 0) {
        // On-screen controls would cover the touches meant for the game
        [onScreenControls setLevel:OnScreenControlsLevelOff];
    }
#endif
}

// Handles Moonlight's own Ctrl+Alt+Shift shortcuts. Returns YES if the press was one.
- (BOOL) handleShortcutPress:(UIPress*)press API_AVAILABLE(ios(13.4)) {
    UIKey* key = press.key;
    UIKeyModifierFlags required = UIKeyModifierControl | UIKeyModifierAlternate | UIKeyModifierShift;
    if (key == nil || (key.modifierFlags & required) != required) {
        return NO;
    }
    
    SEL action;
    switch (key.keyCode) {
        case UIKeyboardHIDUsageKeyboardM:
            action = @selector(streamMenuShortcutPressed);
            break;
        case UIKeyboardHIDUsageKeyboardV:
            action = @selector(pasteShortcutPressed);
            break;
        default:
            return NO;
    }
    if (![interactionDelegate respondsToSelector:action]) {
        return NO;
    }

    [self releaseModifiersOnHost];
    // The PC never saw this key go down, so don't send its release either
    suppressedKeyCode = key.keyCode;

    #pragma clang diagnostic push
    #pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [interactionDelegate performSelector:action];
    #pragma clang diagnostic pop
    return YES;
}

// The modifiers of a shortcut already went to the PC as they were pressed. Let go of them there,
// since their releases may never reach this view once the menu takes focus, and a paste needs them up.
- (void) releaseModifiersOnHost {
    for (NSNumber* modifier in @[@0xA0, @0xA1, @0xA2, @0xA3, @0xA4, @0xA5]) {
        LiSendKeyboardEvent(0x8000 | modifier.shortValue, KEY_ACTION_UP, 0);
    }
}

- (OnScreenControlsLevel) getCurrentOscState {
    if (onScreenControls == nil) {
        return OnScreenControlsLevelOff;
    }
    else {
        return [onScreenControls getLevel];
    }
}

- (void) layoutSubviews {
    [super layoutSubviews];
    
    if (streamAspectRatio <= 0) {
        return;
    }
    
    // Keep the video letterboxed in the center as the window resizes
    CGSize videoSize = [self getVideoAreaSize];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer* layer in self.layer.sublayers) {
        if ([layer isKindOfClass:[AVSampleBufferDisplayLayer class]] || [layer isKindOfClass:[CAMetalLayer class]]) {
            layer.bounds = CGRectMake(0, 0, videoSize.width, videoSize.height);
            layer.position = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
            if ([layer isKindOfClass:[CAMetalLayer class]]) {
                // Metal layers don't size their drawables on their own
                CGFloat scale = self.window.screen.scale ?: self.traitCollection.displayScale;
                layer.contentsScale = scale;
                ((CAMetalLayer*)layer).drawableSize = CGSizeMake(videoSize.width * scale, videoSize.height * scale);
            }
        }
    }
    [CATransaction commit];
    
#if !TARGET_OS_TV
    if (!CGSizeEqualToSize(self.bounds.size, lastLayoutSize)) {
        [onScreenControls viewSizeChanged];
    }
#endif
    lastLayoutSize = self.bounds.size;
}

- (void) setFillsScreen:(BOOL)fillsScreen {
    _fillsScreen = fillsScreen;
    // The cropped video hangs past the edges in fill mode
    self.clipsToBounds = YES;
    [self setNeedsLayout];
}

- (CGSize) getVideoAreaSize {
    BOOL wider = self.bounds.size.width > self.bounds.size.height * streamAspectRatio;
    if (wider != self.fillsScreen) {
        return CGSizeMake(self.bounds.size.height * streamAspectRatio, self.bounds.size.height);
    } else {
        return CGSizeMake(self.bounds.size.width, self.bounds.size.width / streamAspectRatio);
    }
}

- (CGPoint) adjustCoordinatesForVideoArea:(CGPoint)point {
    // These are now relative to the StreamView, however we need to scale them
    // further to make them relative to the actual video portion.
    float x = point.x - self.bounds.origin.x;
    float y = point.y - self.bounds.origin.y;
    
    // For some reason, we don't seem to always get to the bounds of the window
    // so we'll subtract 1 pixel if we're to the left/below of the origin and
    // and add 1 pixel if we're to the right/above. It should be imperceptible
    // to the user but it will allow activation of gestures that require contact
    // with the edge of the screen (like Aero Snap).
    if (x < self.bounds.size.width / 2) {
        x--;
    }
    else {
        x++;
    }
    if (y < self.bounds.size.height / 2) {
        y--;
    }
    else {
        y++;
    }
    
    // This logic mimics what iOS does with AVLayerVideoGravityResizeAspect
    CGSize videoSize = [self getVideoAreaSize];
    CGPoint videoOrigin = CGPointMake(self.bounds.size.width / 2 - videoSize.width / 2,
                                      self.bounds.size.height / 2 - videoSize.height / 2);
    
    // Confine the cursor to the video region. We don't just discard events outside
    // the region because we won't always get one exactly when the mouse leaves the region.
    return CGPointMake(MIN(MAX(x, videoOrigin.x), videoOrigin.x + videoSize.width) - videoOrigin.x,
                       MIN(MAX(y, videoOrigin.y), videoOrigin.y + videoSize.height) - videoOrigin.y);
}

#if !TARGET_OS_TV

- (uint16_t)getRotationFromAzimuthAngle:(float)azimuthAngle {
    // iOS reports azimuth of 0 when the stylus is pointing west, but Moonlight expects
    // rotation of 0 to mean the stylus is pointing north. Rotate the azimuth angle
    // clockwise by 90 degrees to convert from iOS to Moonlight rotation conventions.
    float rotationAngle = fmodf((azimuthAngle - M_PI_2) * (180.f / M_PI), 360.f);
    if (rotationAngle < 0) {
        rotationAngle += 360.f;
    }
    return (uint16_t)rotationAngle % 360;
}

- (uint8_t)getTiltFromAltitudeAngle:(float)altitudeAngle {
    // iOS reports an altitude of 0 when the stylus is parallel to the touch surface,
    // while Moonlight expects a tilt of 0 when the stylus is perpendicular to the surface.
    // Subtract the tilt angle from 90 to convert from iOS to Moonlight tilt conventions.
    uint8_t altitudeDegs = abs((int16_t)(altitudeAngle * (180.f / M_PI)));
    return 90 - MIN(90, altitudeDegs);
}

// Normalized force from 0 to 1. The host reads 0 as unknown and swaps in its own
// default, so a stroke that starts with almost no force still sends a little.
static float getPressureFromTouch(UITouch* touch) {
    if (touch.maximumPossibleForce <= 0) {
        return 0.0f;
    }
    float pressure = touch.force / touch.maximumPossibleForce;
    return MIN(MAX(pressure, 0.01f), 1.0f);
}

// Double-tap can switch to the eraser, and squeezing can erase until released
- (uint8_t)pencilToolType {
    return pencilEraser != squeezeEraser ? LI_TOOL_TYPE_ERASER : LI_TOOL_TYPE_PEN;
}

// The barrel button, which Windows treats as a right click
- (uint8_t)pencilButtons {
    return squeezeButton || nextStrokeButton ? LI_PEN_BUTTON_PRIMARY : 0;
}

- (void)sendStylusEvent:(uint8_t)type touch:(UITouch*)touch {
    CGPoint location = [self adjustCoordinatesForVideoArea:[touch preciseLocationInView:self]];
    CGSize videoSize = [self getVideoAreaSize];
    
    LiSendPenEvent(type, [self pencilToolType], [self pencilButtons], location.x / videoSize.width, location.y / videoSize.height,
                   getPressureFromTouch(touch), 0.0f, 0.0f,
                   [self getRotationFromAzimuthAngle:[touch azimuthAngleInView:self]],
                   [self getTiltFromAltitudeAngle:touch.altitudeAngle]);
}

- (void)sendPencilTouch:(UITouch*)touch {
    switch (touch.phase) {
        case UITouchPhaseBegan:
            pencilDown = YES;
            [self sendStylusEvent:LI_TOUCH_EVENT_DOWN touch:touch];
            break;
        case UITouchPhaseMoved:
            [self sendStylusEvent:LI_TOUCH_EVENT_MOVE touch:touch];
            break;
        case UITouchPhaseEnded:
        case UITouchPhaseCancelled:
            pencilDown = NO;
            [self sendStylusEvent:touch.phase == UITouchPhaseEnded ? LI_TOUCH_EVENT_UP : LI_TOUCH_EVENT_CANCEL
                            touch:touch];
            // Hover can end while the Pencil is on the glass. If it did, the pen has left now.
            if (!pencilHovering) {
                [self sendStylusEvent:LI_TOUCH_EVENT_HOVER_LEAVE touch:touch];
            }
            // A right click set up by double-tap lasts one stroke
            if (nextStrokeButton) {
                nextStrokeButton = NO;
                [self sendPencilStateChange];
            }
            break;
        default:
            break;
    }
}

// Sends Pencil touches as pen events and returns the other touches, for the touch handler.
// Hosts without pen support get the Pencil as an ordinary touch. Fingers that land while
// the Pencil is on or near the screen are a resting hand, so they're left out until they lift.
- (NSSet*)sendPencilTouches:(NSSet*)touches {
    BOOL sendPen = (LiGetHostFeatureFlags() & LI_FF_PEN_TOUCH_EVENTS) != 0;
    
    NSMutableSet* otherTouches = [NSMutableSet setWithCapacity:touches.count];
    for (UITouch* touch in touches) {
        BOOL lifted = touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled;
        
        if (touch.type == UITouchTypePencil) {
            if (sendPen) {
                [self sendPencilTouch:touch];
                continue;
            }
            pencilDown = !lifted;
        }
        else if ([ignoredTouches containsObject:touch]) {
            if (lifted) {
                [ignoredTouches removeObject:touch];
            }
            continue;
        }
        else if (touch.type == UITouchTypeDirect && touch.phase == UITouchPhaseBegan &&
                 (pencilDown || pencilHovering) && InputPreferencesPencilIgnoresFingers()) {
            [ignoredTouches addObject:touch];
            continue;
        }
        
        [otherTouches addObject:touch];
    }
    return otherTouches;
}

// Fingers the touch handler sees, leaving out the Pencil and a resting hand
- (NSUInteger)fingerCountForEvent:(UIEvent*)event {
    NSUInteger count = 0;
    for (UITouch* touch in [event allTouches]) {
        if (touch.type == UITouchTypeDirect && ![ignoredTouches containsObject:touch]) {
            count++;
        }
    }
    return count;
}

- (void)sendStylusHoverEvent:(UIHoverGestureRecognizer*)gesture {
    uint8_t type;
    
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
        case UIGestureRecognizerStateChanged:
            type = LI_TOUCH_EVENT_HOVER;
            pencilHovering = YES;
            break;

        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            type = LI_TOUCH_EVENT_HOVER_LEAVE;
            pencilHovering = NO;
            break;

        default:
            return;
    }
    
    // While the Pencil is on the glass its touches carry the pen, and lifting it sends the leave
    if (pencilDown) {
        return;
    }
    
    // Hosts without pen support get the cursor moved to where the Pencil would land.
    // Trackpad mode moves the cursor by dragging instead, so hovering leaves it alone there.
    if (!(LiGetHostFeatureFlags() & LI_FF_PEN_TOUCH_EVENTS)) {
        if (type == LI_TOUCH_EVENT_HOVER && ![touchHandler isKindOfClass:[RelativeTouchHandler class]]) {
            [self updateCursorLocation:[gesture locationInView:self] isMouse:NO];
        }
        return;
    }

    CGPoint location = [self adjustCoordinatesForVideoArea:[gesture locationInView:self]];
    CGSize videoSize = [self getVideoAreaSize];
    
    lastHoverX = location.x / videoSize.width;
    lastHoverY = location.y / videoSize.height;
    lastHoverDistance = gesture.zOffset;
    lastHoverRotation = [self getRotationFromAzimuthAngle:[gesture azimuthAngleInView:self]];
    lastHoverTilt = [self getTiltFromAltitudeAngle:gesture.altitudeAngle];
    
    LiSendPenEvent(type, [self pencilToolType], [self pencilButtons], lastHoverX, lastHoverY,
                   lastHoverDistance, 0.0f, 0.0f, lastHoverRotation, lastHoverTilt);
}

// Tells the host the tool or barrel button changed. A Pencil that's out of range
// sends nothing now, and its next event carries the change.
- (void)sendPencilStateChange {
    if (pencilDown) {
        LiSendPenEvent(LI_TOUCH_EVENT_BUTTON_ONLY, [self pencilToolType], [self pencilButtons],
                       0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN, LI_TILT_UNKNOWN);
    }
    else if (pencilHovering) {
        LiSendPenEvent(LI_TOUCH_EVENT_HOVER, [self pencilToolType], [self pencilButtons], lastHoverX, lastHoverY,
                       lastHoverDistance, 0.0f, 0.0f, lastHoverRotation, lastHoverTilt);
    }
}

- (void)pencilInteraction:(UIPencilInteraction*)interaction didReceiveTap:(UIPencilInteractionTap*)tap {
    switch (InputPreferencesPencilTapAction()) {
        case InputPencilActionEraser:
            pencilEraser = !pencilEraser;
            break;
        case InputPencilActionRightClick:
            nextStrokeButton = !nextStrokeButton;
            break;
        default:
            return;
    }
    [self sendPencilStateChange];
}

- (void)pencilInteraction:(UIPencilInteraction*)interaction didReceiveSqueeze:(UIPencilInteractionSqueeze*)squeeze {
    BOOL held;
    switch (squeeze.phase) {
        case UIPencilInteractionPhaseBegan:
            held = YES;
            break;
        case UIPencilInteractionPhaseEnded:
        case UIPencilInteractionPhaseCancelled:
            held = NO;
            break;
        default:
            return;
    }
    
    switch (InputPreferencesPencilSqueezeAction()) {
        case InputPencilActionEraser:
            squeezeEraser = held;
            break;
        case InputPencilActionRightClick:
            squeezeButton = held;
            break;
        default:
            // Let go of anything a squeeze held before the setting changed
            if (!squeezeEraser && !squeezeButton) {
                return;
            }
            squeezeEraser = squeezeButton = NO;
            break;
    }
    [self sendPencilStateChange];
}

#endif

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    if ([self handleMouseButtonEvent:BUTTON_ACTION_PRESS
                          forTouches:touches
                           withEvent:event]) {
        // If it's a mouse event, we're done
        return;
    }
    
    Log(LOG_D, @"Touch down");
    
    // Notify of user interaction and start expiration timer
    [self startInteractionTimer];
    
#if !TARGET_OS_TV
    touches = [self sendPencilTouches:touches];
    if (touches.count == 0) {
        return;
    }
#endif
    
    if (![onScreenControls handleTouchDownEvent:touches]) {
        // We still inform the touch handler even if we're going trigger the
        // keyboard activation gesture. This is important to ensure the touch
        // handler has a consistent view of touch events to correctly suppress
        // activation of one or two finger gestures when a three finger gesture
        // is triggered.
        [touchHandler touchesBegan:touches withEvent:event];
        
        // Games can use three fingers in multitouch mode, so the keyboard is in the stream menu there
#if TARGET_OS_TV
        NSUInteger fingerCount = [[event allTouches] count];
#else
        NSUInteger fingerCount = [self fingerCountForEvent:event];
#endif
        if (fingerCount == 3 && ![touchHandler isKindOfClass:NSClassFromString(@"PassthroughTouchHandler")]) {
            [self toggleKeyboard];
        }
    }
}

- (void)toggleKeyboard {
    if (isInputingText) {
        Log(LOG_D, @"Closing the keyboard");
        [keyInputField resignFirstResponder];
        isInputingText = false;
    } else {
        Log(LOG_D, @"Opening the keyboard");
        // Prepare the textbox used to capture keyboard events.
        keyInputField.delegate = self;
        keyInputField.text = @"0";
#if !TARGET_OS_TV
        // Keys the iOS keyboard doesn't have, above it
        if (keyboardBar == nil) {
            __weak typeof(self) weakSelf = self;
            keyboardBar = [[KeyboardBarController alloc] initWithSendKey:^(int16_t keyCode, BOOL down) {
                [weakSelf sendBarKey:keyCode down:down];
            } done:^{
                [weakSelf closeKeyboard];
            }];
        }
        keyInputField.inputAccessoryView = keyboardBar.view;
#endif
        [keyInputField becomeFirstResponder];
        [keyInputField addTarget:self action:@selector(onKeyboardPressed:) forControlEvents:UIControlEventEditingChanged];
        
        // Undo causes issues for our state management, so turn it off
        [keyInputField.undoManager disableUndoRegistration];
        
        isInputingText = true;
    }
}

#if !TARGET_OS_TV
- (void)closeKeyboard {
    [keyInputField resignFirstResponder];
    isInputingText = false;
}

// Keys from the bar go out in order on one queue. Releases wait a moment, so the PC sees each press.
- (void)sendBarKey:(int16_t)keyCode down:(BOOL)down {
    if (down) {
        [keysDown addObject:@(keyCode)];
    } else {
        [keysDown removeObject:@(keyCode)];
    }
    if (keyQueue == nil) {
        keyQueue = dispatch_queue_create("com.moonlight-stream.keyboard-bar", DISPATCH_QUEUE_SERIAL);
    }
    dispatch_async(keyQueue, ^{
        if (!down) {
            usleep(30 * 1000);
        }
        LiSendKeyboardEvent(keyCode, down ? KEY_ACTION_DOWN : KEY_ACTION_UP, 0);
    });
}

// Lets go of modifiers that were held for one key, once the typed key has gone out.
- (void)releaseLatchedModifiersAfterTyping {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [self->keyboardBar keyWasTyped];
    });
}
#endif

- (BOOL)handleMouseButtonEvent:(int)buttonAction forTouches:(NSSet *)touches withEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    if (@available(iOS 13.4, *)) {
        UITouch* touch = [touches anyObject];
        if (touch.type == UITouchTypeIndirectPointer) {
            if (@available(iOS 14.0, *)) {
                if ([GCMouse current] != nil) {
                    // We'll handle this with GCMouse. Do nothing here.
                    return YES;
                }
            }
            
            UIEventButtonMask normalizedButtonMask;
            
            // iOS 14 includes the released button in the buttonMask for the release
            // event, while iOS 13 does not. Normalize that behavior here.
            if (@available(iOS 14.0, *)) {
                if (buttonAction == BUTTON_ACTION_RELEASE) {
                    normalizedButtonMask = lastMouseButtonMask & ~event.buttonMask;
                }
                else {
                    normalizedButtonMask = event.buttonMask;
                }
            }
            else {
                normalizedButtonMask = event.buttonMask;
            }
            
            UIEventButtonMask changedButtons = lastMouseButtonMask ^ normalizedButtonMask;
                        
            for (int i = BUTTON_LEFT; i <= BUTTON_X2; i++) {
                UIEventButtonMask buttonFlag;
                
                switch (i) {
                    // Right and Middle are reversed from what iOS uses
                    case BUTTON_RIGHT:
                        buttonFlag = UIEventButtonMaskForButtonNumber(2);
                        break;
                    case BUTTON_MIDDLE:
                        buttonFlag = UIEventButtonMaskForButtonNumber(3);
                        break;
                        
                    default:
                        buttonFlag = UIEventButtonMaskForButtonNumber(i);
                        break;
                }
                
                if (changedButtons & buttonFlag) {
                    LiSendMouseButtonEvent(buttonAction, i);
                }
            }
            
            lastMouseButtonMask = normalizedButtonMask;
            return YES;
        }
    }
#endif
    
    return NO;
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    touches = [self sendPencilTouches:touches];
    if (touches.count == 0) {
        return;
    }
    
    if (@available(iOS 13.4, *)) {
        UITouch *touch = [touches anyObject];
        if (touch.type == UITouchTypeIndirectPointer) {
            if (@available(iOS 14.0, *)) {
                if ([GCMouse current] != nil) {
                    // We'll handle this with GCMouse. Do nothing here.
                    return;
                }
            }
            
            // We must handle this event to properly support
            // drags while the middle, X1, or X2 mouse buttons are
            // held down. For some reason, left and right buttons
            // don't require this, but we do it anyway for them too.
            // Cursor movement without a button held down is handled
            // in pointerInteraction:regionForRequest:defaultRegion.
            [self updateCursorLocation:[touch locationInView:self] isMouse:YES];
            return;
        }
    }
#endif
    
    hasUserInteracted = YES;
    
    if (![onScreenControls handleTouchMovedEvent:touches]) {
        [touchHandler touchesMoved:touches withEvent:event];
    }
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    BOOL handled = NO;
    
    if (@available(iOS 13.4, tvOS 13.4, *)) {
        for (UIPress* press in presses) {
            if ([self handleShortcutPress:press]) {
                handled = YES;
                continue;
            }
            if (self.inputPaused) {
                continue;
            }
            
            // For now, we'll treated it as handled if we handle at least one of the
            // UIPress events inside the set.
            if ([KeyboardSupport sendKeyEventForPress:press down:YES]) {
                // This will prevent the legacy UITextField from receiving the event
                handled = YES;
            }
        }
    }
    
    if (!handled) {
        [super pressesBegan:presses withEvent:event];
    }
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    BOOL handled = NO;
    
    if (@available(iOS 13.4, tvOS 13.4, *)) {
        for (UIPress* press in presses) {
            if (press.key != nil && press.key.keyCode == suppressedKeyCode) {
                suppressedKeyCode = 0;
                handled = YES;
                continue;
            }

            // For now, we'll treated it as handled if we handle at least one of the
            // UIPress events inside the set.
            if ([KeyboardSupport sendKeyEventForPress:press down:NO]) {
                // This will prevent the legacy UITextField from receiving the event
                handled = YES;
            }
        }
    }
    
    if (!handled) {
        [super pressesEnded:presses withEvent:event];
    }
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if ([self handleMouseButtonEvent:BUTTON_ACTION_RELEASE
                          forTouches:touches
                           withEvent:event]) {
        // If it's a mouse event, we're done
        return;
    }
    
    Log(LOG_D, @"Touch up");
    
    hasUserInteracted = YES;
    
#if !TARGET_OS_TV
    touches = [self sendPencilTouches:touches];
    if (touches.count == 0) {
        return;
    }
#endif
    
    if (![onScreenControls handleTouchUpEvent:touches]) {
        [touchHandler touchesEnded:touches withEvent:event];
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    touches = [self sendPencilTouches:touches];
    if (touches.count == 0) {
        // An empty set tells the touch handler to drop everything, so don't pass one on
        return;
    }
#endif
    [touchHandler touchesCancelled:touches withEvent:event];
    [self handleMouseButtonEvent:BUTTON_ACTION_RELEASE
                      forTouches:touches
                       withEvent:event];
}

#if !TARGET_OS_TV
- (void) updateCursorLocation:(CGPoint)location isMouse:(BOOL)isMouse {
    CGPoint normalizedLocation = [self adjustCoordinatesForVideoArea:location];
    CGSize videoSize = [self getVideoAreaSize];
    
    // Send the mouse position relative to the video region if it has changed
    // if we're receiving coordinates from a real mouse.
    //
    // NB: It is important for functionality (not just optimization) to only
    // send it if the value has changed. We will receive one of these events
    // any time the user presses a modifier key, which can result in errant
    // mouse motion when using a Citrix X1 mouse.
    if (normalizedLocation.x != lastMouseX || normalizedLocation.y != lastMouseY || !isMouse) {
        if (lastMouseX != 0 || lastMouseY != 0 || !isMouse) {
            LiSendMousePositionEvent(normalizedLocation.x, normalizedLocation.y, videoSize.width, videoSize.height);
        }
        
        if (isMouse) {
            lastMouseX = normalizedLocation.x;
            lastMouseY = normalizedLocation.y;
        }
    }
}

- (UIPointerRegion *)pointerInteraction:(UIPointerInteraction *)interaction
                       regionForRequest:(UIPointerRegionRequest *)request
                          defaultRegion:(UIPointerRegion *)defaultRegion API_AVAILABLE(ios(13.4)) {
    if (@available(iOS 14.0, *)) {
        if ([GCMouse current] != nil) {
            // We'll handle this with GCMouse. Do nothing here.
            return nil;
        }
    }
    
    CGSize videoSize = [self getVideoAreaSize];
    CGPoint videoOrigin = CGPointMake(self.bounds.size.width / 2 - videoSize.width / 2,
                              self.bounds.size.height / 2 - videoSize.height / 2);
    
    // Move the cursor on the host if no buttons are pressed.
    // Motion with buttons pressed in handled in touchesMoved:
    if (lastMouseButtonMask == 0) {
        [self updateCursorLocation:request.location isMouse:YES];
    }
    
    // The pointer interaction should cover the video region only
    return [UIPointerRegion regionWithRect:CGRectMake(videoOrigin.x, videoOrigin.y, videoSize.width, videoSize.height) identifier:nil];
}

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region  API_AVAILABLE(ios(13.4)) {
    // Always hide the mouse cursor over our stream view
    return [UIPointerStyle hiddenPointerStyle];
}

- (void)mouseWheelMovedContinuous:(UIPanGestureRecognizer *)gesture {
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
        case UIGestureRecognizerStateChanged:
            break;
        
        case UIGestureRecognizerStateEnded:
        default:
            // Ignore recognition failure and other states
            lastScrollTranslation = CGPointMake(0, 0);
            return;
    }
    
    CGPoint currentScrollTranslation = [gesture translationInView:self];
    const short translationMultiplier = 120 * 20; // WHEEL_DELTA * 20
    
    {
        short translationDeltaY = ((currentScrollTranslation.y - lastScrollTranslation.y) / self.bounds.size.height) * translationMultiplier;
        if (translationDeltaY != 0) {
            InputPreferencesSendScroll(translationDeltaY);
            lastScrollTranslation = currentScrollTranslation;
        }
    }

    {
        short translationDeltaX = ((currentScrollTranslation.x - lastScrollTranslation.x) / self.bounds.size.width) * translationMultiplier;
        if (translationDeltaX != 0) {
            // Direction is reversed from vertical scrolling
            InputPreferencesSendHScroll(-translationDeltaX);
            lastScrollTranslation = currentScrollTranslation;
        }
    }
}

- (void)mouseWheelMovedDiscrete:(UIPanGestureRecognizer *)gesture {
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
        case UIGestureRecognizerStateChanged:
            break;
        
        case UIGestureRecognizerStateEnded:
        default:
            // Ignore recognition failure and other states
            lastScrollTranslation = CGPointMake(0, 0);
            return;
    }
    
    // Using velocityInView is 0 for discrete scroll events
    // when scrolling very slowly, but translationInView does work.
    CGPoint currentScrollTranslation = [gesture translationInView:self];
    
    {
        short translationDeltaY = currentScrollTranslation.y - lastScrollTranslation.y;
        if (translationDeltaY != 0) {
            InputPreferencesSendScroll(translationDeltaY > 0 ? 120 : -120);
        }
    }

    {
        short translationDeltaX = currentScrollTranslation.x - lastScrollTranslation.x;
        if (translationDeltaX != 0) {
            // Direction is reversed from vertical scrolling
            InputPreferencesSendHScroll(translationDeltaX < 0 ? 120 : -120);
        }
    }
    
    lastScrollTranslation = currentScrollTranslation;
}

#endif

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (@available(iOS 13.0, *)) {
        // Disable the 3 finger tap gestures that trigger the copy/paste/undo toolbar on iOS 13+
        return gestureRecognizer.name == nil || ![gestureRecognizer.name hasPrefix:@"kbProductivity."];
    }
    else {
        return YES;
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    // This method is called when the "Return" key is pressed.
    LiSendKeyboardEvent(0x0d, KEY_ACTION_DOWN, 0);
    usleep(50 * 1000);
    LiSendKeyboardEvent(0x0d, KEY_ACTION_UP, 0);
#if !TARGET_OS_TV
    [self releaseLatchedModifiersAfterTyping];
#endif
    return NO;
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
#if !TARGET_OS_TV
    // Released through the bar's queue, so they can't overtake presses still waiting there
    [keyboardBar releaseAll];
    for (NSNumber* keyCode in [keysDown copy]) {
        [self sendBarKey:keyCode.shortValue down:NO];
    }
#endif
}

- (void)onKeyboardPressed:(UITextField *)textField {
    NSString* inputText = textField.text;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        // If the text became empty, we know the user pressed the backspace key.
        if ([inputText isEqual:@""]) {
            LiSendKeyboardEvent(0x08, KEY_ACTION_DOWN, 0);
            usleep(50 * 1000);
            LiSendKeyboardEvent(0x08, KEY_ACTION_UP, 0);
        } else {
            // Character 0 will be our known sentinel value
            
            // Check if any characters exist which can't be represented in a basic key event
            for (int i = 1; i < [inputText length]; i++) {
                struct KeyEvent event = [KeyboardSupport translateKeyEvent:[inputText characterAtIndex:i] withModifierFlags:0];
                if (event.keycode == 0) {
                    // We found an unknown key, so send the entire string as UTF-8
                    const char* utf8String = [inputText UTF8String];
                    
                    // Skip the first character which is our sentinel
                    LiSendUtf8TextEvent(utf8String + 1, (int)strlen(utf8String) - 1);
                    return;
                }
            }
            
            // We didn't find any unknown characters, so send them all as basic key events
            for (int i = 1; i < [inputText length]; i++) {
                struct KeyEvent event = [KeyboardSupport translateKeyEvent:[inputText characterAtIndex:i] withModifierFlags:0];
                assert(event.keycode != 0);
                [self sendLowLevelEvent:event];
            }
        }
    });
    
#if !TARGET_OS_TV
    [self releaseLatchedModifiersAfterTyping];
#endif

    // Reset text field back to known state
    textField.text = @"0";
    
    // Move the insertion point back to the end of the text box
    UITextRange *textRange = [textField textRangeFromPosition:textField.endOfDocument toPosition:textField.endOfDocument];
    [textField setSelectedTextRange:textRange];
}

- (void)specialCharPressed:(UIKeyCommand *)cmd {
    struct KeyEvent event = [KeyboardSupport translateKeyEvent:0x20 withModifierFlags:[cmd modifierFlags]];
    event.keycode = [[dictCodes valueForKey:[cmd input]] intValue];
    [self sendLowLevelEvent:event];
}

- (void)keyPressed:(UIKeyCommand *)cmd {
    struct KeyEvent event = [KeyboardSupport translateKeyEvent:[[cmd input] characterAtIndex:0] withModifierFlags:[cmd modifierFlags]];
    [self sendLowLevelEvent:event];
}

- (void)sendLowLevelEvent:(struct KeyEvent)event {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        // When we want to send a modified key (like uppercase letters) we need to send the
        // modifier ("shift") seperately from the key itself.
        if (event.modifier != 0) {
            LiSendKeyboardEvent(event.modifierKeycode, KEY_ACTION_DOWN, event.modifier);
        }
        // Let the host know these are not (necessarily) normalized to US English scancodes
        LiSendKeyboardEvent2(event.keycode, KEY_ACTION_DOWN, event.modifier, SS_KBE_FLAG_NON_NORMALIZED);
        usleep(50 * 1000);
        LiSendKeyboardEvent2(event.keycode, KEY_ACTION_UP, event.modifier, SS_KBE_FLAG_NON_NORMALIZED);
        if (event.modifier != 0) {
            LiSendKeyboardEvent(event.modifierKeycode, KEY_ACTION_UP, event.modifier);
        }
    });
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

// Becoming first responder before the view is in a window doesn't stick, which leaves the
// keyboard with no target on the Mac
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window != nil) {
        [self becomeFirstResponder];
    }
}

- (void)capturedShortcut:(UIKeyCommand *)cmd {
    if (!self.inputPaused) {
        [KeyboardSupport sendKeyCommand:cmd];
    }
}

// System shortcuts that would otherwise leave the stream, sent to the PC instead
- (void)addCapturedShortcuts:(NSMutableArray<UIKeyCommand *> *)commands {
#if !TARGET_OS_TV
    if (!InputPreferencesCaptureSystemShortcuts()) {
        return;
    }
    NSArray* shortcuts = @[
        @[@" ", @(UIKeyModifierCommand)],
        @[@"h", @(UIKeyModifierCommand)],
        @[@"m", @(UIKeyModifierCommand)],
        @[@"q", @(UIKeyModifierCommand)],
        @[@"w", @(UIKeyModifierCommand)],
        @[@"3", @(UIKeyModifierCommand | UIKeyModifierShift)],
        @[@"4", @(UIKeyModifierCommand | UIKeyModifierShift)],
        @[@"5", @(UIKeyModifierCommand | UIKeyModifierShift)],
        @[@"d", @(UIKeyModifierCommand | UIKeyModifierAlternate)],
        @[@"a", @(UIKeyModifierCommand | UIKeyModifierShift)],
    ];
    for (NSArray* shortcut in shortcuts) {
        UIKeyCommand* command = [UIKeyCommand keyCommandWithInput:shortcut[0]
                                                    modifierFlags:[shortcut[1] integerValue]
                                                           action:@selector(capturedShortcut:)];
        command.wantsPriorityOverSystemBehavior = YES;
        [commands addObject:command];
    }
#endif
}

- (NSArray<UIKeyCommand *> *)keyCommands
{
    NSString *charset = @"qwertyuiopasdfghjklzxcvbnm1234567890\t§[]\\'\"/.,`<>-´ç+`¡'º;ñ= ";
    
    NSMutableArray<UIKeyCommand *> * commands = [NSMutableArray<UIKeyCommand *> array];
    dictCodes = [[NSDictionary alloc] initWithObjectsAndKeys: [NSNumber numberWithInt: 0x0d], @"\r", [NSNumber numberWithInt: 0x08], @"\b", [NSNumber numberWithInt: 0x1b], UIKeyInputEscape, [NSNumber numberWithInt: 0x28], UIKeyInputDownArrow, [NSNumber numberWithInt: 0x26], UIKeyInputUpArrow, [NSNumber numberWithInt: 0x25], UIKeyInputLeftArrow, [NSNumber numberWithInt: 0x27], UIKeyInputRightArrow, nil];
    
    [charset enumerateSubstringsInRange:NSMakeRange(0, charset.length)
                                options:NSStringEnumerationByComposedCharacterSequences
                             usingBlock:^(NSString *substring, NSRange substringRange, NSRange enclosingRange, BOOL *stop) {
                                 [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:0 action:@selector(keyPressed:)]];
                                 [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:UIKeyModifierShift action:@selector(keyPressed:)]];
                                 [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:UIKeyModifierControl action:@selector(keyPressed:)]];
                                 [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:UIKeyModifierAlternate action:@selector(keyPressed:)]];
                             }];
    
    for (NSString *c in [dictCodes keyEnumerator]) {
        [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                modifierFlags:0
                                                       action:@selector(specialCharPressed:)]];
        [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                modifierFlags:UIKeyModifierShift
                                                       action:@selector(specialCharPressed:)]];
        [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                modifierFlags:UIKeyModifierShift | UIKeyModifierAlternate
                                                       action:@selector(specialCharPressed:)]];
        [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                modifierFlags:UIKeyModifierShift | UIKeyModifierControl
                                                       action:@selector(specialCharPressed:)]];
        [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                modifierFlags:UIKeyModifierControl
                                                       action:@selector(specialCharPressed:)]];
        [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                modifierFlags:UIKeyModifierControl | UIKeyModifierAlternate
                                                       action:@selector(specialCharPressed:)]];
        [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                modifierFlags:UIKeyModifierAlternate
                                                       action:@selector(specialCharPressed:)]];
    }
    
    [self addCapturedShortcuts:commands];
    return commands;
}

- (void)connectedStateDidChangeWithIdentifier:(NSUUID * _Nonnull)identifier isConnected:(BOOL)isConnected {
    NSLog(@"Citrix X1 mouse state change: %@ -> %s",
          identifier, isConnected ? "connected" : "disconnected");
}

- (void)mouseDidMoveWithIdentifier:(NSUUID * _Nonnull)identifier deltaX:(int16_t)deltaX deltaY:(int16_t)deltaY {
    accumulatedMouseDeltaX += deltaX / X1_MOUSE_SPEED_DIVISOR;
    accumulatedMouseDeltaY += deltaY / X1_MOUSE_SPEED_DIVISOR;
    
    short shortX = (short)accumulatedMouseDeltaX;
    short shortY = (short)accumulatedMouseDeltaY;
    
    if (shortX == 0 && shortY == 0) {
        return;
    }
    
    LiSendMouseMoveEvent(shortX, shortY);
    
    accumulatedMouseDeltaX -= shortX;
    accumulatedMouseDeltaY -= shortY;
}

- (int) buttonFromX1ButtonCode:(enum X1MouseButton)button {
    switch (button) {
        case X1MouseButtonLeft:
            return BUTTON_LEFT;
        case X1MouseButtonRight:
            return BUTTON_RIGHT;
        case X1MouseButtonMiddle:
            return BUTTON_MIDDLE;
        default:
            return -1;
    }
}

- (void)mouseDownWithIdentifier:(NSUUID * _Nonnull)identifier button:(enum X1MouseButton)button {
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, [self buttonFromX1ButtonCode:button]);
}

- (void)mouseUpWithIdentifier:(NSUUID * _Nonnull)identifier button:(enum X1MouseButton)button {
    LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, [self buttonFromX1ButtonCode:button]);
}

- (void)wheelDidScrollWithIdentifier:(NSUUID * _Nonnull)identifier deltaZ:(int8_t)deltaZ {
    InputPreferencesSendScroll(deltaZ * 120);
}

#if !TARGET_OS_TV
- (BOOL)isMultipleTouchEnabled {
    return YES;
}
#endif

@end
