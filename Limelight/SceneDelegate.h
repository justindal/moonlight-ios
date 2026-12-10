//
//  SceneDelegate.h
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>

@property (strong, nonatomic) UIWindow *window;

// Returns the key window of the foreground scene, or nil if no scene is connected yet.
+ (UIWindow*)activeWindow;

@end
