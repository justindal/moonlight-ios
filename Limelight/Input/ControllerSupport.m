//
//  ControllerSupport.m
//  Moonlight
//
//  Created by Cameron Gutman on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "ControllerSupport.h"
#import "Controller.h"

#import "OnScreenControls.h"

#import "DataManager.h"
#include "Limelight.h"
#import "InputPreferences.h"

#include <stdatomic.h>

@import GameController;
@import AudioToolbox;

static const double MOUSE_SPEED_DIVISOR = 1.25;

// Sunshine takes up to 16 gamepads, one bit each in the active gamepad mask
#define MAX_HOST_GAMEPADS 16

#define EMULATING_SELECT     0x1
#define EMULATING_SPECIAL    0x2

// Controllers without Select or Guide get them from Start and a shoulder button
#define SELECT_COMBO                        (PLAY_FLAG | LB_FLAG)
#define SPECIAL_COMBO                       (PLAY_FLAG | BACK_FLAG)
#define SPECIAL_COMBO_WITH_EMULATED_SELECT  (PLAY_FLAG | RB_FLAG)

// Start+Select+L1+R1 opens the stream menu
#define MENU_COMBO (PLAY_FLAG | BACK_FLAG | LB_FLAG | RB_FLAG)

#define MAX_MAGNITUDE(x, y) (abs(x) > abs(y) ? (x) : (y))

@implementation ControllerSupport {
    BOOL _receivedMouseButtonEvents;
    id _controllerConnectObserver;
    id _controllerDisconnectObserver;
    id _mouseConnectObserver;
    id _mouseDisconnectObserver;
    id _keyboardConnectObserver;
    id _keyboardDisconnectObserver;

    // Controller callbacks and everything sent to the host for gamepads run here, one at a time and
    // off the main thread, so a busy UI can't hold input back or reorder it
    dispatch_queue_t _inputQueue;

    // Guards _controllers and _controllerNumbers, which the main thread, the input queue and the
    // connection's callbacks all use
    NSLock *_controllersLock;
    NSMutableDictionary<NSNumber*, Controller*> *_controllers;
    uint16_t _controllerNumbers;

    id<ControllerSupportDelegate> _delegate;

    float accumulatedDeltaX;
    float accumulatedDeltaY;
    float accumulatedScrollX;
    float accumulatedScrollY;
    // GCMouse buttons the PC has seen pressed, by 1 << BUTTON_*
    int _mouseButtonsDown;

    OnScreenControls *_osc;
    Controller *_oscController;

    bool _oscEnabled;
    bool _multiController;
    bool _swapABXYButtons;
    // Where each button bit goes, from the Controller Buttons setting
    uint32_t _buttonRemap[32];
    BOOL _hasButtonRemap;

    // Input queue only: whether the host can take input, what it last got and how much
    BOOL _connected;
    BOOL _announcedSingleGamepad;
    controller_state_t _lastSent[MAX_HOST_GAMEPADS];
    BOOL _hasSent[MAX_HOST_GAMEPADS];
    int _sentCount[MAX_HOST_GAMEPADS];
    BOOL _loggedSendFailure;

    // Controller mouse mode. The timer runs on the main thread, the buttons on the input queue.
    NSTimer* _mouseModeTimer;
    int _mouseModeButtons;
    // With several pads, the one last used drives the mouse, so an idle one can't cancel it
    __weak Controller* _mouseModeDriver;
    _Atomic(int16_t) _mouseStickX;
    _Atomic(int16_t) _mouseStickY;
    _Atomic(int16_t) _scrollStickY;
    float _mouseRemainderX, _mouseRemainderY;
}

@synthesize inputPaused = _inputPaused;
@synthesize mouseMode = _mouseMode;

#pragma mark - Controller lookup

-(Controller*) controllerForSlot:(NSUInteger)slot
{
    [_controllersLock lock];
    Controller* controller = _controllers[@(slot)];
    [_controllersLock unlock];
    return controller;
}

// Finds a gamepad's slot by the gamepad itself. Its playerIndex only sets the light, and since
// iOS 26 the system can change it while the app's controller navigation is on.
-(Controller*) controllerForGamepad:(GCController*)gamepad
{
    Controller* found = nil;
    [_controllersLock lock];
    for (Controller* controller in _controllers.allValues) {
        if (controller.gamepad == gamepad) {
            found = controller;
            break;
        }
    }
    [_controllersLock unlock];
    return found;
}

// Physical gamepads in slot order
-(NSArray<Controller*>*) gamepads
{
    [_controllersLock lock];
    NSArray<Controller*>* gamepads = [_controllers.allValues sortedArrayUsingComparator:^NSComparisonResult(Controller* a, Controller* b) {
        return a.playerIndex < b.playerIndex ? NSOrderedAscending : (a.playerIndex > b.playerIndex ? NSOrderedDescending : NSOrderedSame);
    }];
    [_controllersLock unlock];
    return gamepads;
}

-(uint16_t) getActiveGamepadMask
{
    [_controllersLock lock];
    uint16_t numbers = _controllerNumbers;
    [_controllersLock unlock];

    // Without multiple controllers, player 1 is always there, since some games don't handle it going away
    return (_multiController ? numbers : 1) | (_oscEnabled ? 1 : 0);
}

// Which gamepad the host sees this controller as
-(uint8_t) hostNumberForController:(Controller*)controller
{
    return _multiController ? (uint8_t)controller.playerIndex : 0;
}

#pragma mark - Host callbacks

// The controllers the host means by this gamepad number. Without multiple controllers, that's all of them.
-(NSArray<Controller*>*) controllersForHostNumber:(uint16_t)controllerNumber
{
    if (!_multiController) {
        return controllerNumber == 0 ? [self gamepads] : @[];
    }
    Controller* controller = [self controllerForSlot:controllerNumber];
    return controller != nil ? @[controller] : @[];
}

-(void) rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor
{
    for (Controller* controller in [self controllersForHostNumber:controllerNumber]) {
        [controller.lowFreqMotor setMotorAmplitude:lowFreqMotor];
        [controller.highFreqMotor setMotorAmplitude:highFreqMotor];
    }
}

-(void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger
{
    for (Controller* controller in [self controllersForHostNumber:controllerNumber]) {
        [controller.leftTriggerMotor setMotorAmplitude:leftTrigger];
        [controller.rightTriggerMotor setMotorAmplitude:rightTrigger];
    }
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz
{
    // Only one controller's sensors can stand for a gamepad on the host
    Controller* controller = [self controllersForHostNumber:controllerNumber].firstObject;
    if (controller == nil || controller.gamepad.motion == nil) {
        return;
    }

    switch (motionType) {
        case LI_MOTION_TYPE_ACCEL:
            [controller.accelTimer invalidate];
            controller.accelTimer = nil;

            if (reportRateHz && controller.gamepad.motion.hasGravityAndUserAcceleration) {
                // Reset the last motion sample
                GCAcceleration emptyAccelSample = {};
                controller.lastAccelSample = emptyAccelSample;

                dispatch_sync(dispatch_get_main_queue(), ^{
                    controller.accelTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / reportRateHz repeats:YES block:^(NSTimer *timer) {
                        // Don't send duplicate samples
                        GCAcceleration lastAccelSample = controller.lastAccelSample;
                        GCAcceleration accelSample = controller.gamepad.motion.acceleration;
                        if (memcmp(&accelSample, &lastAccelSample, sizeof(accelSample)) == 0) {
                            return;
                        }
                        controller.lastAccelSample = accelSample;

                        // Convert g to m/s^2
                        LiSendControllerMotionEvent((uint8_t)controllerNumber,
                                                    LI_MOTION_TYPE_ACCEL,
                                                    accelSample.x * -9.80665f,
                                                    accelSample.y * -9.80665f,
                                                    accelSample.z * -9.80665f);
                    }];
                });
            }
            break;

        case LI_MOTION_TYPE_GYRO:
            [controller.gyroTimer invalidate];
            controller.gyroTimer = nil;

            if (reportRateHz && controller.gamepad.motion.hasRotationRate) {
                // Reset the last motion sample
                GCRotationRate emptyGyroSample = {};
                controller.lastGyroSample = emptyGyroSample;

                dispatch_sync(dispatch_get_main_queue(), ^{
                    controller.gyroTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / reportRateHz repeats:YES block:^(NSTimer *timer) {
                        // Don't send duplicate samples
                        GCRotationRate lastGyroSample = controller.lastGyroSample;
                        GCRotationRate gyroSample = controller.gamepad.motion.rotationRate;
                        if (memcmp(&gyroSample, &lastGyroSample, sizeof(gyroSample)) == 0) {
                            return;
                        }
                        controller.lastGyroSample = gyroSample;

                        // Convert rad/s to deg/s
                        LiSendControllerMotionEvent((uint8_t)controllerNumber,
                                                    LI_MOTION_TYPE_GYRO,
                                                    gyroSample.x * 57.2957795f,
                                                    gyroSample.z * 57.2957795f,
                                                    gyroSample.y * -57.2957795f);
                    }];
                });
            }
            break;
    }

    // Set the motion sensor state if they require manual activation
    if (controller.gamepad.motion.sensorsRequireManualActivation) {
        controller.gamepad.motion.sensorsActive = controller.gyroTimer != nil || controller.accelTimer != nil;
    }
}

