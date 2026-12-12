//
//  SceneDelegate.m
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import "SceneDelegate.h"
#import "AppDelegate.h"

#import "Moonlight-Swift.h"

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

    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    self.window.rootViewController = [RootViewFactory makeRootViewController];
    [self.window makeKeyAndVisible];

#if !TARGET_OS_TV
    // Cold launch from a home screen quick action
    if (connectionOptions.shortcutItem != nil) {
        [self queueShortcutItem:connectionOptions.shortcutItem completionHandler:nil];
    }
#endif
    for (UIOpenURLContext* context in connectionOptions.URLContexts) {
        [HostStore handleOpenURL:context.URL];
    }
}

- (void)sceneDidEnterBackground:(UIScene *)scene {
    // applicationWillTerminate: isn't guaranteed to run, so persist on background too
    [(AppDelegate*)UIApplication.sharedApplication.delegate saveContext];
}

// moonlight://play links from the home screen widget and the Top Shelf
- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts {
    for (UIOpenURLContext* context in URLContexts) {
        [HostStore handleOpenURL:context.URL];
    }
}

#if !TARGET_OS_TV
- (void)windowScene:(UIWindowScene *)windowScene performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL))completionHandler {
    [self queueShortcutItem:shortcutItem completionHandler:completionHandler];
}

- (void)queueShortcutItem:(UIApplicationShortcutItem*)shortcutItem completionHandler:(void (^)(BOOL))completionHandler {
    // The root view picks this up when the scene becomes active
    AppDelegate* appDelegate = (AppDelegate*)UIApplication.sharedApplication.delegate;
    appDelegate.pcUuidToLoad = (NSString*)[shortcutItem.userInfo objectForKey:@"UUID"];
    appDelegate.shortcutCompletionHandler = completionHandler;
}
#endif

@end
