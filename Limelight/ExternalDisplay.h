//
//  ExternalDisplay.h
//  Moonlight
//
//  Shows the stream's video on a connected TV or monitor, while the
//  device keeps the touch input, controls and stream menu.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const ExternalDisplayDidChangeNotification;

// Delegate for the external display scene, named in Info.plist
@interface ExternalDisplaySceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (strong, nonatomic, nullable) UIWindow *window;
@end

@interface ExternalDisplay : NSObject

// The view that holds the video on the external display, or nil when none is connected
+ (nullable UIView*)videoHostView;

// Sizes video layers to fit the host's bounds at the given aspect ratio
+ (void)layoutVideoLayersInView:(UIView*)view aspectRatio:(CGFloat)aspectRatio;

@end

NS_ASSUME_NONNULL_END