-(void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b
{
    for (Controller* controller in [self controllersForHostNumber:controllerNumber]) {
        if (controller.gamepad.light != nil) {
            controller.gamepad.light.color = [[GCColor alloc] initWithRed:(r / 255.0f) green:(g / 255.0f) blue:(b / 255.0f)];
        }
    }
}

// Applies one DualSense trigger effect, as Sunshine forwards it from the game.
// The payload follows the DualSense output report: zones are 10 trigger
// positions, and zone strengths are packed 3 bits each.
static void applyTriggerEffect(GCDualSenseAdaptiveTrigger* trigger, uint8_t type, const uint8_t* p)
{
    uint16_t activeZones = p[0] | (p[1] << 8);
    uint32_t zoneValues = p[2] | (p[3] << 8) | (p[4] << 16) | ((uint32_t)p[5] << 24);

    switch (type) {
        case 0x01: // Simple feedback: start position, strength
            [trigger setModeFeedbackWithStartPosition:p[0] / 255.0f resistiveStrength:p[1] / 255.0f];
            break;
        case 0x02: // Simple weapon: start, end, strength
            [trigger setModeWeaponWithStartPosition:p[0] / 255.0f endPosition:p[1] / 255.0f resistiveStrength:p[2] / 255.0f];
            break;
        case 0x06: // Simple vibration: frequency, amplitude, start position
            [trigger setModeVibrationWithStartPosition:p[2] / 255.0f amplitude:p[1] / 255.0f frequency:p[0] / 255.0f];
            break;
        case 0x21: { // Feedback by zone
            GCDualSenseAdaptiveTriggerPositionalResistiveStrengths strengths = {0};
            for (int zone = 0; zone < 10; zone++) {
                if (activeZones & (1 << zone)) {
                    strengths.values[zone] = (((zoneValues >> (zone * 3)) & 7) + 1) / 8.0f;
                }
            }
            [trigger setModeFeedbackWithResistiveStrengths:strengths];
            break;
        }
        case 0x25: { // Weapon: the lowest and highest set zones are the start and end
            int start = -1, end = -1;
            for (int zone = 0; zone < 10; zone++) {
                if (activeZones & (1 << zone)) {
                    if (start < 0) start = zone;
                    end = zone;
                }
            }
            if (start < 0 || end <= start) {
                [trigger setModeOff];
                break;
            }
            [trigger setModeWeaponWithStartPosition:start / 9.0f endPosition:end / 9.0f resistiveStrength:((p[2] & 7) + 1) / 8.0f];
            break;
        }
        case 0x26: { // Vibration by zone, with the frequency in byte 8
            GCDualSenseAdaptiveTriggerPositionalAmplitudes amplitudes = {0};
            for (int zone = 0; zone < 10; zone++) {
                if (activeZones & (1 << zone)) {
                    amplitudes.values[zone] = (((zoneValues >> (zone * 3)) & 7) + 1) / 8.0f;
                }
            }
            [trigger setModeVibrationWithAmplitudes:amplitudes frequency:p[8] / 255.0f];
            break;
        }
        default:
            // Off (0x05), and effects the system can't play, such as bow and galloping
            [trigger setModeOff];
            break;
    }
}

-(void) setAdaptiveTriggers:(uint16_t)controllerNumber eventFlags:(uint8_t)eventFlags typeLeft:(uint8_t)typeLeft typeRight:(uint8_t)typeRight left:(NSData*)left right:(NSData*)right
{
    // The payloads are the DualSense's own trigger effect bytes, which Sunshine passes through
    // like Moonlight Qt's SDL_GameControllerSendEffect path expects
    if (left.length < DS_EFFECT_PAYLOAD_SIZE || right.length < DS_EFFECT_PAYLOAD_SIZE) {
        return;
    }
    NSArray<Controller*>* controllers = [self controllersForHostNumber:controllerNumber];
    dispatch_async(dispatch_get_main_queue(), ^{
        for (Controller* controller in controllers) {
            if (![controller.gamepad.extendedGamepad isKindOfClass:[GCDualSenseGamepad class]]) {
                continue;
            }
            GCDualSenseGamepad* gamepad = (GCDualSenseGamepad*)controller.gamepad.extendedGamepad;
            if (eventFlags & DS_EFFECT_LEFT_TRIGGER) {
                applyTriggerEffect(gamepad.leftTrigger, typeLeft, left.bytes);
            }
            if (eventFlags & DS_EFFECT_RIGHT_TRIGGER) {
                applyTriggerEffect(gamepad.rightTrigger, typeRight, right.bytes);
            }
        }
    });
}

-(void) resetAdaptiveTriggers:(Controller*)controller
{
    if ([controller.gamepad.extendedGamepad isKindOfClass:[GCDualSenseGamepad class]]) {
        GCDualSenseGamepad* gamepad = (GCDualSenseGamepad*)controller.gamepad.extendedGamepad;
        [gamepad.leftTrigger setModeOff];
        [gamepad.rightTrigger setModeOff];
    }
}

#pragma mark - On-screen controls

// The on-screen controls change their state with these on the main thread, then call updateFinished

-(void) updateLeftStick:(Controller*)controller x:(short)x y:(short)y
{
    @synchronized(controller) {
        controller.lastLeftStickX = x;
        controller.lastLeftStickY = y;
    }
}

-(void) updateRightStick:(Controller*)controller x:(short)x y:(short)y
{
    @synchronized(controller) {
        controller.lastRightStickX = x;
        controller.lastRightStickY = y;
    }
}

-(void) updateLeftTrigger:(Controller*)controller left:(unsigned char)left
{
    @synchronized(controller) {
        controller.lastLeftTrigger = left;
    }
}

-(void) updateRightTrigger:(Controller*)controller right:(unsigned char)right
{
    @synchronized(controller) {
        controller.lastRightTrigger = right;
    }
}

-(void) setButtonFlag:(Controller*)controller flags:(int)flags
{
    @synchronized(controller) {
        controller.lastButtonFlags |= flags;
    }
}

-(void) clearButtonFlag:(Controller*)controller flags:(int)flags
{
    @synchronized(controller) {
        controller.lastButtonFlags &= ~flags;
    }
}

-(void) updateFinished:(Controller*)controller
{
    BOOL menuRequested = NO;
    @synchronized(controller) {
        if ((uint32_t)controller.lastButtonFlags == MENU_COMBO) {
            controller.lastButtonFlags = 0;
            menuRequested = YES;
        }
    }
    
    dispatch_async(_inputQueue, ^{
        [self sendController:controller];
    });
    
    if (menuRequested) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_delegate streamExitRequested];
        });
    }
}

