//
//  StreamFrameViewController.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "Connection.h"
#import "StreamConfiguration.h"
#import "StreamView.h"
#import "StreamOverlay.h"

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#if TARGET_OS_TV
@import GameController;

@interface StreamFrameViewController : GCEventViewController <ConnectionCallbacks, ControllerSupportDelegate, UserInteractionDelegate, UIScrollViewDelegate>
#else
@interface StreamFrameViewController : UIViewController <ConnectionCallbacks, ControllerSupportDelegate, UserInteractionDelegate, UIScrollViewDelegate>
#endif
@property (nonatomic) StreamConfiguration* streamConfig;

// SwiftUI chrome over the stream. Without one, the stream uses its own labels and alerts.
@property (nonatomic, strong, nullable) id<StreamOverlay> overlay;

// Called once the stream has ended and this view controller is going away
@property (nonatomic, copy, nullable) void (^dismissalHandler)(void);

-(void)updatePreferredDisplayMode:(BOOL)streamActive;

@end

NS_ASSUME_NONNULL_END
