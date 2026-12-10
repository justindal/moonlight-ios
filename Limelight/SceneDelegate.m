//
//  SceneDelegate.m
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import "SceneDelegate.h"
#import "AppDelegate.h"

@implementation SceneDelegate

+ (UIWindow*)activeWindow {
    UIWindowScene* fallbackScene = nil;
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        UIWindowScene* windowScene = (UIWindowScene*)scene;
        if (windowScene.activationState == UISceneActivationStateForegroundActive) {
            return windowScene.keyWindow ?: windowScene.windows.firstObject;
        }
        if (fallbackScene == nil) {
            fallbackScene = windowScene;
        }
    }
    return fallbackScene.keyWindow ?: fallbackScene.windows.firstObject;
}

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        return;
    }
    UIWindowScene* windowScene = (UIWindowScene*)scene;

#if TARGET_OS_TV
    NSString* storyboardName = @"Main";
#else
    NSString* storyboardName = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? @"iPad" : @"iPhone";
#endif
    UIStoryboard* storyboard = [UIStoryboard storyboardWithName:storyboardName bundle:nil];

    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    self.window.rootViewController = [storyboard instantiateInitialViewController];
    [self.window makeKeyAndVisible];

#if !TARGET_OS_TV
    // Cold launch from a home screen quick action
    if (connectionOptions.shortcutItem != nil) {
        [self queueShortcutItem:connectionOptions.shortcutItem completionHandler:nil];
    }
#endif
}

- (void)sceneDidEnterBackground:(UIScene *)scene {
    // applicationWillTerminate: isn't guaranteed to run, so persist on background too
    [(AppDelegate*)UIApplication.sharedApplication.delegate saveContext];
}

#if !TARGET_OS_TV
- (void)windowScene:(UIWindowScene *)windowScene performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL))completionHandler {
    [self queueShortcutItem:shortcutItem completionHandler:completionHandler];
}

- (void)queueShortcutItem:(UIApplicationShortcutItem*)shortcutItem completionHandler:(void (^)(BOOL))completionHandler {
    // MainFrameViewController picks this up when it appears or the app becomes active
    AppDelegate* appDelegate = (AppDelegate*)UIApplication.sharedApplication.delegate;
    appDelegate.pcUuidToLoad = (NSString*)[shortcutItem.userInfo objectForKey:@"UUID"];
    appDelegate.shortcutCompletionHandler = completionHandler;
}
#endif

@end