-(Controller*) getOscController
{
    return _oscController;
}

#pragma mark - Reading gamepads

static int16_t stickValue(float value)
{
    return (int16_t)(value * 0x7FFE);
}

static uint8_t triggerValue(float value)
{
    return (uint8_t)(value * 0xFF);
}

// Reads everything a gamepad has into Moonlight's buttons, sticks and triggers
static void resetControllerState(Controller* controller)
{
    @synchronized(controller) {
        controller.lastButtonFlags = 0;
        controller.lastLeftTrigger = controller.lastRightTrigger = 0;
        controller.lastLeftStickX = controller.lastLeftStickY = 0;
        controller.lastRightStickX = controller.lastRightStickY = 0;
    }
}

static controller_state_t readGamepad(GCExtendedGamepad* pad, BOOL swapABXY)
{
    controller_state_t state = {0};
    uint32_t buttons = 0;

    if (pad.buttonA.pressed) buttons |= swapABXY ? B_FLAG : A_FLAG;
    if (pad.buttonB.pressed) buttons |= swapABXY ? A_FLAG : B_FLAG;
    if (pad.buttonX.pressed) buttons |= swapABXY ? Y_FLAG : X_FLAG;
    if (pad.buttonY.pressed) buttons |= swapABXY ? X_FLAG : Y_FLAG;

    if (pad.dpad.up.pressed) buttons |= UP_FLAG;
    if (pad.dpad.down.pressed) buttons |= DOWN_FLAG;
    if (pad.dpad.left.pressed) buttons |= LEFT_FLAG;
    if (pad.dpad.right.pressed) buttons |= RIGHT_FLAG;

    if (pad.leftShoulder.pressed) buttons |= LB_FLAG;
    if (pad.rightShoulder.pressed) buttons |= RB_FLAG;
    if (pad.leftThumbstickButton.pressed) buttons |= LS_CLK_FLAG;
    if (pad.rightThumbstickButton.pressed) buttons |= RS_CLK_FLAG;

    // Older controllers without Select report Start only as a Pause press, handled separately
    if (pad.buttonOptions != nil) {
        if (pad.buttonOptions.pressed) buttons |= BACK_FLAG;
        if (pad.buttonMenu.pressed) buttons |= PLAY_FLAG;
    }
    if (pad.buttonHome.pressed) buttons |= SPECIAL_FLAG;

    GCPhysicalInputProfile* profile = pad.controller.physicalInputProfile;
    if (profile.buttons[GCInputXboxPaddleOne].pressed) buttons |= PADDLE1_FLAG;
    if (profile.buttons[GCInputXboxPaddleTwo].pressed) buttons |= PADDLE2_FLAG;
    if (profile.buttons[GCInputXboxPaddleThree].pressed) buttons |= PADDLE3_FLAG;
    if (profile.buttons[GCInputXboxPaddleFour].pressed) buttons |= PADDLE4_FLAG;
    if (profile.buttons[GCInputButtonShare].pressed) buttons |= MISC_FLAG;
    if (profile.buttons[GCInputDualShockTouchpadButton].pressed) buttons |= TOUCHPAD_FLAG;

    state.buttons = buttons;
    state.leftTrigger = triggerValue(pad.leftTrigger.value);
    state.rightTrigger = triggerValue(pad.rightTrigger.value);
    state.leftStickX = stickValue(pad.leftThumbstick.xAxis.value);
    state.leftStickY = stickValue(pad.leftThumbstick.yAxis.value);
    state.rightStickX = stickValue(pad.rightThumbstick.xAxis.value);
    state.rightStickY = stickValue(pad.rightThumbstick.yAxis.value);
    return state;
}

// Turns Start+L1 into Select and Start+R1 or Start+Select into Guide on controllers without them.
// The emulated button lasts while both are held. The one still held after that stays quiet until
// it's released, so letting go of a combo never presses Start on its own.
static uint32_t applyButtonCombos(Controller* controller, uint32_t physical)
{
    int supported = controller.supportedEmulationFlags;
    int emulating = controller.emulatingButtonFlags;
    uint32_t suppressed = controller.suppressedButtons;
    uint32_t specialCombo = (supported & EMULATING_SELECT) ? SPECIAL_COMBO_WITH_EMULATED_SELECT : SPECIAL_COMBO;

    if ((emulating & EMULATING_SELECT) && (physical & SELECT_COMBO) != SELECT_COMBO) {
        emulating &= ~EMULATING_SELECT;
        suppressed |= SELECT_COMBO;
    }
    if ((emulating & EMULATING_SPECIAL) && (physical & specialCombo) != specialCombo) {
        emulating &= ~EMULATING_SPECIAL;
        suppressed |= specialCombo;
    }

    // Released buttons are no longer held back
    suppressed &= physical;

    if ((supported & EMULATING_SELECT) && !(emulating & EMULATING_SELECT) &&
        (physical & SELECT_COMBO) == SELECT_COMBO && !(suppressed & SELECT_COMBO)) {
        emulating |= EMULATING_SELECT;
    }
    if ((supported & EMULATING_SPECIAL) && !(emulating & EMULATING_SPECIAL) &&
        (physical & specialCombo) == specialCombo && !(suppressed & specialCombo)) {
        emulating |= EMULATING_SPECIAL;
    }

    uint32_t buttons = physical & ~suppressed;
    if (emulating & EMULATING_SELECT) {
        buttons = (buttons & ~SELECT_COMBO) | BACK_FLAG;
    }
    if (emulating & EMULATING_SPECIAL) {
        buttons = (buttons & ~specialCombo) | SPECIAL_FLAG;
    }

    controller.emulatingButtonFlags = emulating;
    controller.suppressedButtons = suppressed;
    return buttons;
}

// Input queue only. Reads a gamepad's state and sends it on.
-(void) gamepadChanged:(Controller*)controller
{
    GCExtendedGamepad* pad = controller.gamepad.extendedGamepad;
    if (pad == nil) {
        return;
    }

    controller_state_t state = readGamepad(pad, _swapABXYButtons);
    BOOL menuRequested = NO;

    @synchronized(controller) {
        uint32_t physical = state.buttons | controller.pulsedButtons;

        if (physical == MENU_COMBO && (controller.suppressedButtons & MENU_COMBO) == 0) {
            // The game sees the buttons let go, and they stay that way until they're released
            menuRequested = YES;
            controller.suppressedButtons |= physical;
            controller.emulatingButtonFlags = 0;
        }

        controller.lastButtonFlags = applyButtonCombos(controller, physical);
        controller.lastLeftTrigger = state.leftTrigger;
        controller.lastRightTrigger = state.rightTrigger;
        controller.lastLeftStickX = state.leftStickX;
        controller.lastLeftStickY = state.leftStickY;
        controller.lastRightStickX = state.rightStickX;
        controller.lastRightStickY = state.rightStickY;
    }

    if ([self ensureAnnounced:controller]) {
        GCPhysicalInputProfile* profile = controller.gamepad.physicalInputProfile;
        if (profile.dpads[GCInputDualShockTouchpadOne]) {
            [self handleControllerTouchpad:controller touch:profile.dpads[GCInputDualShockTouchpadOne] index:0];
        }
        if (profile.dpads[GCInputDualShockTouchpadTwo]) {
            [self handleControllerTouchpad:controller touch:profile.dpads[GCInputDualShockTouchpadTwo] index:1];
        }
    }

    [self sendController:controller];

    if (menuRequested) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_delegate streamExitRequested];
        });
    }
}

