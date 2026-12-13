//
//  InputPreferences.h
//  Moonlight
//
//  Mouse and keyboard settings, read once per stream.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Reads the settings again. Called when a stream starts.
void InputPreferencesReload(void);

// Sends a scroll in WHEEL_DELTA units (120 = one notch), after the scroll speed and direction settings
void InputPreferencesSendScroll(float amount);
void InputPreferencesSendHScroll(float amount);

// Command acts as Control and Control as Command (the Windows key), like shortcuts on a Mac
BOOL InputPreferencesSwapCommandControl(void);

// Shortcuts like Command-Space go to the PC instead of the system
BOOL InputPreferencesCaptureSystemShortcuts(void);

// What an Apple Pencil double-tap or squeeze does. Stored as an integer, so keep the values.
typedef NS_ENUM(NSInteger, InputPencilAction) {
    InputPencilActionNone = 0,
    // A double-tap switches between pen and eraser. A squeeze erases while held.
    InputPencilActionEraser = 1,
    // A double-tap makes the next stroke a right click. A squeeze holds the barrel button.
    InputPencilActionRightClick = 2,
};

InputPencilAction InputPreferencesPencilTapAction(void);
InputPencilAction InputPreferencesPencilSqueezeAction(void);

// Touches that land while the Pencil is on or near the screen stay off the PC
BOOL InputPreferencesPencilIgnoresFingers(void);

NS_ASSUME_NONNULL_END
