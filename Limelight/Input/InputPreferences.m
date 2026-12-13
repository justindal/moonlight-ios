//
//  InputPreferences.m
//  Moonlight
//

#import "InputPreferences.h"

#include <Limelight.h>

static float scrollSpeed = 1;
static BOOL reverseScroll;
static BOOL swapCommandControl;
static BOOL captureSystemShortcuts;
static InputPencilAction pencilTapAction;
static InputPencilAction pencilSqueezeAction;
static BOOL pencilIgnoresFingers;

// Slow speeds turn small scrolls into fractions, so keep what's left over
static float scrollRemainderY;
static float scrollRemainderX;

static InputPencilAction readPencilAction(NSUserDefaults* defaults, NSString* key, InputPencilAction fallback)
{
    NSNumber* value = [defaults objectForKey:key];
    return value != nil ? (InputPencilAction)value.integerValue : fallback;
}

void InputPreferencesReload(void)
{
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    float speed = [defaults floatForKey:@"scrollSpeed"];
    scrollSpeed = speed > 0 ? speed : 1;
    reverseScroll = [defaults boolForKey:@"reverseScroll"];
    swapCommandControl = [defaults boolForKey:@"swapCommandControl"];
    captureSystemShortcuts = [defaults boolForKey:@"captureSystemShortcuts"];
    pencilTapAction = readPencilAction(defaults, @"pencilTapAction", InputPencilActionEraser);
    pencilSqueezeAction = readPencilAction(defaults, @"pencilSqueezeAction", InputPencilActionRightClick);
    NSNumber* ignoresFingers = [defaults objectForKey:@"pencilIgnoresFingers"];
    pencilIgnoresFingers = ignoresFingers != nil ? ignoresFingers.boolValue : YES;
    scrollRemainderY = scrollRemainderX = 0;
}

static short takeScroll(float amount, float* remainder)
{
    *remainder += amount * scrollSpeed * (reverseScroll ? -1 : 1);
    float clamped = MAX(MIN(*remainder, SHRT_MAX), SHRT_MIN);
    short whole = (short)clamped;
    *remainder -= whole;
    return whole;
}

void InputPreferencesSendScroll(float amount)
{
    short scroll = takeScroll(amount, &scrollRemainderY);
    if (scroll != 0) {
        LiSendHighResScrollEvent(scroll);
    }
}

void InputPreferencesSendHScroll(float amount)
{
    short scroll = takeScroll(amount, &scrollRemainderX);
    if (scroll != 0) {
        LiSendHighResHScrollEvent(scroll);
    }
}

BOOL InputPreferencesSwapCommandControl(void)
{
    return swapCommandControl;
}

BOOL InputPreferencesCaptureSystemShortcuts(void)
{
    return captureSystemShortcuts;
}

InputPencilAction InputPreferencesPencilTapAction(void)
{
    return pencilTapAction;
}

InputPencilAction InputPreferencesPencilSqueezeAction(void)
{
    return pencilSqueezeAction;
}

BOOL InputPreferencesPencilIgnoresFingers(void)
{
    return pencilIgnoresFingers;
}
