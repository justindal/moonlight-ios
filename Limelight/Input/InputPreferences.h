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

NS_ASSUME_NONNULL_END