-(void) handleControllerTouchpad:(Controller*)controller touch:(GCControllerDirectionPad*)touch index:(int)index
{
    controller_touch_context_t context = index == 0 ? controller.primaryTouch : controller.secondaryTouch;
    uint8_t number = [self hostNumberForController:controller];

    // This magic is courtesy of SDL
    float normalizedX = (1.0f + touch.xAxis.value) * 0.5f;
    float normalizedY = 1.0f - (1.0f + touch.yAxis.value) * 0.5f;

    // If we went from a touch to no touch, generate a touch up event
    if ((context.lastX || context.lastY) && (!touch.xAxis.value && !touch.yAxis.value)) {
        LiSendControllerTouchEvent(number, LI_TOUCH_EVENT_UP, index, normalizedX, normalizedY, 1.0f);
    }
    else if (touch.xAxis.value || touch.yAxis.value) {
        // If we went from no touch to a touch, generate a touch down event
        if (!context.lastX && !context.lastY) {
            LiSendControllerTouchEvent(number, LI_TOUCH_EVENT_DOWN, index, normalizedX, normalizedY, 1.0f);
        }
        else if (context.lastX != touch.xAxis.value || context.lastY != touch.yAxis.value) {
            // Otherwise it's just a move
            LiSendControllerTouchEvent(number, LI_TOUCH_EVENT_MOVE, index, normalizedX, normalizedY, 1.0f);
        }
    }

    // We have to assign the whole struct because this is a property rather than a standard
    // field that we could modify through a pointer.
    controller_touch_context_t updated = { touch.xAxis.value, touch.yAxis.value };
    if (index == 0) {
        controller.primaryTouch = updated;
    }
    else {
        controller.secondaryTouch = updated;
    }
}

#pragma mark - Announcing gamepads to the host

// What the host should emulate for this controller
-(void) describeController:(Controller*)limeController type:(uint8_t*)typeOut capabilities:(uint16_t*)capabilitiesOut buttons:(uint32_t*)buttonsOut
{
    GCController* controller = limeController.gamepad;
    GCExtendedGamepad* pad = controller.extendedGamepad;

    if (pad == nil) {
        // The on-screen controls: an Xbox layout without rumble or sensors
        *typeOut = LI_CTYPE_XBOX;
        *capabilitiesOut = 0;
        *buttonsOut = PLAY_FLAG | BACK_FLAG | UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG |
                      LB_FLAG | RB_FLAG | LS_CLK_FLAG | RS_CLK_FLAG | A_FLAG | B_FLAG | X_FLAG | Y_FLAG;
        return;
    }

    uint8_t type = LI_CTYPE_UNKNOWN;
    uint16_t capabilities = 0;

    // Every extended gamepad has these
    uint32_t buttons = PLAY_FLAG | A_FLAG | B_FLAG | X_FLAG | Y_FLAG |
                       UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG | LB_FLAG | RB_FLAG;
    if (pad.leftThumbstickButton != nil) buttons |= LS_CLK_FLAG;
    if (pad.rightThumbstickButton != nil) buttons |= RS_CLK_FLAG;

    // Emulated Select and Guide reach the host too
    if (pad.buttonOptions != nil || (limeController.supportedEmulationFlags & EMULATING_SELECT)) buttons |= BACK_FLAG;
    if (pad.buttonHome != nil || (limeController.supportedEmulationFlags & EMULATING_SPECIAL)) buttons |= SPECIAL_FLAG;

    GCPhysicalInputProfile* profile = controller.physicalInputProfile;
    if (profile.buttons[GCInputXboxPaddleOne]) buttons |= PADDLE1_FLAG;
    if (profile.buttons[GCInputXboxPaddleTwo]) buttons |= PADDLE2_FLAG;
    if (profile.buttons[GCInputXboxPaddleThree]) buttons |= PADDLE3_FLAG;
    if (profile.buttons[GCInputXboxPaddleFour]) buttons |= PADDLE4_FLAG;
    if (profile.buttons[GCInputButtonShare]) buttons |= MISC_FLAG;
    if (profile.buttons[GCInputDualShockTouchpadButton]) buttons |= TOUCHPAD_FLAG;
    if (profile.dpads[GCInputDualShockTouchpadOne]) capabilities |= LI_CCAP_TOUCHPAD;

    if (pad.leftTrigger.isAnalog && pad.rightTrigger.isAnalog) {
        capabilities |= LI_CCAP_ANALOG_TRIGGERS;
    }

    if ([pad isKindOfClass:[GCXboxGamepad class]]) {
        type = LI_CTYPE_XBOX;
    }
    else if ([pad isKindOfClass:[GCDualShockGamepad class]] || [pad isKindOfClass:[GCDualSenseGamepad class]]) {
        type = LI_CTYPE_PS;
    }

    if ([controller.haptics.supportedLocalities containsObject:GCHapticsLocalityHandles]) {
        capabilities |= LI_CCAP_RUMBLE;
    }
    if ([controller.haptics.supportedLocalities containsObject:GCHapticsLocalityTriggers]) {
        capabilities |= LI_CCAP_TRIGGER_RUMBLE;
    }
    if (controller.motion.hasGravityAndUserAcceleration) {
        capabilities |= LI_CCAP_ACCEL;
    }
    if (controller.motion.hasRotationRate) {
        capabilities |= LI_CCAP_GYRO;
    }
    if (controller.light != nil) {
        capabilities |= LI_CCAP_RGB_LED;
    }
    if (controller.battery != nil) {
        capabilities |= LI_CCAP_BATTERY_STATE;
    }

    *typeOut = type;
    *capabilitiesOut = capabilities;
    *buttonsOut = buttons;
}

// Input queue only
-(BOOL) announceController:(Controller*)controller asNumber:(uint8_t)number
{
    uint8_t type;
    uint16_t capabilities;
    uint32_t buttons;
    [self describeController:controller type:&type capabilities:&capabilities buttons:&buttons];

    uint16_t mask = [self getActiveGamepadMask];
    int err = LiSendControllerArrivalEvent(number, mask, type, buttons, capabilities);
    if (err != 0) {
        Log(LOG_W, @"Couldn't announce gamepad %d to the host: %d", number, err);
        return NO;
    }

    Log(LOG_I, @"Announced gamepad %d to the host: %@, type %d, capabilities 0x%x, buttons 0x%x, active gamepads 0x%x",
        number, controller.gamepad != nil ? controller.gamepad.vendorName : @"on-screen controls",
        type, capabilities, buttons, mask);

    // The arrival also sends an idle state
    memset(&_lastSent[number], 0, sizeof(_lastSent[number]));
    _hasSent[number] = YES;

    if (controller.gamepad != nil) {
        // Timers need the main run loop
        dispatch_async(dispatch_get_main_queue(), ^{
            [self initializeControllerBattery:controller];
        });
    }
    return YES;
}

// Input queue only. Makes sure the host knows about the gamepad this controller drives.
-(BOOL) ensureAnnounced:(Controller*)controller
{
    if (!_connected) {
        return NO;
    }

    if (!_multiController) {
        // Everything plays as one gamepad, described by the first physical one
        if (!_announcedSingleGamepad) {
            Controller* describe = [self gamepads].firstObject ?: _oscController;
            _announcedSingleGamepad = [self announceController:describe asNumber:0];
        }
        return _announcedSingleGamepad;
    }

    if (controller.reportedArrival) {
        return YES;
    }

    // The on-screen controls share player 1 with the gamepad in that slot, so only one of them announces it
    Controller* sharer = nil;
    if (controller == _oscController) {
        sharer = [self controllerForSlot:0];
    }
    else if (controller.playerIndex == 0 && _oscEnabled) {
        sharer = _oscController;
    }
    if (sharer.reportedArrival) {
        controller.reportedArrival = YES;
        return YES;
    }

    Controller* describe = (controller == _oscController && sharer != nil) ? sharer : controller;
    if (![self announceController:describe asNumber:[self hostNumberForController:controller]]) {
        return NO;
    }
    controller.reportedArrival = YES;
    sharer.reportedArrival = YES;
    return YES;
}

#pragma mark - Sending to the host

