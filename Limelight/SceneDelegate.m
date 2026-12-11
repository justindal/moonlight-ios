//
//  SceneDelegate.m
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import "SceneDelegate.h"
#import "AppDelegate.h"

#if !TARGET_OS_TV
#import "Moonlight-Swift.h"
#endif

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
#if TARGET_OS_TV
    self.window.rootViewController = [[UIStoryboard storyboardWithName:@"Main" bundle:nil] instantiateInitialViewController];
#else
    self.window.rootViewController = [RootViewFactory makeRootViewController];
#endif
    [self.window makeKeyAndVisible];

#if !TARGET_OS_TV
    // Cold launch from a home screen quick action
    if (connectionOptions.shortcutItem != nil) {
        [self queueShortcutItem:connectionOptions.shortcutItem completionHandler:nil];
    }
    for (UIOpenURLContext* context in connectionOptions.URLContexts) {
        [HostStore handleOpenURL:context.URL];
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

// moonlight://play links from the home screen widget
- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts {
    for (UIOpenURLContext* context in URLContexts) {
        [HostStore handleOpenURL:context.URL];
    }
}

- (void)queueShortcutItem:(UIApplicationShortcutItem*)shortcutItem completionHandler:(void (^)(BOOL))completionHandler {
    // The root view picks this up when the scene becomes active
    AppDelegate* appDelegate = (AppDelegate*)UIApplication.sharedApplication.delegate;
    appDelegate.pcUuidToLoad = (NSString*)[shortcutItem.userInfo objectForKey:@"UUID"];
    appDelegate.shortcutCompletionHandler = completionHandler;
}
#endif

@end
