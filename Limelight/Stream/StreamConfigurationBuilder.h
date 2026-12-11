//
//  StreamConfigurationBuilder.h
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>
#import "StreamConfiguration.h"
#import "TemporaryApp.h"
#import "StreamOverlay.h"

NS_ASSUME_NONNULL_BEGIN

@interface StreamConfigurationBuilder : NSObject

// Builds the configuration to stream an app with its PC's stream profile.
// The screen limits the frame rate to what the display can show.
+ (StreamConfiguration*) configurationForApp:(TemporaryApp*)app screen:(nullable UIScreen*)screen;

// Makes the view controller that runs a stream, with an optional overlay for its chrome.
// The handler runs once the stream ends.
// Lives here because Swift can't import StreamFrameViewController.h without a cycle.
+ (UIViewController*) streamViewControllerWithConfiguration:(StreamConfiguration*)config overlay:(nullable id<StreamOverlay>)overlay dismissalHandler:(nullable void (^)(void))handler;

@end

NS_ASSUME_NONNULL_END