static controller_state_t readControllerState(Controller* controller)
{
    controller_state_t state;
    @synchronized(controller) {
        state.buttons = (uint32_t)controller.lastButtonFlags;
        state.leftTrigger = controller.lastLeftTrigger;
        state.rightTrigger = controller.lastRightTrigger;
        state.leftStickX = controller.lastLeftStickX;
        state.leftStickY = controller.lastLeftStickY;
        state.rightStickX = controller.lastRightStickX;
        state.rightStickY = controller.lastRightStickY;
    }
    return state;
}

static controller_state_t mergeStates(controller_state_t a, controller_state_t b)
{
    a.buttons |= b.buttons;
    a.leftTrigger = MAX(a.leftTrigger, b.leftTrigger);
    a.rightTrigger = MAX(a.rightTrigger, b.rightTrigger);
    a.leftStickX = MAX_MAGNITUDE(a.leftStickX, b.leftStickX);
    a.leftStickY = MAX_MAGNITUDE(a.leftStickY, b.leftStickY);
    a.rightStickX = MAX_MAGNITUDE(a.rightStickX, b.rightStickX);
    a.rightStickY = MAX_MAGNITUDE(a.rightStickY, b.rightStickY);
    return a;
}

// Input queue only. Sends the gamepad this controller drives, with everything else that drives it too.
-(void) sendController:(Controller*)controller
{
    if (![self ensureAnnounced:controller]) {
        return;
    }

    uint8_t number = [self hostNumberForController:controller];
    controller_state_t state = readControllerState(controller);

    if (!_multiController) {
        // All gamepads and the on-screen controls play as player 1
        for (Controller* other in [self gamepads]) {
            if (other != controller) {
                state = mergeStates(state, readControllerState(other));
            }
        }
        if (_oscEnabled && controller != _oscController) {
            state = mergeStates(state, readControllerState(_oscController));
        }
    }
    else if (number == 0 && _oscEnabled) {
        // The on-screen controls share player 1 with the gamepad in the first slot
        Controller* other = controller == _oscController ? [self controllerForSlot:0] : _oscController;
        if (other != nil) {
            state = mergeStates(state, readControllerState(other));
        }
    }

    if (_hasButtonRemap) {
        uint32_t remapped = 0;
        for (int bit = 0; bit < 32; bit++) {
            if (state.buttons & (1u << bit)) {
                remapped |= _buttonRemap[bit];
            }
        }
        state.buttons = remapped;
    }

    if (self.inputPaused) {
        memset(&state, 0, sizeof(state));
    }

    if (self.mouseMode) {
        const int16_t idle = 4915; // The mouse's dead zone
        BOOL active = state.buttons != 0 || abs(state.leftStickX) > idle || abs(state.leftStickY) > idle ||
                      abs(state.rightStickX) > idle || abs(state.rightStickY) > idle;
        if (active) {
            _mouseModeDriver = controller;
        }
        if (_mouseModeDriver == nil || _mouseModeDriver == controller) {
            [self updateMouseModeWithState:state];
        }
        // The game sees an idle gamepad while it drives the mouse
        memset(&state, 0, sizeof(state));
    }

    // Nothing new for the host, such as a touchpad move or a half-pressed face button
    if (_hasSent[number] && memcmp(&state, &_lastSent[number], sizeof(state)) == 0) {
        return;
    }

    int err = LiSendMultiControllerEvent(number, [self getActiveGamepadMask],
                                         (int)state.buttons, state.leftTrigger, state.rightTrigger,
                                         state.leftStickX, state.leftStickY, state.rightStickX, state.rightStickY);
    if (err != 0) {
        // Once the connection ends, every send fails, so say it once
        if (!_loggedSendFailure) {
            _loggedSendFailure = YES;
            Log(LOG_W, @"Couldn't send gamepad %d: %d", number, err);
        }
        return;
    }

    _lastSent[number] = state;
    _hasSent[number] = YES;
    if (_sentCount[number]++ == 0) {
        Log(LOG_I, @"Gamepad %d: first input sent to the host", number);
    }
}

// Input queue only. Sends every gamepad again, such as after pausing or a change of mode.
-(void) resendAll
{
    if (!_connected) {
        return;
    }
    for (Controller* controller in [self gamepads]) {
        [self sendController:controller];
    }
    if (_oscEnabled && (_oscController.reportedArrival || _announcedSingleGamepad)) {
        [self sendController:_oscController];
    }
}

#pragma mark - Settings

// Reads the "buttonRemap" setting: button flag to button flag, where 0 turns the button off
-(void) loadButtonRemap
{
    for (int bit = 0; bit < 32; bit++) {
        _buttonRemap[bit] = 1u << bit;
    }
    _hasButtonRemap = NO;

    NSDictionary* remap = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"buttonRemap"];
    for (NSString* key in remap) {
        uint32_t from = (uint32_t)key.longLongValue;
        NSNumber* to = remap[key];
        if (from == 0 || (from & (from - 1)) != 0 || ![to isKindOfClass:[NSNumber class]]) {
            continue;
        }
        _buttonRemap[__builtin_ctz(from)] = to.unsignedIntValue;
        _hasButtonRemap = YES;
    }
}

+(BOOL) hasKeyboardOrMouse {
    return GCMouse.mice.count > 0 || GCKeyboard.coalescedKeyboard != nil;
}

#pragma mark - Controller setup

-(void) unregisterControllerCallbacks:(GCController*) controller
{
    if (controller == nil) {
        return;
    }

    controller.extendedGamepad.buttonMenu.pressedChangedHandler = nil;
    controller.extendedGamepad.valueChangedHandler = nil;

    // Give the gamepad back to the app: its system gestures and the main thread
    for (GCControllerElement* element in controller.physicalInputProfile.allElements) {
        element.preferredSystemGestureState = GCSystemGestureStateEnabled;
    }
    controller.handlerQueue = dispatch_get_main_queue();
}

-(void) registerControllerCallbacks:(GCController*) controller
{
    if (controller.extendedGamepad == nil) {
        Log(LOG_W, @"Tried to register callbacks on a controller that isn't a gamepad");
        return;
    }

    // Deliver input straight to the input queue
    controller.handlerQueue = _inputQueue;

    // Older MFi controllers without Select send an instant down and up for Start, which is too short
    // to register on the PC, so hold it for a moment instead
    if (controller.extendedGamepad.buttonOptions == nil) {
        // Runs on the handler queue, which is the input queue
        __weak GCController* weakController = controller;
        controller.extendedGamepad.buttonMenu.pressedChangedHandler = ^(GCControllerButtonInput *button, float value, BOOL pressed) {
            if (!pressed) {
                return;
            }
            Controller* limeController = [self controllerForGamepad:weakController];
            if (limeController == nil) {
                return;
            }
            limeController.pulsedButtons |= PLAY_FLAG;
            [self gamepadChanged:limeController];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), self->_inputQueue, ^{
                limeController.pulsedButtons &= ~PLAY_FLAG;
                [self gamepadChanged:limeController];
            });
        };
    }

    // Keep the system from taking the gamepad's buttons for its own gestures
    for (GCControllerElement* element in controller.physicalInputProfile.allElements) {
        element.preferredSystemGestureState = GCSystemGestureStateDisabled;
    }

    controller.extendedGamepad.valueChangedHandler = ^(GCExtendedGamepad *gamepad, GCControllerElement *element) {
        Controller* limeController = [self controllerForGamepad:gamepad.controller];
        if (limeController != nil) {
            [self gamepadChanged:limeController];
        }
    };
}

-(void) initializeControllerHaptics:(Controller*) controller
{
    controller.lowFreqMotor = [HapticContext createContextForLowFreqMotor:controller.gamepad];
    controller.highFreqMotor = [HapticContext createContextForHighFreqMotor:controller.gamepad];
    controller.leftTriggerMotor = [HapticContext createContextForLeftTrigger:controller.gamepad];
    controller.rightTriggerMotor = [HapticContext createContextForRightTrigger:controller.gamepad];
}

