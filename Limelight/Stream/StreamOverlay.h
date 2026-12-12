//
//  StreamOverlay.h
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Where a poor stream is most likely going wrong.
typedef NS_ENUM(NSInteger, StreamProblemCause) {
    StreamProblemCauseNetwork = 0,
    // The PC takes too long to capture and encode frames
    StreamProblemCauseComputer = 1,
    // This device takes too long to decode and show frames
    StreamProblemCauseDevice = 2,
};

// What the stream overlay can ask the stream to do. StreamFrameViewController implements it.
@protocol StreamOverlayActions <NSObject>

// Ends the stream and leaves the game running on the PC.
- (void)disconnectFromStream;
- (void)toggleKeyboard;
// Pastes this device's clipboard on the PC: through the host's clipboard when it has one, else by typing it.
- (void)pasteClipboard;
// Whether the host lets this device read its clipboard.
- (BOOL)canCopyHostClipboard;
// Copies the PC's clipboard to this device. The overlay hears back through hostClipboardCopied:.
- (void)copyHostClipboard;
// Presses Windows virtual-key codes in order, then releases them in reverse.
- (void)sendKeyCombo:(NSArray<NSNumber*>*)keyCodes;
- (void)setStatsVisible:(BOOL)visible;
// Holds keyboard and controller input back from the PC, while the stream menu is open.
- (void)setInputPaused:(BOOL)paused;
// Whether on-screen controls can be shown. They're off in absolute touch mode.
- (BOOL)supportsOnScreenControls;
// Off, Simple or Full, as an OnScreenControlsLevel.
- (NSInteger)onScreenControlsLevel;
- (void)setOnScreenControlsLevel:(NSInteger)level;
// Redraws on-screen controls after their layout was edited.
- (void)reloadOnScreenControlsLayout;
// Crops the video to fill the screen instead of letterboxing it.
- (void)setFillsScreen:(BOOL)fillsScreen;
// Uses the gamepad as a mouse until turned off.
- (void)setControllerMouseMode:(BOOL)enabled;
// Trackpad (0), Direct Touch (1) or Multitouch (2), for this stream only
- (NSInteger)touchMode;
- (void)setTouchMode:(NSInteger)mode;

@end

// The SwiftUI chrome over a stream: launch progress, errors, the stream menu and the stats HUD.
// StreamFrameViewController reports to it from the main thread.
@protocol StreamOverlay <NSObject>

@property (nonatomic, weak, nullable) id<StreamOverlayActions> actions;
@property (nonatomic, readonly) BOOL wantsStats;

// The view controller to add as a child above the stream view.
- (UIViewController*)makeViewController;

- (void)stageStarting:(NSString*)stage;
- (void)stageComplete:(NSString*)stage;
- (void)connectionStarted;
- (void)videoContentShown;
// Starting the stream failed. The overlay shows the error until the user leaves.
- (void)launchFailedWithTitle:(NSString*)title message:(NSString*)message;
// A running stream ended with an error. The stream goes away and the app shows the message.
- (void)connectionEndedWithTitle:(NSString*)title message:(NSString*)message;
- (void)updateStats:(nullable NSString*)text;
- (void)connectionQualityChanged:(BOOL)poor cause:(StreamProblemCause)cause;
// The stream dropped and is starting again, or is back.
- (void)reconnectingChanged:(BOOL)reconnecting;
// The bitrate changed to keep up with the network, in kbps.
- (void)bitrateChanged:(int)kbps;
- (void)hostClipboardCopied:(BOOL)copied;
- (void)openMenu;
// The stream went into or out of Picture in Picture
- (void)pictureInPictureChanged:(BOOL)active NS_SWIFT_NAME(pictureInPictureChanged(_:));

@end

NS_ASSUME_NONNULL_END
