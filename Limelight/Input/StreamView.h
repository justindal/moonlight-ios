//
//  StreamView.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "ControllerSupport.h"
#import "OnScreenControls.h"
#import "Moonlight-Swift.h"
#import "StreamConfiguration.h"

@protocol UserInteractionDelegate <NSObject>

- (void) userInteractionBegan;
- (void) userInteractionEnded;

@optional
// Ctrl+Alt+Shift+M
- (void) streamMenuShortcutPressed;
// Ctrl+Alt+Shift+V
- (void) pasteShortcutPressed;

@end

#if TARGET_OS_TV
@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate>
#else
@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate, UIPointerInteractionDelegate, UIPencilInteractionDelegate>
#endif

- (void) setupStreamView:(ControllerSupport*)controllerSupport
     interactionDelegate:(id<UserInteractionDelegate>)interactionDelegate
                  config:(StreamConfiguration*)streamConfig;
- (void) showOnScreenControls;
- (void) toggleKeyboard;
- (OnScreenControlsLevel) getCurrentOscState;
- (void) setOnScreenControlsLevel:(OnScreenControlsLevel)level;
- (void) reloadOnScreenControlsLayout;
// False in absolute touch mode, where on-screen controls are off
- (BOOL) supportsOnScreenControls;
// Trackpad (0), Direct Touch (1) or Multitouch (2)
- (NSInteger) touchMode;
- (void) setTouchMode:(NSInteger)mode;

// Crops the video to fill the view instead of letterboxing it
@property (nonatomic) BOOL fillsScreen;

// Stops sending key presses while the stream menu is open. Key releases still go through.
@property (nonatomic) BOOL inputPaused;
// Releases Ctrl, Alt and Shift on the PC after one of Moonlight's own shortcuts
- (void) releaseModifiersOnHost;

// The letterboxed video's size, and a point in the view moved into video coordinates
- (CGSize) getVideoAreaSize;
- (CGPoint) adjustCoordinatesForVideoArea:(CGPoint)point;

#if !TARGET_OS_TV
- (void) updateCursorLocation:(CGPoint)location isMouse:(BOOL)isMouse;
#endif

@end