-(void) cleanupControllerHaptics:(Controller*) controller
{
    [controller.lowFreqMotor cleanup];
    [controller.highFreqMotor cleanup];
    [controller.leftTriggerMotor cleanup];
    [controller.rightTriggerMotor cleanup];
}

-(void) cleanupControllerMotion:(Controller*) controller
{
    // Stop sensor sampling timers
    [controller.gyroTimer invalidate];
    [controller.accelTimer invalidate];

    // Disable motion sensors if they require manual activation
    if (controller.gamepad.motion.sensorsRequireManualActivation) {
        controller.gamepad.motion.sensorsActive = NO;
    }
}

// Main thread only
-(void) initializeControllerBattery:(Controller*) controller
{
    if (controller.gamepad.battery == nil || controller.batteryTimer != nil) {
        return;
    }

    uint8_t number = [self hostNumberForController:controller];

    // Poll for updated battery status every 30 seconds
    controller.batteryTimer = [NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *timer) {
        GCDeviceBattery* battery = controller.gamepad.battery;
        if (controller.lastBatteryState == battery.batteryState && controller.lastBatteryLevel == battery.batteryLevel) {
            return;
        }

        uint8_t batteryState;
        switch (battery.batteryState) {
            case GCDeviceBatteryStateFull:
                batteryState = LI_BATTERY_STATE_FULL;
                break;
            case GCDeviceBatteryStateCharging:
                batteryState = LI_BATTERY_STATE_CHARGING;
                break;
            case GCDeviceBatteryStateDischarging:
                batteryState = LI_BATTERY_STATE_DISCHARGING;
                break;
            case GCDeviceBatteryStateUnknown:
            default:
                batteryState = LI_BATTERY_STATE_UNKNOWN;
                break;
        }

        LiSendControllerBatteryEvent(number, batteryState, (uint8_t)(battery.batteryLevel * 100));

        controller.lastBatteryState = battery.batteryState;
        controller.lastBatteryLevel = battery.batteryLevel;
    }];

    // Fire the timer immediately to send the initial battery state
    [controller.batteryTimer fire];
}

-(void) cleanupControllerBattery:(Controller*) controller
{
    [controller.batteryTimer invalidate];
    controller.batteryTimer = nil;
}

// Main thread only
-(Controller*) assignController:(GCController*)controller
{
    Controller* limeController = nil;

    [_controllersLock lock];
    for (int i = 0; i < 4; i++) {
        if (!(_controllerNumbers & (1 << i))) {
            _controllerNumbers |= (1 << i);

            limeController = [[Controller alloc] init];
            limeController.playerIndex = i;
            limeController.gamepad = controller;

            // Select and Guide come from combos on controllers without them
            limeController.supportedEmulationFlags = EMULATING_SPECIAL | EMULATING_SELECT;
            if (controller.extendedGamepad.buttonOptions != nil) {
                limeController.supportedEmulationFlags &= ~EMULATING_SELECT;
            }
            if (controller.extendedGamepad.buttonHome != nil) {
                limeController.supportedEmulationFlags &= ~EMULATING_SPECIAL;
            }

            _controllers[@(i)] = limeController;
            break;
        }
    }
    [_controllersLock unlock];

    if (limeController == nil) {
        Log(LOG_W, @"No free slot for %@", controller.vendorName);
        return nil;
    }

    // Only sets the light; input is matched by the controller itself
    controller.playerIndex = limeController.playerIndex;

    // Prepare controller haptics for use
    [self initializeControllerHaptics:limeController];

    Log(LOG_I, @"%@ is in slot %d", controller.vendorName, limeController.playerIndex);
    return limeController;
}

+(bool) isSupportedGamepad:(GCController*) controller {
    return controller.extendedGamepad != nil;
}

+(int) getGamepadCount {
    int count = 0;

    for (GCController* controller in [GCController controllers]) {
        if ([ControllerSupport isSupportedGamepad:controller]) {
            count++;
        }
    }

    return count;
}

+(int) getConnectedGamepadMask:(StreamConfiguration*)streamConfig {
    int mask = 0;

    if (streamConfig.multiController) {
        int i = 0;
        for (GCController* controller in [GCController controllers]) {
            if ([ControllerSupport isSupportedGamepad:controller]) {
                mask |= 1 << i++;
            }
        }
    }
    else {
        // Some games don't deal with having controller reconnected
        // properly so always report controller 1 if not in MC mode
        mask = 0x1;
    }

    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* settings = [dataMan getSettings];
    OnScreenControlsLevel level = (OnScreenControlsLevel)[settings.onscreenControls integerValue];

    // Even if no gamepads are present, we will always count one if OSC is enabled,
    // or it's set to auto and no keyboard or mouse is present. Absolute touch mode
    // disables the OSC.
    if (level != OnScreenControlsLevelOff && (![ControllerSupport hasKeyboardOrMouse] || level != OnScreenControlsLevelAuto) && !settings.absoluteTouchMode) {
        mask |= 0x1;
    }

    return mask;
}

-(BOOL) hasReceivedMouseButtonEvents
{
    return _receivedMouseButtonEvents;
}

-(NSUInteger) getConnectedGamepadCount
{
    [_controllersLock lock];
    NSUInteger count = _controllers.count;
    [_controllersLock unlock];
    return count;
}

#pragma mark - Mice

-(void) unregisterMouseCallbacks:(GCMouse*)mouse {
    mouse.mouseInput.mouseMovedHandler = nil;

    mouse.mouseInput.leftButton.pressedChangedHandler = nil;
    mouse.mouseInput.middleButton.pressedChangedHandler = nil;
    mouse.mouseInput.rightButton.pressedChangedHandler = nil;

    for (GCControllerButtonInput* auxButton in mouse.mouseInput.auxiliaryButtons) {
        auxButton.pressedChangedHandler = nil;
    }

#if TARGET_OS_TV
    mouse.mouseInput.scroll.xAxis.valueChangedHandler = nil;
    mouse.mouseInput.scroll.yAxis.valueChangedHandler = nil;
#endif
}

// Main thread. While input is paused, presses stay here. Pausing lets go of what's held.
-(void) mouseButton:(int)button pressed:(BOOL)pressed
{
    _receivedMouseButtonEvents = YES;
    int flag = 1 << button;
    if (pressed) {
        if (self.inputPaused) {
            return;
        }
        _mouseButtonsDown |= flag;
    } else {
        if (!(_mouseButtonsDown & flag)) {
            return;
        }
        _mouseButtonsDown &= ~flag;
    }
    LiSendMouseButtonEvent(pressed ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, button);
}

