//
//  ExternalDisplay.m
//  Moonlight
//

#import "ExternalDisplay.h"

@import AVFoundation;
@import QuartzCore;

NSNotificationName const ExternalDisplayDidChangeNotification = @"ExternalDisplayDidChangeNotification";

static UIView* currentHostView;

// Keeps any video layers moved into it fitted to its bounds
@interface ExternalVideoHostView : UIView
@property (nonatomic) CGFloat aspectRatio;
@end

@implementation ExternalVideoHostView

- (void)layoutSubviews {
    [super layoutSubviews];
    [ExternalDisplay layoutVideoLayersInView:self aspectRatio:self.aspectRatio];
}

@end

@implementation ExternalDisplay

+ (UIView*)videoHostView {
    return currentHostView;
}

+ (void)layoutVideoLayersInView:(UIView*)view aspectRatio:(CGFloat)aspectRatio {
    if (aspectRatio <= 0) {
        return;
    }
    if ([view isKindOfClass:[ExternalVideoHostView class]]) {
        ((ExternalVideoHostView*)view).aspectRatio = aspectRatio;
    }
    
    CGSize bounds = view.bounds.size;
    CGSize videoSize = bounds.width > bounds.height * aspectRatio
        ? CGSizeMake(bounds.height * aspectRatio, bounds.height)
        : CGSizeMake(bounds.width, bounds.width / aspectRatio);
    CGFloat scale = view.window.screen.scale ?: view.traitCollection.displayScale;
    
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer* layer in view.layer.sublayers) {
        if ([layer isKindOfClass:[AVSampleBufferDisplayLayer class]] || [layer isKindOfClass:[CAMetalLayer class]]) {
            layer.bounds = CGRectMake(0, 0, videoSize.width, videoSize.height);
            layer.position = CGPointMake(CGRectGetMidX(view.bounds), CGRectGetMidY(view.bounds));
            if ([layer isKindOfClass:[CAMetalLayer class]] && scale > 0) {
                layer.contentsScale = scale;
                ((CAMetalLayer*)layer).drawableSize = CGSizeMake(videoSize.width * scale, videoSize.height * scale);
            }
        }
    }
    [CATransaction commit];
}

@end

@implementation ExternalDisplaySceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        return;
    }
    
    UIViewController* root = [[UIViewController alloc] init];
    ExternalVideoHostView* host = [[ExternalVideoHostView alloc] init];
    host.backgroundColor = [UIColor blackColor];
    root.view = host;
    
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
    self.window.rootViewController = root;
    self.window.hidden = NO;
    
    currentHostView = host;
    [[NSNotificationCenter defaultCenter] postNotificationName:ExternalDisplayDidChangeNotification object:nil];
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    if (currentHostView != nil && currentHostView.window == self.window) {
        currentHostView = nil;
    }
    self.window = nil;
    [[NSNotificationCenter defaultCenter] postNotificationName:ExternalDisplayDidChangeNotification object:nil];
}

@end