-(void) registerMouseCallbacks:(GCMouse*) mouse {
    // While the stream menu is open or the window isn't focused, the mouse stays here
    mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput * _Nonnull mouse, float deltaX, float deltaY) {
        if (self.inputPaused) {
            return;
        }
        self->accumulatedDeltaX += deltaX / MOUSE_SPEED_DIVISOR;
        self->accumulatedDeltaY += -deltaY / MOUSE_SPEED_DIVISOR;

        short truncatedDeltaX = (short)self->accumulatedDeltaX;
        short truncatedDeltaY = (short)self->accumulatedDeltaY;

        if (truncatedDeltaX != 0 || truncatedDeltaY != 0) {
            LiSendMouseMoveEvent(truncatedDeltaX, truncatedDeltaY);

            self->accumulatedDeltaX -= truncatedDeltaX;
            self->accumulatedDeltaY -= truncatedDeltaY;
        }
    };

    mouse.mouseInput.leftButton.pressedChangedHandler = ^(GCControllerButtonInput * _Nonnull button, float value, BOOL pressed) {
        [self mouseButton:BUTTON_LEFT pressed:pressed];
    };
    mouse.mouseInput.middleButton.pressedChangedHandler = ^(GCControllerButtonInput * _Nonnull button, float value, BOOL pressed) {
        [self mouseButton:BUTTON_MIDDLE pressed:pressed];
    };
    mouse.mouseInput.rightButton.pressedChangedHandler = ^(GCControllerButtonInput * _Nonnull button, float value, BOOL pressed) {
        [self mouseButton:BUTTON_RIGHT pressed:pressed];
    };

    if (mouse.mouseInput.auxiliaryButtons != nil) {
        if (mouse.mouseInput.auxiliaryButtons.count >= 1) {
            mouse.mouseInput.auxiliaryButtons[0].pressedChangedHandler = ^(GCControllerButtonInput * _Nonnull button, float value, BOOL pressed) {
                [self mouseButton:BUTTON_X1 pressed:pressed];
            };
        }
        if (mouse.mouseInput.auxiliaryButtons.count >= 2) {
            mouse.mouseInput.auxiliaryButtons[1].pressedChangedHandler = ^(GCControllerButtonInput * _Nonnull button, float value, BOOL pressed) {
                [self mouseButton:BUTTON_X2 pressed:pressed];
            };
        }
    }

    // We use UIPanGestureRecognizer on iPadOS because it allows us to distinguish
    // between discrete and continuous scroll events and also works around a bug
    // in iPadOS 15 where discrete scroll events are dropped. tvOS only supports
    // GCMouse for mice, so we will have to just use it and hope for the best.
#if TARGET_OS_TV
    mouse.mouseInput.scroll.xAxis.valueChangedHandler = ^(GCControllerAxisInput * _Nonnull axis, float value) {
        if (self.inputPaused) {
            return;
        }
        self->accumulatedScrollX += value;

        short truncatedScrollX = (short)self->accumulatedScrollX;

        if (truncatedScrollX != 0) {
            // Direction is reversed from vertical scrolling
            InputPreferencesSendHScroll(-truncatedScrollX * 20);

            self->accumulatedScrollX -= truncatedScrollX;
        }
    };
    mouse.mouseInput.scroll.yAxis.valueChangedHandler = ^(GCControllerAxisInput * _Nonnull axis, float value) {
        if (self.inputPaused) {
            return;
        }
        self->accumulatedScrollY += value;

        short truncatedScrollY = (short)self->accumulatedScrollY;

        if (truncatedScrollY != 0) {
            InputPreferencesSendScroll(truncatedScrollY * 20);

            self->accumulatedScrollY -= truncatedScrollY;
        }
    };
#endif
}

#pragma mark - On-screen control mode

-(void) updateAutoOnScreenControlMode
{
    // Auto on-screen control support may not be enabled
    if (_osc == NULL) {
        return;
    }

    OnScreenControlsLevel level = OnScreenControlsLevelFull;

    // We currently stop after the first controller we find.
    // Maybe we'll want to change that logic later.
    for (GCController* controller in [GCController controllers]) {
        if (controller.extendedGamepad != nil) {
            level = OnScreenControlsLevelAutoGCExtendedGamepad;
            if (controller.extendedGamepad.leftThumbstickButton != nil &&
                controller.extendedGamepad.rightThumbstickButton != nil) {
                level = OnScreenControlsLevelAutoGCExtendedGamepadWithStickButtons;
                if (controller.extendedGamepad.buttonOptions != nil) {
                    // Has L3/R3 and Select, so we can show nothing :)
                    level = OnScreenControlsLevelOff;
                }
            }
            break;
        }
    }

    // If we didn't find a gamepad present and we have a keyboard or mouse, turn
    // the on-screen controls off to get the overlays out of the way.
    if (level == OnScreenControlsLevelFull && [ControllerSupport hasKeyboardOrMouse]) {
        level = OnScreenControlsLevelOff;

        // Ensure the virtual gamepad disappears to avoid confusing some games.
        // If the mouse and keyboard disconnect later, it will reappear when the
        // first OSC input is received.
        dispatch_async(_inputQueue, ^{
            if (!self->_connected) {
                return;
            }
            LiSendMultiControllerEvent(0, 0, 0, 0, 0, 0, 0, 0, 0);
            self->_oscController.reportedArrival = NO;
            self->_announcedSingleGamepad = NO;
            self->_hasSent[0] = NO;
        });
    }

    [_osc setLevel:level];
}

-(void) initAutoOnScreenControlMode:(OnScreenControls*)osc
{
    _osc = osc;

    [self updateAutoOnScreenControlMode];
}

#pragma mark - Lifecycle

-(id) initWithConfig:(StreamConfiguration*)streamConfig delegate:(id<ControllerSupportDelegate>)delegate
{
    self = [super init];

    _inputQueue = dispatch_queue_create("com.moonlight-stream.controller-input",
                                        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    _controllersLock = [[NSLock alloc] init];
    _controllers = [[NSMutableDictionary alloc] init];
    _controllerNumbers = 0;
    _multiController = streamConfig.multiController;
    _swapABXYButtons = streamConfig.swapABXYButtons;
    [self loadButtonRemap];
    _delegate = delegate;

    _oscController = [[Controller alloc] init];
    _oscController.playerIndex = 0;

    DataManager* dataMan = [[DataManager alloc] init];
    _oscEnabled = (OnScreenControlsLevel)[[dataMan getSettings].onscreenControls integerValue] != OnScreenControlsLevelOff;

    Log(LOG_I, @"Gamepads connected: %d, multiple controllers: %d", [ControllerSupport getGamepadCount], _multiController);

    for (GCController* controller in [GCController controllers]) {
        if ([ControllerSupport isSupportedGamepad:controller] && [self assignController:controller] != nil) {
            [self registerControllerCallbacks:controller];

            // The host hears about these once the connection is up
        }
    }

    for (GCMouse* mouse in [GCMouse mice]) {
        [self registerMouseCallbacks:mouse];
    }

    _controllerConnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCControllerDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        GCController* controller = note.object;

        if (![ControllerSupport isSupportedGamepad:controller]) {
            // Ignore micro gamepads and motion controllers
            return;
        }
        if ([self controllerForGamepad:controller] != nil) {
            return;
        }

        Log(LOG_I, @"Gamepad connected: %@", controller.vendorName);

        Controller* limeController = [self assignController:controller];
        if (limeController == nil) {
            return;
        }

        [self registerControllerCallbacks:controller];

        // Tell the host if we're connected, along with anything already held
        dispatch_async(self->_inputQueue, ^{
            [self gamepadChanged:limeController];
        });

        // Re-evaluate the on-screen control mode
        [self updateAutoOnScreenControlMode];

        // Notify the delegate
        [self->_delegate gamepadPresenceChanged];
    }];
    _controllerDisconnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCControllerDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        GCController* controller = note.object;

        Controller* limeController = [self controllerForGamepad:controller];
        if (limeController == nil) {
            return;
        }

        Log(LOG_I, @"Gamepad disconnected: %@ in slot %d", controller.vendorName, limeController.playerIndex);

        [self unregisterControllerCallbacks:controller];

        [self->_controllersLock lock];
        self->_controllerNumbers &= ~(1 << limeController.playerIndex);
        [self->_controllers removeObjectForKey:@(limeController.playerIndex)];
        [self->_controllersLock unlock];

        [self cleanupControllerHaptics:limeController];
        [self cleanupControllerMotion:limeController];
        [self cleanupControllerBattery:limeController];

        dispatch_async(self->_inputQueue, ^{
            if (!self->_connected) {
                return;
            }
            uint8_t number = [self hostNumberForController:limeController];
            if (!self->_multiController || (number == 0 && self->_oscEnabled)) {
                // Others still play as this gamepad, so only let go of what this one held
                resetControllerState(limeController);
                [self sendController:limeController];
            }
            else if (limeController.reportedArrival) {
                // A mask without this gamepad removes it from the host
                LiSendMultiControllerEvent(number, [self getActiveGamepadMask], 0, 0, 0, 0, 0, 0, 0);
                self->_hasSent[number] = NO;
            }
        });

        // Re-evaluate the on-screen control mode
        [self updateAutoOnScreenControlMode];

        // Notify the delegate
        [self->_delegate gamepadPresenceChanged];
    }];

    _mouseConnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCMouseDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        Log(LOG_I, @"Mouse connected!");

        GCMouse* mouse = note.object;

        // Register for mouse events
        [self registerMouseCallbacks: mouse];

        // Re-evaluate the on-screen control mode
        [self updateAutoOnScreenControlMode];

        // Notify the delegate
        [self->_delegate mousePresenceChanged];
    }];
    _mouseDisconnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCMouseDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        Log(LOG_I, @"Mouse disconnected!");

        GCMouse* mouse = note.object;

        // Unregister for mouse events
        [self unregisterMouseCallbacks: mouse];
        self->_receivedMouseButtonEvents = NO;

        // Re-evaluate the on-screen control mode
        [self updateAutoOnScreenControlMode];

        // Notify the delegate
        [self->_delegate mousePresenceChanged];
    }];
    _keyboardConnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCKeyboardDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        Log(LOG_I, @"Keyboard connected!");

        // Re-evaluate the on-screen control mode
        [self updateAutoOnScreenControlMode];
    }];
    _keyboardDisconnectObserver = [[NSNotificationCenter defaultCenter] addObserverForName:GCKeyboardDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        Log(LOG_I, @"Keyboard disconnected!");

        // Re-evaluate the on-screen control mode
        [self updateAutoOnScreenControlMode];
    }];

    return self;
}

-(void) connectionEstablished
{
    dispatch_async(_inputQueue, ^{
        self->_connected = YES;

        // Announce every gamepad and send what's held right now
        for (Controller* controller in [self gamepads]) {
            [self gamepadChanged:controller];
        }
    });
}

-(void) connectionRestarted
{
    dispatch_async(_inputQueue, ^{
        // The host forgot the gamepads with the old connection
        self->_announcedSingleGamepad = NO;
        self->_oscController.reportedArrival = NO;
        for (Controller* controller in [self gamepads]) {
            controller.reportedArrival = NO;
        }
        memset(self->_hasSent, 0, sizeof(self->_hasSent));
    });
    [self connectionEstablished];
}

-(void) setInputPaused:(BOOL)inputPaused
{
    if (_inputPaused == inputPaused) {
        return;
    }
    _inputPaused = inputPaused;

    if (inputPaused) {
        for (int button = BUTTON_LEFT; button <= BUTTON_X2; button++) {
            [self mouseButton:button pressed:NO];
        }
    }

    // Release what's held right away when pausing, and bring it back when resuming
    dispatch_async(_inputQueue, ^{
        [self resendAll];
        if (inputPaused) {
            [self releaseMouseModeButtons];
        }
    });
}

-(void) cleanup
{
    self.mouseMode = NO;

    [[NSNotificationCenter defaultCenter] removeObserver:_controllerConnectObserver];
    [[NSNotificationCenter defaultCenter] removeObserver:_controllerDisconnectObserver];
    [[NSNotificationCenter defaultCenter] removeObserver:_mouseConnectObserver];
    [[NSNotificationCenter defaultCenter] removeObserver:_mouseDisconnectObserver];
    [[NSNotificationCenter defaultCenter] removeObserver:_keyboardConnectObserver];
    [[NSNotificationCenter defaultCenter] removeObserver:_keyboardDisconnectObserver];

    _controllerConnectObserver = nil;
    _controllerDisconnectObserver = nil;
    _mouseConnectObserver = nil;
    _mouseDisconnectObserver = nil;
    _keyboardConnectObserver = nil;
    _keyboardDisconnectObserver = nil;

    NSArray<Controller*>* controllers = [self gamepads];
    for (Controller* controller in controllers) {
        [self unregisterControllerCallbacks:controller.gamepad];
    }

    // Nothing more goes to the host after this
    dispatch_sync(_inputQueue, ^{
        self->_connected = NO;
        for (int i = 0; i < MAX_HOST_GAMEPADS; i++) {
            if (self->_sentCount[i] > 0) {
                Log(LOG_I, @"Gamepad %d sent %d updates", i, self->_sentCount[i]);
            }
        }
    });

    for (Controller* controller in controllers) {
        [self cleanupControllerHaptics:controller];
        [self cleanupControllerMotion:controller];
        [self resetAdaptiveTriggers:controller];
        [self cleanupControllerBattery:controller];
    }

    [_controllersLock lock];
    [_controllers removeAllObjects];
    _controllerNumbers = 0;
    [_controllersLock unlock];

    for (GCMouse* mouse in [GCMouse mice]) {
        [self unregisterMouseCallbacks:mouse];
    }
}

#pragma mark - Controller mouse mode

-(void) setMouseMode:(BOOL)mouseMode
{
    if (_mouseMode == mouseMode) {
        return;
    }
    _mouseMode = mouseMode;

    [_mouseModeTimer invalidate];
    _mouseModeTimer = nil;
    _mouseRemainderX = _mouseRemainderY = 0;
    atomic_store(&_mouseStickX, 0);
    atomic_store(&_mouseStickY, 0);
    atomic_store(&_scrollStickY, 0);

    dispatch_async(_inputQueue, ^{
        [self releaseMouseModeButtons];
        self->_mouseModeDriver = nil;
        // Entering releases what the game last saw from each gamepad; leaving brings back what's held
        [self resendAll];
    });

    if (mouseMode) {
        __weak typeof(self) weakSelf = self;
        _mouseModeTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 120 repeats:YES block:^(NSTimer *timer) {
            [weakSelf mouseModeTick];
        }];
    }
}

// Input queue only
-(void) releaseMouseModeButtons
{
    if (_mouseModeButtons & A_FLAG) {
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    }
    if (_mouseModeButtons & B_FLAG) {
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
    }
    _mouseModeButtons = 0;
}

// Input queue only
-(void) updateMouseModeWithState:(controller_state_t)state
{
    int buttons = (int)state.buttons & (A_FLAG | B_FLAG);
    int changed = buttons ^ _mouseModeButtons;
    if (changed & A_FLAG) {
        LiSendMouseButtonEvent((buttons & A_FLAG) ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    }
    if (changed & B_FLAG) {
        LiSendMouseButtonEvent((buttons & B_FLAG) ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
    }
    _mouseModeButtons = buttons;

    atomic_store(&_mouseStickX, state.leftStickX);
    atomic_store(&_mouseStickY, state.leftStickY);
    atomic_store(&_scrollStickY, state.rightStickY);
}

// Scales a stick past its dead zone to -1...1, with a curve for fine control near the center
static float mouseModeAxis(int16_t value)
{
    const float deadZone = 0.15f;
    float v = value / 32767.0f;
    float magnitude = fabsf(v);
    if (magnitude < deadZone) {
        return 0;
    }
    float scaled = (magnitude - deadZone) / (1 - deadZone);
    return copysignf(scaled * scaled, v);
}

// Main thread
-(void) mouseModeTick
{
    if (self.inputPaused) {
        return;
    }

    // About 1000 points a second at full tilt
    _mouseRemainderX += mouseModeAxis(atomic_load(&_mouseStickX)) * 8;
    _mouseRemainderY -= mouseModeAxis(atomic_load(&_mouseStickY)) * 8;
    short dx = (short)_mouseRemainderX;
    short dy = (short)_mouseRemainderY;
    if (dx != 0 || dy != 0) {
        _mouseRemainderX -= dx;
        _mouseRemainderY -= dy;
        LiSendMouseMoveEvent(dx, dy);
    }

    // Follows the scroll speed and direction settings, like a trackpad or mouse wheel
    InputPreferencesSendScroll(mouseModeAxis(atomic_load(&_scrollStickY)) * 20);
}

@end
