//
//  StreamFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "StreamFrameViewController.h"
#import <GameController/GameController.h>
#import "SceneDelegate.h"
#import "VideoDecoderRenderer.h"
#import "StreamManager.h"
#import "ControllerSupport.h"
#import "DataManager.h"
#import "AdaptiveBitrate.h"
#import <Network/Network.h>

#if !TARGET_OS_TV
#import "Moonlight-Swift.h"
#import "ExternalDisplay.h"
@import AVKit;
#endif

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <Limelight.h>

#if TARGET_OS_TV
#import <AVFoundation/AVDisplayCriteria.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end
#endif

#if TARGET_OS_TV
@interface StreamFrameViewController () <StreamOverlayActions, AdaptiveBitrateDelegate>
@end
#else
@interface StreamFrameViewController () <StreamOverlayActions, AdaptiveBitrateDelegate, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate>
@end
#endif

#if !TARGET_OS_TV
// How far a swipe from the left edge must go to end the stream. Taps and short
// drags near the edge (like on a dock at the side of the host's desktop) stay
// well under this, while a deliberate swipe easily covers it.
static const CGFloat MIN_EXIT_SWIPE_DISTANCE = 100;
#endif

@implementation StreamFrameViewController {
    UIViewController *_overlayController;
    ControllerSupport *_controllerSupport;
    StreamManager *_streamMan;
    TemporarySettings *_settings;
    NSTimer *_inactivityTimer;
    NSTimer *_statsUpdateTimer;
    UITapGestureRecognizer *_menuTapGestureRecognizer;
    UITapGestureRecognizer *_menuDoubleTapGestureRecognizer;
    UITapGestureRecognizer *_playPauseTapGestureRecognizer;
    UITextView *_overlayView;
    UILabel *_stageLabel;
    UILabel *_tipLabel;
    UIActivityIndicatorView *_spinner;
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    CGSize _keyboardSize;

    // Set once the user or the app ends the stream, so its teardown isn't reported as an error
    BOOL _leaving;
    // Reconnecting after a dropout, a network change or a bitrate change
    BOOL _connectedOnce;
    BOOL _restarting;
    int _restartAttempts;
    // The stream before a restart, whose last frame stays up until the new one has video
    StreamManager *_retiredStreamMan;
    AdaptiveBitrate *_adaptiveBitrate;
    nw_path_monitor_t _pathMonitor;
    BOOL _pathSatisfied;
    BOOL _pathKnown;
    nw_interface_type_t _pathInterface;
    BOOL _restartWaitingForNetwork;
    BOOL _videoShownOnce;
    
#if !TARGET_OS_TV
    // Keeps the stream running in a floating window when leaving the app
    AVPictureInPictureController *_pipController;
    BOOL _pipActive;
    BOOL _menuPausedInput;
    // This window isn't the one taking input, such as when another app or window is in front
    BOOL _unfocused;
    BOOL _sceneInactive;
    // Video layers shown on an external display instead of this screen
    NSArray<CALayer*> *_externalVideoLayers;
    UILabel *_externalDisplayLabel;
    UIScreenEdgePanGestureRecognizer *_exitSwipeRecognizer;
    // Hands the controller to the Game Controller framework for the whole window while streaming
    id<UIInteraction> _windowControllerInteraction;
#endif
#if TARGET_OS_MACCATALYST
    // The window went full screen for this stream, so it goes back when the stream ends
    BOOL _autoFullScreenChecked;
    BOOL _enteredFullScreen;
#endif
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
#if !TARGET_OS_TV
    [self claimControllerForWindow];
    activeStream = self;
    [UIMenuSystem.mainSystem setNeedsRevalidate];
#endif
    
#if !TARGET_OS_TV
    [(MainNavigationController*)self.navigationController topViewControllerPreferencesDidChange];
#endif

#if TARGET_OS_MACCATALYST
    if (!_autoFullScreenChecked) {
        _autoFullScreenChecked = YES;
        if (![[NSUserDefaults standardUserDefaults] boolForKey:@"disableAutoFullScreen"]) {
            _enteredFullScreen = [self setWindowFullScreen:YES];
        }
    }
#endif
}

#if TARGET_OS_MACCATALYST
// UIKit can tell whether a Mac window is full screen but can't change it, so ask the AppKit window
- (BOOL)setWindowFullScreen:(BOOL)fullScreen {
    UIWindow *window = self.view.window;
    UIWindowScene *scene = window.windowScene;
    if (scene == nil || scene.isFullScreen == fullScreen || (scene.sizeRestrictions != nil && !scene.sizeRestrictions.allowsFullScreen)) {
        return NO;
    }

    id app = [NSClassFromString(@"NSApplication") valueForKey:@"sharedApplication"];
    id nsWindow = nil;
    SEL uiWindowsSelector = NSSelectorFromString(@"uiWindows");
    for (id candidate in [app valueForKey:@"windows"]) {
        if ([candidate respondsToSelector:uiWindowsSelector] && [[candidate valueForKey:@"uiWindows"] containsObject:window]) {
            nsWindow = candidate;
            break;
        }
    }

    SEL toggle = NSSelectorFromString(@"toggleFullScreen:");
    if (![nsWindow respondsToSelector:toggle]) {
        return NO;
    }
    ((void (*)(id, SEL, id))[nsWindow methodForSelector:toggle])(nsWindow, toggle, nil);
    return YES;
}
#endif

#if TARGET_OS_TV
- (void)controllerPauseButtonPressed:(id)sender { }
- (void)controllerPauseButtonDoublePressed:(id)sender {
    Log(LOG_I, @"Menu double-pressed -- backing out of stream");
    [self returnToMainFrame];
}
- (void)controllerPlayPauseButtonPressed:(id)sender {
    Log(LOG_I, @"Play/Pause button pressed -- backing out of stream");
    [self returnToMainFrame];
}
#endif


- (void)viewDidLoad
{
    [super viewDidLoad];

#if !TARGET_OS_TV
    // Created in code on iOS, so set what the storyboard used to
    self.view.multipleTouchEnabled = YES;
    self.view.backgroundColor = [UIColor blackColor];

    // Since iOS 26, controllers also arrive as UIKit presses, so pushing the left stick
    // up became an Up Arrow key press on top of the stick itself. Keep controller
    // input to the Game Controller framework while streaming.
    GCEventInteraction* controllerOnly = [[GCEventInteraction alloc] init];
    controllerOnly.handledEventTypes = GCUIEventTypeGamepad;
    [self.view addInteraction:controllerOnly];
#endif

    [self.navigationController setNavigationBarHidden:YES animated:YES];
    
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    
    _settings = [[[DataManager alloc] init] getSettings];
    
    _stageLabel = [[UILabel alloc] init];
    [_stageLabel setUserInteractionEnabled:NO];
    [_stageLabel setText:[NSString stringWithFormat:@"Starting %@...", self.streamConfig.appName]];
    [_stageLabel sizeToFit];
    _stageLabel.textAlignment = NSTextAlignmentCenter;
    _stageLabel.textColor = [UIColor whiteColor];
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    
    _spinner = [[UIActivityIndicatorView alloc] init];
    [_spinner setUserInteractionEnabled:NO];
#if TARGET_OS_TV
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleLarge];
#else
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleMedium];
#endif
    [_spinner setColor:[UIColor whiteColor]];
    [_spinner sizeToFit];
    [_spinner startAnimating];
    _spinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    _streamView = [[StreamView alloc] initWithFrame:self.view.frame];
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];
    
#if TARGET_OS_TV
    if (!_menuTapGestureRecognizer || !_menuDoubleTapGestureRecognizer || !_playPauseTapGestureRecognizer) {
        _menuTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonPressed:)];
        _menuTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];

        _playPauseTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPlayPauseButtonPressed:)];
        _playPauseTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        
        _menuDoubleTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonDoublePressed:)];
        _menuDoubleTapGestureRecognizer.numberOfTapsRequired = 2;
        [_menuTapGestureRecognizer requireGestureRecognizerToFail:_menuDoubleTapGestureRecognizer];
        _menuDoubleTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    }
    
    [self.view addGestureRecognizer:_menuTapGestureRecognizer];
    [self.view addGestureRecognizer:_menuDoubleTapGestureRecognizer];
    [self.view addGestureRecognizer:_playPauseTapGestureRecognizer];

#else
    _exitSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped:)];
    _exitSwipeRecognizer.edges = UIRectEdgeLeft;
    
    // Only a finger can swipe to end the stream, so dragging a mouse
    // along the edge of the screen won't end it
    _exitSwipeRecognizer.allowedTouchTypes = @[@(UITouchTypeDirect)];
    
    _exitSwipeRecognizer.delaysTouchesBegan = NO;
    _exitSwipeRecognizer.delaysTouchesEnded = NO;
    
    [self.view addGestureRecognizer:_exitSwipeRecognizer];
#endif
    
    _tipLabel = [[UILabel alloc] init];
    [_tipLabel setUserInteractionEnabled:NO];
    
#if TARGET_OS_TV
    [_tipLabel setText:@"Tip: Tap the Play/Pause button on the Apple TV Remote to disconnect from your PC"];
#else
    [_tipLabel setText:@"Tip: Swipe from the left edge to disconnect from your PC"];
#endif
    
    [_tipLabel sizeToFit];
    _tipLabel.textColor = [UIColor whiteColor];
    _tipLabel.textAlignment = NSTextAlignmentCenter;
    _tipLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height * 0.9);
    
    [self startStreamManager];
    _adaptiveBitrate = [[AdaptiveBitrate alloc] initWithBitrate:self.streamConfig.bitRate delegate:self];
    [self startWatchingNetwork];
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidBecomeActive:)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidEnterBackground:)
                                                 name: UIApplicationDidEnterBackgroundNotification
                                               object: nil];

#if !TARGET_OS_TV
    for (NSNotificationName name in @[UISceneWillDeactivateNotification, UISceneDidActivateNotification,
                                      UIWindowDidBecomeKeyNotification, UIWindowDidResignKeyNotification]) {
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(focusChanged:)
                                                     name:name
                                                   object:nil];
    }
#endif

#if 0
    // FIXME: This doesn't work reliably on iPad for some reason. Showing and hiding the keyboard
    // several times in a row will not correctly restore the state of the UIScrollView.
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillShow:)
                                                 name: UIKeyboardWillShowNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillHide:)
                                                 name: UIKeyboardWillHideNotification
                                               object: nil];
#endif
    
    // Only enable scroll and zoom in absolute touch mode
    if (_settings.absoluteTouchMode) {
        _scrollView = [[UIScrollView alloc] initWithFrame:self.view.frame];
#if !TARGET_OS_TV
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:2];
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        [_scrollView setMaximumZoomScale:10.0f];
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
    if (self.overlay != nil) {
        self.overlay.actions = self;
        _overlayController = [self.overlay makeViewController];
        [self addChildViewController:_overlayController];
        _overlayController.view.frame = self.view.bounds;
        [self.view addSubview:_overlayController.view];
        [_overlayController didMoveToParentViewController:self];
    }
    else {
        [self.view addSubview:_stageLabel];
        [self.view addSubview:_spinner];
        [self.view addSubview:_tipLabel];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    
    // The window can be resized at any time on iPad, so keep the stream
    // and its labels sized to the view.
    CGRect bounds = self.view.bounds;
    if (_scrollView != nil) {
        if (!CGRectEqualToRect(_scrollView.frame, bounds)) {
            // A zoom level doesn't carry over to a new window size
            [_scrollView setZoomScale:1.0 animated:NO];
            _scrollView.frame = bounds;
            _streamView.frame = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
            _scrollView.contentSize = bounds.size;
        }
    }
    else {
        _streamView.frame = bounds;
    }
    
    _stageLabel.center = CGPointMake(bounds.size.width / 2, bounds.size.height / 2);
    _spinner.center = CGPointMake(bounds.size.width / 2, bounds.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    _tipLabel.center = CGPointMake(bounds.size.width / 2, bounds.size.height * 0.9);
    _overlayController.view.frame = bounds;
    
    if (_overlayView != nil && !_overlayView.hidden) {
        [self updateOverlayText:_overlayView.text];
    }
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

#if !TARGET_OS_TV
// Since iOS 26 the system decides where controller input goes from the window down, before it
// reaches this view, so the interaction on self.view alone isn't enough. Without one on the window,
// the controller drives UIKit focus and ControllerSupport's handlers get nothing. SDL does the same.
- (void)claimControllerForWindow {
    UIWindow* window = self.view.window;
    if (window == nil || _windowControllerInteraction.view == window) {
        return;
    }
    [self releaseControllerFromWindow];
    GCEventInteraction* interaction = [[GCEventInteraction alloc] init];
    interaction.handledEventTypes = GCUIEventTypeGamepad;
    [window addInteraction:interaction];
    _windowControllerInteraction = interaction;
    Log(LOG_I, @"Gamepad input goes to the stream");
}

- (void)releaseControllerFromWindow {
    if (_windowControllerInteraction != nil) {
        [_windowControllerInteraction.view removeInteraction:_windowControllerInteraction];
        _windowControllerInteraction = nil;
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self releaseControllerFromWindow];
    if (activeStream == self) {
        activeStream = nil;
        [UIMenuSystem.mainSystem setNeedsRevalidate];
    }
}
#endif

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
#if !TARGET_OS_TV
        [self releaseControllerFromWindow];
#endif
        [_controllerSupport cleanup];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_streamMan stopStream];
        [self stopWatchingNetwork];
        [_adaptiveBitrate stop];
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

#if 0
- (void)keyboardWillShow:(NSNotification *)notification {
    _keyboardSize = [[[notification userInfo] objectForKey:UIKeyboardFrameBeginUserInfoKey] CGRectValue].size;

    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height -= self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}

-(void)keyboardWillHide:(NSNotification *)notification {
    // NOTE: UIKeyboardFrameEndUserInfoKey returns a different keyboard size
    // than UIKeyboardFrameBeginUserInfoKey, so it's unsuitable for use here
    // to undo the changes made by keyboardWillShow.
    
    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height += self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}
#endif

- (void)updateStatsOverlay {
    NSString* overlayText = [self->_streamMan getStatsOverlayText];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.overlay != nil) {
            [self.overlay updateStats:overlayText];
        }
        else {
            [self updateOverlayText:overlayText];
        }
    });
}

- (void)startStatsTimer {
    if (_statsUpdateTimer == nil) {
        _statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                             target:self
                                                           selector:@selector(updateStatsOverlay)
                                                           userInfo:nil
                                                            repeats:YES];
    }
}

- (void)updateOverlayText:(NSString*)text {
    if (_overlayView == nil) {
        _overlayView = [[UITextView alloc] init];
#if !TARGET_OS_TV
        [_overlayView setEditable:NO];
#endif
        [_overlayView setUserInteractionEnabled:NO];
        [_overlayView setSelectable:NO];
        [_overlayView setScrollEnabled:NO];
        
        // HACK: If not using stats overlay, center the text
        if (_statsUpdateTimer == nil) {
            [_overlayView setTextAlignment:NSTextAlignmentCenter];
        }
        
        [_overlayView setTextColor:[UIColor lightGrayColor]];
        [_overlayView setBackgroundColor:[UIColor blackColor]];
#if TARGET_OS_TV
        [_overlayView setFont:[UIFont systemFontOfSize:24]];
#else
        [_overlayView setFont:[UIFont systemFontOfSize:12]];
#endif
        [_overlayView setAlpha:0.5];
        [self.view addSubview:_overlayView];
    }
    
    if (text != nil) {
        // We set our bounds to the maximum width in order to work around a bug where
        // sizeToFit interacts badly with the UITextView's line breaks, causing the
        // width to get smaller and smaller each time as more line breaks are inserted.
        [_overlayView setBounds:CGRectMake(self.view.frame.origin.x,
                                           _overlayView.frame.origin.y,
                                           self.view.frame.size.width,
                                           _overlayView.frame.size.height)];
        [_overlayView setText:text];
        [_overlayView sizeToFit];
        [_overlayView setCenter:CGPointMake(self.view.frame.size.width / 2, _overlayView.frame.size.height / 2)];
        [_overlayView setHidden:NO];
    }
    else {
        [_overlayView setHidden:YES];
    }
}

- (void) returnToMainFrame {
    // Stop right away: a game quit from the menu would otherwise end the
    // connection on the host first, which looks like a dropped connection
    _leaving = YES;
    [_streamMan stopStream];
    [_adaptiveBitrate stop];

#if !TARGET_OS_TV
    [self tearDownPictureInPicture];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:ExternalDisplayDidChangeNotification object:nil];
    // Don't leave the last frame on the TV
    for (CALayer* layer in _externalVideoLayers) {
        [layer removeFromSuperlayer];
    }
    _externalVideoLayers = nil;
#endif

#if TARGET_OS_MACCATALYST
    // Leave full screen only if this stream entered it, and the user hasn't left it already
    if (_enteredFullScreen) {
        _enteredFullScreen = NO;
        [self setWindowFullScreen:NO];
    }
#endif
    
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    void (^dismissalHandler)(void) = self.dismissalHandler;
    self.dismissalHandler = nil;
    
    if (self.navigationController.viewControllers.firstObject == self && self.navigationController.presentingViewController != nil) {
        // Presented on its own over the SwiftUI interface
        [self.navigationController.presentingViewController dismissViewControllerAnimated:YES completion:dismissalHandler];
    }
    else {
        [self.navigationController popToRootViewControllerAnimated:YES];
        if (dismissalHandler != nil) {
            dismissalHandler();
        }
    }
}

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
    }
    
#if TARGET_OS_MACCATALYST
    // On the Mac, switching to another app is normal while streaming, so the stream keeps going
    _inactivityTimer = nil;
#elif !TARGET_OS_TV
    // Terminate the stream if the app is inactive for 60 seconds
    Log(LOG_I, @"Starting inactivity termination timer");
    _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:60
                                                      target:self
                                                    selector:@selector(inactiveTimerExpired:)
                                                    userInfo:nil
                                                     repeats:NO];
#endif
}

- (void)inactiveTimerExpired:(NSTimer*)timer {
    Log(LOG_I, @"Terminating stream after inactivity");

    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(NSNotification *)notification {
#if TARGET_OS_MACCATALYST
    // Hiding or minimizing the window on the Mac doesn't end the stream
#else
#if !TARGET_OS_TV
    if (_pipActive) {
        Log(LOG_I, @"Continuing the stream in Picture in Picture");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
        return;
    }
    if (_pipController.isPictureInPicturePossible && _pipController.canStartPictureInPictureAutomaticallyFromInline) {
        // Automatic Picture in Picture can start just after this, so give it a moment
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!self->_pipActive && !self->_leaving &&
                [UIApplication sharedApplication].applicationState == UIApplicationStateBackground) {
                Log(LOG_I, @"Terminating stream for backgrounding");
                [self returnToMainFrame];
            }
        });
        return;
    }
#endif
    
    Log(LOG_I, @"Terminating stream immediately for backgrounding");

    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    [self returnToMainFrame];
#endif
}

#if !TARGET_OS_TV
- (void)edgeSwiped:(UIScreenEdgePanGestureRecognizer*)gesture {
    if (self.overlay != nil) {
        if (gesture.state == UIGestureRecognizerStateBegan) {
            [self.overlay openMenu];
        }
        return;
    }

    // Wait for a deliberate swipe, so a tap or short drag near the edge of
    // the screen (like on a dock at the side of the host's desktop) doesn't
    // end the stream
    if (gesture.state != UIGestureRecognizerStateEnded ||
        [gesture translationInView:self.view].x < MIN_EXIT_SWIPE_DISTANCE) {
        return;
    }
    
    Log(LOG_I, @"User swiped to end stream");
    
    [self returnToMainFrame];
}
#endif

- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_connectedOnce = YES;
        self->_adaptiveBitrate.hostFeatures = self->_streamMan.hostFeatures;
        if (self->_restarting) {
            self->_restarting = NO;
            self->_restartAttempts = 0;
            [self->_adaptiveBitrate restartedAt:self.streamConfig.bitRate];
            [self->_controllerSupport connectionRestarted];
            [self.overlay reconnectingChanged:NO];
            return;
        }

        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
        
        [self->_streamView showOnScreenControls];
        
        [self->_controllerSupport connectionEstablished];
        
        if (self.overlay != nil) {
            [self.overlay connectionStarted];
            if (self.overlay.wantsStats) {
                [self startStatsTimer];
            }
        }
        else if (self->_settings.statsOverlay) {
            [self startStatsTimer];
        }
    });
}

- (void)connectionTerminated:(int)errorCode {
    Log(LOG_I, @"Connection terminated: %d", errorCode);

    if (_leaving) {
        return;
    }

    if (errorCode != ML_ERROR_GRACEFUL_TERMINATION) {
        __block BOOL reconnecting = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{
            reconnecting = [self restartStreamAfterFailure];
        });
        if (reconnecting) {
            return;
        }
    }
    
    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* title;
        NSString* message;
        
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            title = @"Connection Error";
            message = @"Your device's network connection is blocking Moonlight. Streaming may not work while connected to this network.";
        }
        else if (errorCode == ML_ERROR_GRACEFUL_TERMINATION) {
            [self returnToMainFrame];
            return;
        }
        else {
            switch (errorCode) {
                case ML_ERROR_GRACEFUL_TERMINATION:
                    [self returnToMainFrame];
                    return;
                    
                case ML_ERROR_NO_VIDEO_TRAFFIC:
                    title = @"Connection Error";
                    message = @"No video received from host.";
                    if (portFlags != 0) {
                        char failingPorts[256];
                        LiStringifyPortFlags(portFlags, "\n", failingPorts, sizeof(failingPorts));
                        message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
                    }
                    break;
                    
                case ML_ERROR_NO_VIDEO_FRAME:
                    title = @"Connection Error";
                    message = @"Your network connection isn't performing well. Reduce your video bitrate setting or try a faster connection.";
                    break;
                    
                case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
                case ML_ERROR_PROTECTED_CONTENT:
                    title = @"Connection Error";
                    message = @"Something went wrong on your host PC when starting the stream.\n\nMake sure you don't have any DRM-protected content open on your host PC. You can also try restarting your host PC.\n\nIf the issue persists, try reinstalling your GPU drivers and GeForce Experience.";
                    break;
                    
                case ML_ERROR_FRAME_CONVERSION:
                    title = @"Connection Error";
                    message = @"The host PC reported a fatal video encoding error.\n\nTry disabling HDR mode, changing the streaming resolution, or changing your host PC's display resolution.";
                    break;
                    
                default:
                {
                    NSString* errorString;
                    if (abs(errorCode) > 1000) {
                        // We'll assume large errors are hex values
                        errorString = [NSString stringWithFormat:@"%08X", (uint32_t)errorCode];
                    }
                    else {
                        // Smaller values will just be printed as decimal (probably errno.h values)
                        errorString = [NSString stringWithFormat:@"%d", errorCode];
                    }
                    
                    title = @"Connection Terminated";
                    message = [NSString stringWithFormat: @"The connection was terminated\n\nError code: %@", errorString];
                    break;
                }
            }
        }
        
        if (self.overlay != nil) {
            // The app shows the message as a banner, not an alert over the stream
            [self.overlay connectionEndedWithTitle:title message:message];
            [self returnToMainFrame];
            return;
        }
        
        UIAlertController* conTermAlert = [UIAlertController alertControllerWithTitle:title
                                                                              message:message
                                                                       preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:conTermAlert];
        [conTermAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:conTermAlert animated:YES completion:nil];
    });

    [_streamMan stopStream];
}

- (void) stageStarting:(const char*)stageName {
    Log(LOG_I, @"Starting %s", stageName);
    NSString* stage = [NSString stringWithUTF8String:stageName];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.overlay != nil) {
            [self.overlay stageStarting:stage];
            return;
        }

        NSString* lowerCase = [NSString stringWithFormat:@"%s in progress...", stageName];
        NSString* titleCase = [[[lowerCase substringToIndex:1] uppercaseString] stringByAppendingString:[lowerCase substringFromIndex:1]];
        [self->_stageLabel setText:titleCase];
        [self->_stageLabel sizeToFit];
        self->_stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self->_stageLabel.center.y);
    });
}

- (void) stageComplete:(const char*)stageName {
    NSString* stage = [NSString stringWithUTF8String:stageName];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.overlay stageComplete:stage];
    });
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    Log(LOG_I, @"Stage %s failed: %d", stageName, errorCode);

    __block BOOL reconnecting = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        reconnecting = self->_restarting && [self restartStreamAfterFailure];
    });
    if (reconnecting) {
        [_streamMan stopStream];
        return;
    }
    
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portTestFlags);

    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* message = [NSString stringWithFormat:@"%s failed with error %d", stageName, errorCode];
        if (portTestFlags != 0) {
            char failingPorts[256];
            LiStringifyPortFlags(portTestFlags, "\n", failingPorts, sizeof(failingPorts));
            message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
        }
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            message = [message stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
        }
        
        if (self.overlay != nil) {
            [self.overlay launchFailedWithTitle:@"Connection Failed" message:message];
            return;
        }
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Failed"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
    
    [_streamMan stopStream];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);

    __block BOOL reconnecting = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        // The host may still hold the dropped session for a few seconds
        reconnecting = self->_restarting && [self restartStreamAfterFailure];
    });
    if (reconnecting) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        if (self.overlay != nil) {
            [self.overlay launchFailedWithTitle:@"Couldn't Start the Game" message:message];
            return;
        }
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Error"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    Log(LOG_I, @"Rumble on gamepad %d: %04x %04x", controllerNumber, lowFreqMotor, highFreqMotor);
    
    [_controllerSupport rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    Log(LOG_I, @"Trigger rumble on gamepad %d: %04x %04x", controllerNumber, leftTrigger, rightTrigger);
    
    [_controllerSupport rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    Log(LOG_I, @"Set motion state on gamepad %d: %02x %u Hz", controllerNumber, motionType, reportRateHz);
    
    [_controllerSupport setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    Log(LOG_I, @"Set controller LED on gamepad %d: l%02x%02x%02x", controllerNumber, r, g, b);
    
    [_controllerSupport setControllerLed:controllerNumber r:r g:g b:b];
}

- (void) setAdaptiveTriggers:(uint16_t)controllerNumber eventFlags:(uint8_t)eventFlags typeLeft:(uint8_t)typeLeft typeRight:(uint8_t)typeRight left:(NSData*)left right:(NSData*)right {
    Log(LOG_I, @"Set adaptive triggers on gamepad %d: %02x %02x %02x", controllerNumber, eventFlags, typeLeft, typeRight);
    
    [_controllerSupport setAdaptiveTriggers:controllerNumber eventFlags:eventFlags typeLeft:typeLeft typeRight:typeRight left:left right:right];
}

- (void)connectionStatusUpdate:(int)status {
    Log(LOG_W, @"Connection status update: %d", status);
    
    StreamProblemCause cause = status == CONN_STATUS_POOR ? [self->_streamMan likelyProblemCause] : StreamProblemCauseNetwork;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_adaptiveBitrate connectionPoor:status == CONN_STATUS_POOR fromNetwork:cause == StreamProblemCauseNetwork];
    });

    if (self.overlay != nil) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.overlay connectionQualityChanged:status == CONN_STATUS_POOR cause:cause];
        });
        return;
    }

    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        switch (status) {
            case CONN_STATUS_OKAY:
                [self updateOverlayText:nil];
                break;
                
            case CONN_STATUS_POOR:
                if (self->_streamConfig.bitRate > 5000) {
                    [self updateOverlayText:@"Slow connection to PC\nReduce your bitrate"];
                }
                else {
                    [self updateOverlayText:@"Poor connection to PC"];
                }
                break;
        }
    });
}

- (void) updatePreferredDisplayMode:(BOOL)streamActive {
#if TARGET_OS_TV
    UIWindow* window = self.view.window ?: [SceneDelegate activeWindow];
    AVDisplayManager* displayManager = [window avDisplayManager];
    
    // This logic comes from Kodi and MrMC
    if (streamActive) {
        int dynamicRange;
        
        if (LiGetCurrentHostDisplayHdrMode()) {
            dynamicRange = 2; // HDR10
        }
        else {
            dynamicRange = 0; // SDR
        }
        
        AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:[_settings.framerate floatValue]
                                                                          videoDynamicRange:dynamicRange];
        displayManager.preferredDisplayCriteria = displayCriteria;
    }
    else {
        // Switch back to the default display mode
        displayManager.preferredDisplayCriteria = nil;
    }
#endif
}

- (void) setHdrMode:(bool)enabled {
    Log(LOG_I, @"HDR is now: %s", enabled ? "active" : "inactive");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePreferredDisplayMode:YES];
    });
}

- (void) videoContentShown {
    [_retiredStreamMan removeVideo];
    _retiredStreamMan = nil;
    // This runs on every keyframe
    if (_videoShownOnce) {
        return;
    }
    _videoShownOnce = YES;
    [_spinner stopAnimating];
    [self.view setBackgroundColor:[UIColor blackColor]];
    [self.overlay videoContentShown];
#if !TARGET_OS_TV
    [self setUpPictureInPicture];
    [self updateExternalDisplay];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateExternalDisplay) name:ExternalDisplayDidChangeNotification object:nil];
#endif
}

#pragma mark - Restarting the stream

- (void)startStreamManager {
    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
}

// Starts the stream again with the same settings. The game keeps running on the PC.
- (void)restartStreamAfter:(NSTimeInterval)delay {
    if (!_restarting) {
        _restarting = YES;
        [self.overlay reconnectingChanged:YES];
    }
    _restartAttempts++;

    // Keep the old stream's last frame up until the new one has video
    if (_retiredStreamMan == nil) {
        _retiredStreamMan = _streamMan;
    }
    else {
        [_streamMan removeVideo];
    }
    [_streamMan stopStream];
    _streamMan = nil;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self->_leaving) {
            return;
        }
        if (!self->_pathSatisfied) {
            // Try again once there's a network
            self->_restartWaitingForNetwork = YES;
            return;
        }
        [self startStreamManager];
    });
}

// Main thread. Returns NO when the stream should end with an error instead.
- (BOOL)restartStreamAfterFailure {
    // About 30 seconds in all, which also covers the host holding on to the dropped session
    static const NSTimeInterval delays[] = { 1, 2, 4, 8, 8, 8 };
    static const int maxAttempts = sizeof(delays) / sizeof(delays[0]);

    if (_leaving || !_connectedOnce || _restartAttempts >= maxAttempts) {
        return NO;
    }
    Log(LOG_I, @"Reconnecting, attempt %d", _restartAttempts + 1);
    [self restartStreamAfter:delays[_restartAttempts]];
    return YES;
}

- (void)startWatchingNetwork {
    _pathSatisfied = YES;
    _pathMonitor = nw_path_monitor_create();
    nw_path_monitor_set_queue(_pathMonitor, dispatch_get_main_queue());
    __weak typeof(self) weakSelf = self;
    nw_path_monitor_set_update_handler(_pathMonitor, ^(nw_path_t path) {
        [weakSelf networkPathChanged:path];
    });
    nw_path_monitor_start(_pathMonitor);
}

- (void)stopWatchingNetwork {
    if (_pathMonitor != nil) {
        nw_path_monitor_cancel(_pathMonitor);
        _pathMonitor = nil;
    }
}

- (void)networkPathChanged:(nw_path_t)path {
    BOOL satisfied = nw_path_get_status(path) == nw_path_status_satisfied;
    const nw_interface_type_t types[] = { nw_interface_type_wired, nw_interface_type_wifi, nw_interface_type_cellular };
    nw_interface_type_t interface = nw_interface_type_other;
    for (size_t i = 0; i < sizeof(types) / sizeof(types[0]); i++) {
        if (nw_path_uses_interface_type(path, types[i])) {
            interface = types[i];
            break;
        }
    }

    BOOL interfaceChanged = _pathKnown && _pathSatisfied && satisfied && interface != _pathInterface;
    _pathKnown = YES;
    _pathSatisfied = satisfied;
    _pathInterface = interface;

    if (_leaving || !satisfied) {
        return;
    }
    if (_restartWaitingForNetwork) {
        _restartWaitingForNetwork = NO;
        [self startStreamManager];
    }
    else if (interfaceChanged && _connectedOnce && !_restarting) {
        // The stream's packets still go to the old address, so start over on the new network
        Log(LOG_I, @"Network changed, reconnecting");
        _restartAttempts = 0;
        [self restartStreamAfter:0];
    }
}

#pragma mark - AdaptiveBitrateDelegate

- (void)adaptiveBitrateChanged:(int)kbps {
    self.streamConfig.bitRate = kbps;
    [self.overlay bitrateChanged:kbps];
}

- (void)adaptiveBitrateNeedsRestartAt:(int)kbps {
    if (_leaving || _restarting) {
        return;
    }
    Log(LOG_I, @"Restarting the stream at %d kbps", kbps);
    self.streamConfig.bitRate = kbps;
    [self.overlay bitrateChanged:kbps];
    _restartAttempts = 0;
    [self restartStreamAfter:0];
}

#if !TARGET_OS_TV
#pragma mark - External display

- (NSArray<CALayer*>*)videoLayersIn:(CALayer*)host {
    NSMutableArray* layers = [NSMutableArray array];
    for (CALayer* layer in host.sublayers) {
        if ([layer isKindOfClass:[AVSampleBufferDisplayLayer class]] || [layer isKindOfClass:[CAMetalLayer class]]) {
            [layers addObject:layer];
        }
    }
    return layers;
}

// Moves the video to a connected TV or monitor, and back when it goes away
- (void)updateExternalDisplay {
    UIView* host = [ExternalDisplay videoHostView];
    BOOL wantsExternal = host != nil && ![[NSUserDefaults standardUserDefaults] boolForKey:@"disableExternalDisplay"];
    
    if (wantsExternal && _externalVideoLayers == nil) {
        NSArray* layers = [self videoLayersIn:_streamView.layer];
        if (layers.count == 0) {
            return;
        }
        Log(LOG_I, @"Showing the stream on the external display");
        // Picture in Picture can't follow the video to another screen
        [self tearDownPictureInPicture];
        for (CALayer* layer in layers) {
            [layer removeFromSuperlayer];
            [host.layer addSublayer:layer];
        }
        _externalVideoLayers = layers;
        [ExternalDisplay layoutVideoLayersInView:host aspectRatio:(CGFloat)self.streamConfig.width / self.streamConfig.height];
        [self showExternalDisplayLabel:YES];
    }
    else if (!wantsExternal && _externalVideoLayers != nil) {
        Log(LOG_I, @"Showing the stream on this screen again");
        for (CALayer* layer in _externalVideoLayers) {
            [layer removeFromSuperlayer];
            [_streamView.layer insertSublayer:layer atIndex:0];
        }
        _externalVideoLayers = nil;
        [_streamView setNeedsLayout];
        [self showExternalDisplayLabel:NO];
        [self setUpPictureInPicture];
    }
}

- (void)showExternalDisplayLabel:(BOOL)show {
    if (!show) {
        [_externalDisplayLabel removeFromSuperview];
        _externalDisplayLabel = nil;
        return;
    }
    if (_externalDisplayLabel != nil) {
        return;
    }
    _externalDisplayLabel = [[UILabel alloc] init];
    _externalDisplayLabel.text = @"Playing on the external display.\nTouch and controls still work here.";
    _externalDisplayLabel.numberOfLines = 0;
    _externalDisplayLabel.textAlignment = NSTextAlignmentCenter;
    _externalDisplayLabel.textColor = [UIColor secondaryLabelColor];
    _externalDisplayLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _externalDisplayLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _externalDisplayLabel.userInteractionEnabled = NO;
    [_streamView addSubview:_externalDisplayLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_externalDisplayLabel.centerXAnchor constraintEqualToAnchor:_streamView.centerXAnchor],
        [_externalDisplayLabel.centerYAnchor constraintEqualToAnchor:_streamView.centerYAnchor],
    ]];
}
#endif

#if !TARGET_OS_TV
#pragma mark - Picture in Picture

- (void)setUpPictureInPicture {
    if (_pipController != nil || ![AVPictureInPictureController isPictureInPictureSupported] ||
        [[NSUserDefaults standardUserDefaults] boolForKey:@"disablePictureInPicture"]) {
        return;
    }
    
    // Only the system renderer draws into a layer that Picture in Picture can show
    AVSampleBufferDisplayLayer* layer = nil;
    for (CALayer* sublayer in _streamView.layer.sublayers) {
        if ([sublayer isKindOfClass:[AVSampleBufferDisplayLayer class]]) {
            layer = (AVSampleBufferDisplayLayer*)sublayer;
        }
    }
    if (layer == nil) {
        return;
    }
    
    AVPictureInPictureControllerContentSource* source =
        [[AVPictureInPictureControllerContentSource alloc] initWithSampleBufferDisplayLayer:layer playbackDelegate:self];
    _pipController = [[AVPictureInPictureController alloc] initWithContentSource:source];
    _pipController.delegate = self;
    _pipController.canStartPictureInPictureAutomaticallyFromInline = YES;
    // A live game has no timeline to scrub
    _pipController.requiresLinearPlayback = YES;
}

- (void)tearDownPictureInPicture {
    if (_pipController.isPictureInPictureActive) {
        [_pipController stopPictureInPicture];
    }
    if (_pipActive) {
    }
    _pipController.delegate = nil;
    _pipController = nil;
    _pipActive = NO;
}

- (void)pictureInPictureControllerWillStartPictureInPicture:(AVPictureInPictureController *)controller {
    _pipActive = YES;
    // Keep streaming while the window floats over other apps
    [_inactivityTimer invalidate];
    _inactivityTimer = nil;
    _controllerSupport.inputPaused = YES;
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)controller {
    _pipActive = NO;
    [self applyInputPause];
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) {
        // Closed from another app, so end the stream like leaving the app would
        Log(LOG_I, @"Picture in Picture closed in the background, ending the stream");
        [self returnToMainFrame];
    }
}

- (void)pictureInPictureController:(AVPictureInPictureController *)controller failedToStartPictureInPictureWithError:(NSError *)error {
    Log(LOG_W, @"Picture in Picture failed: %@", error);
    _pipActive = NO;
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) {
        [self returnToMainFrame];
    }
}

- (void)pictureInPictureController:(AVPictureInPictureController *)controller restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:(void (^)(BOOL))completionHandler {
    completionHandler(YES);
}

- (void)pictureInPictureController:(AVPictureInPictureController *)controller setPlaying:(BOOL)playing {
    // The game keeps running on the PC either way
}

- (CMTimeRange)pictureInPictureControllerTimeRangeForPlayback:(AVPictureInPictureController *)controller {
    // An infinite range marks live content
    return CMTimeRangeMake(kCMTimeNegativeInfinity, kCMTimePositiveInfinity);
}

- (BOOL)pictureInPictureControllerIsPlaybackPaused:(AVPictureInPictureController *)controller {
    return NO;
}

- (void)pictureInPictureController:(AVPictureInPictureController *)controller didTransitionToRenderSize:(CMVideoDimensions)newRenderSize {
}

- (void)pictureInPictureController:(AVPictureInPictureController *)controller skipByInterval:(CMTime)skipInterval completionHandler:(void (^)(void))completionHandler {
    completionHandler();
}
#endif

#pragma mark - StreamOverlayActions

- (void)disconnectFromStream {
    [self returnToMainFrame];
}

- (void)toggleKeyboard {
    [_streamView toggleKeyboard];
}

- (void)typeText:(NSString*)text {
    const char* utf8 = [text UTF8String];
    if (utf8 != NULL) {
        LiSendUtf8TextEvent(utf8, (unsigned int)strlen(utf8));
    }
}

- (void)pasteClipboard {
#if !TARGET_OS_TV
    NSString* text = UIPasteboard.generalPasteboard.string;
    if (text.length == 0) {
        return;
    }
    HostFeatures* features = _streamMan.hostFeatures;
    if (!features.canSendClipboard) {
        [self typeText:text];
        return;
    }
    // Hosts with clipboard sync take the text whole and paste it, which keeps line breaks
    // and characters typing can't reach
    [features sendClipboardText:text completion:^(BOOL sent) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (sent) {
                [self sendKeyCombo:@[@0xA2, @0x56]]; // Left Ctrl, V
            }
            else {
                [self typeText:text];
            }
        });
    }];
#endif
}

- (BOOL)canCopyHostClipboard {
    return _streamMan.hostFeatures.canReadClipboard;
}

- (void)copyHostClipboard {
#if !TARGET_OS_TV
    [_streamMan.hostFeatures readClipboardText:^(NSString* text) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (text.length > 0) {
                UIPasteboard.generalPasteboard.string = text;
            }
            [self.overlay hostClipboardCopied:text.length > 0];
        });
    }];
#endif
}

- (void)sendKeyCombo:(NSArray<NSNumber*>*)keyCodes {
    char modifiers = 0;
    for (NSNumber* keyCode in keyCodes) {
        LiSendKeyboardEvent(0x8000 | keyCode.shortValue, KEY_ACTION_DOWN, modifiers);
        modifiers |= [self modifierForKey:keyCode.shortValue];
    }
    for (NSNumber* keyCode in keyCodes.reverseObjectEnumerator) {
        modifiers &= ~[self modifierForKey:keyCode.shortValue];
        LiSendKeyboardEvent(0x8000 | keyCode.shortValue, KEY_ACTION_UP, modifiers);
    }
}

- (char)modifierForKey:(short)keyCode {
    switch (keyCode) {
        case 0xA0: case 0xA1: return MODIFIER_SHIFT;
        case 0xA2: case 0xA3: return MODIFIER_CTRL;
        case 0xA4: case 0xA5: return MODIFIER_ALT;
        case 0x5B: case 0x5C: return MODIFIER_META;
        default: return 0;
    }
}

- (void)setStatsVisible:(BOOL)visible {
    if (visible) {
        [self startStatsTimer];
        [self updateStatsOverlay];
    }
    else {
        [_statsUpdateTimer invalidate];
        _statsUpdateTimer = nil;
    }
}

- (void)gamepadPresenceChanged {
#if !TARGET_OS_TV
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
#endif
}

- (void)mousePresenceChanged {
#if !TARGET_OS_TV
    [self setNeedsUpdateOfPrefersPointerLocked];
#endif
}

- (void)setControllerMouseMode:(BOOL)enabled {
    _controllerSupport.mouseMode = enabled;
}

- (void)setInputPaused:(BOOL)paused {
#if !TARGET_OS_TV
    _menuPausedInput = paused;
    [self applyInputPause];
#else
    _controllerSupport.inputPaused = paused;
    _streamView.inputPaused = paused;
#endif
    if (!paused) {
        // Typing goes to the PC again, even if the menu took keyboard focus
        [_streamView becomeFirstResponder];
    }
}

#if !TARGET_OS_TV
// Input reaches the PC only while the menu is closed and this window has focus
- (void)applyInputPause {
    BOOL paused = _menuPausedInput || _unfocused;
    _controllerSupport.inputPaused = paused || _pipActive;
    _streamView.inputPaused = paused;
    // Free the pointer while input is held, so the menu or another app can use it
    [self setNeedsUpdateOfPrefersPointerLocked];
    [self.navigationController setNeedsUpdateOfPrefersPointerLocked];
}

// Another app or window took focus, or this one got it back
- (void)focusChanged:(NSNotification *)notification {
    UIWindow *window = self.view.window;
    if (window == nil || (notification.object != window && notification.object != window.windowScene)) {
        return;
    }
    if ([notification.name isEqualToString:UISceneWillDeactivateNotification]) {
        _sceneInactive = YES;
    } else if ([notification.name isEqualToString:UISceneDidActivateNotification]) {
        _sceneInactive = NO;
    }

    BOOL unfocused = _sceneInactive || !window.isKeyWindow;
    if (unfocused == _unfocused) {
        return;
    }
    _unfocused = unfocused;
    Log(LOG_I, unfocused ? @"Stream lost focus, holding input" : @"Stream has focus again");
    [self applyInputPause];
    if (!unfocused && !_menuPausedInput) {
        [_streamView becomeFirstResponder];
    }
}
#endif

- (BOOL)supportsOnScreenControls {
    return [_streamView supportsOnScreenControls];
}

- (NSInteger)onScreenControlsLevel {
    return [_streamView getCurrentOscState];
}

- (void)setOnScreenControlsLevel:(NSInteger)level {
    [_streamView setOnScreenControlsLevel:(OnScreenControlsLevel)level];
}

- (void)reloadOnScreenControlsLayout {
    [_streamView reloadOnScreenControlsLayout];
}

- (NSInteger)touchMode {
    return [_streamView touchMode];
}

- (void)setTouchMode:(NSInteger)mode {
    [_streamView setTouchMode:mode];
}

- (void)setFillsScreen:(BOOL)fillsScreen {
    _streamView.fillsScreen = fillsScreen;
}

// Ctrl-Alt-Shift-M opens the menu, and closes it again when it's open
- (void)streamMenuShortcutPressed {
#if !TARGET_OS_TV
    if (_menuPausedInput) {
        [self.overlay closeMenu];
        return;
    }
#endif
    [self.overlay openMenu];
}

#if !TARGET_OS_TV
#pragma mark - Stream menu in the menu bar

// The stream's commands live in the menu bar on the Mac and iPad, so the system matches their
// shortcuts before the key reaches the stream view and goes to the PC
static __weak StreamFrameViewController* activeStream;

+ (nullable StreamFrameViewController*)activeStream {
    return activeStream;
}

+ (BOOL)isStreamCommand:(SEL)action {
    return action == @selector(toggleStreamMenuCommand:) ||
        action == @selector(toggleStatsCommand:) ||
        action == @selector(pasteClipboardCommand:) ||
        action == @selector(copyHostClipboardCommand:) ||
        action == @selector(sendKeysCommand:) ||
        action == @selector(disconnectCommand:);
}

+ (UIKeyCommand*)streamKeyCommand:(NSString*)title input:(NSString*)input action:(SEL)action {
    UIKeyCommand* command = [UIKeyCommand commandWithTitle:title
                                                     image:nil
                                                    action:action
                                                     input:input
                                             modifierFlags:UIKeyModifierControl | UIKeyModifierAlternate | UIKeyModifierShift
                                              propertyList:nil];
    command.wantsPriorityOverSystemBehavior = YES;
    return command;
}

+ (UIMenu*)streamMenu {
    NSArray<UIMenuElement*>* menuItems = @[
        [self streamKeyCommand:NSLocalizedString(@"Show Stream Menu", nil) input:@"m" action:@selector(toggleStreamMenuCommand:)],
        [self streamKeyCommand:NSLocalizedString(@"Show Statistics", nil) input:@"s" action:@selector(toggleStatsCommand:)],
    ];

    // Windows virtual-key codes, pressed in order and released in reverse
    NSArray* keys = @[
        @[NSLocalizedString(@"Esc", nil), @[@0x1B]],
        @[NSLocalizedString(@"Windows", nil), @[@0x5B]],
        @[NSLocalizedString(@"Alt-Tab", nil), @[@0xA4, @0x09]],
        @[NSLocalizedString(@"Ctrl-Alt-Delete", nil), @[@0xA2, @0xA4, @0x2E]],
        @[NSLocalizedString(@"Alt-F4", nil), @[@0xA4, @0x73]],
        @[NSLocalizedString(@"Task Manager", nil), @[@0xA2, @0xA0, @0x1B]],
    ];
    NSMutableArray<UIMenuElement*>* keyItems = [NSMutableArray array];
    for (NSArray* key in keys) {
        [keyItems addObject:[UICommand commandWithTitle:key[0] image:nil action:@selector(sendKeysCommand:) propertyList:key[1]]];
    }
    UIMenu* sendKeys = [UIMenu menuWithTitle:NSLocalizedString(@"Send Keys", nil) children:keyItems];

    NSArray<UIMenuElement*>* clipboardItems = @[
        [self streamKeyCommand:NSLocalizedString(@"Paste to PC", nil) input:@"v" action:@selector(pasteClipboardCommand:)],
        [UICommand commandWithTitle:NSLocalizedString(@"Copy from PC", nil) image:nil action:@selector(copyHostClipboardCommand:) propertyList:nil],
        sendKeys,
    ];

    NSArray<UIMenuElement*>* endItems = @[
        [self streamKeyCommand:NSLocalizedString(@"Disconnect", nil) input:@"q" action:@selector(disconnectCommand:)],
    ];

    return [UIMenu menuWithTitle:NSLocalizedString(@"Stream", nil)
                           image:nil
                      identifier:@"com.moonlight-stream.stream"
                         options:0
                        children:@[
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:menuItems],
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:clipboardItems],
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:endItems],
    ]];
}

- (BOOL)canPerformAction:(SEL)action withSender:(id)sender {
    if (action == @selector(copyHostClipboardCommand:)) {
        return self.overlay != nil && [self canCopyHostClipboard];
    }
    if ([StreamFrameViewController isStreamCommand:action]) {
        return self.overlay != nil;
    }
    return [super canPerformAction:action withSender:sender];
}

- (void)validateCommand:(UICommand *)command {
    [super validateCommand:command];
    if (command.action == @selector(toggleStreamMenuCommand:)) {
        command.title = _menuPausedInput ? NSLocalizedString(@"Hide Stream Menu", nil) : NSLocalizedString(@"Show Stream Menu", nil);
    }
    else if (command.action == @selector(toggleStatsCommand:)) {
        command.state = self.overlay.wantsStats ? UIMenuElementStateOn : UIMenuElementStateOff;
    }
}

// The shortcut's modifiers already went to the PC as they were pressed
- (void)toggleStreamMenuCommand:(id)sender {
    [_streamView releaseModifiersOnHost];
    [self streamMenuShortcutPressed];
}

- (void)toggleStatsCommand:(id)sender {
    [_streamView releaseModifiersOnHost];
    [self.overlay toggleStats];
}

- (void)pasteClipboardCommand:(id)sender {
    [_streamView releaseModifiersOnHost];
    [self.overlay closeMenu];
    [self pasteClipboard];
}

- (void)copyHostClipboardCommand:(id)sender {
    [self.overlay closeMenu];
    [self copyHostClipboard];
}

- (void)sendKeysCommand:(UICommand*)sender {
    [self.overlay closeMenu];
    [self sendKeyCombo:sender.propertyList];
}

- (void)disconnectCommand:(id)sender {
    [_streamView releaseModifiersOnHost];
    [self.overlay closeMenu];
    [self disconnectFromStream];
}
#endif

- (void)pasteShortcutPressed {
    [self pasteClipboard];
}

- (void) streamExitRequested {
    if (self.overlay != nil) {
        // The combo opens the stream menu, which has Disconnect
        [self.overlay openMenu];
        return;
    }
    
    Log(LOG_I, @"Gamepad combo requested stream exit");
    
    [self returnToMainFrame];
}

- (void)userInteractionBegan {
    // Disable hiding home bar when user is interacting.
    // iOS will force it to be shown anyway, but it will
    // also discard our edges deferring system gestures unless
    // we willingly give up home bar hiding preference.
    _userIsInteracting = YES;
#if !TARGET_OS_TV
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
#endif
}

- (void)userInteractionEnded {
    // Enable home bar hiding again if conditions allow
    _userIsInteracting = NO;
#if !TARGET_OS_TV
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
#endif
}

#if !TARGET_OS_TV
// Require a confirmation when streaming to activate a system gesture
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

// The app's screens show the status bar, but the stream covers the whole display
- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if ([_controllerSupport getConnectedGamepadCount] > 0 &&
        [_streamView getCurrentOscState] == OnScreenControlsLevelOff &&
        _userIsInteracting == NO) {
        // Autohide the home bar when a gamepad is connected
        // and the on-screen controls are disabled. We can't
        // do this all the time because any touch on the display
        // will cause the home indicator to reappear, and our
        // preferredScreenEdgesDeferringSystemGestures will also
        // be suppressed (leading to possible errant exits of the
        // stream).
        return YES;
    }
    
    return NO;
}

- (UIVerticalBarBehavior)preferredVerticalBarBehavior API_AVAILABLE(ios(27.1)) {
    // The stream is fullscreen video, so keep the vertical bar on
    // displays like the inner display of iPhone Duo out of the way
    return UIVerticalBarBehaviorDisabled;
}

// The app's screens rotate to portrait, but streams stay landscape like the PC's display
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}

- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    // Ask the scene, since touching self.view here would load the view and start the stream early
    UIInterfaceOrientation current = [SceneDelegate activeWindow].windowScene.effectiveGeometry.interfaceOrientation;
    return UIInterfaceOrientationIsLandscape(current) ? current : UIInterfaceOrientationLandscapeRight;
}

- (BOOL)prefersInterfaceOrientationLocked {
    // Don't let the stream rotate when the device is tilted mid-game
    return YES;
}

- (BOOL)prefersPointerLocked {
    // Pointer lock breaks the UIKit mouse APIs, which is a problem because
    // GCMouse is horribly broken on iOS 14.0 for certain mice. Only lock
    // the cursor if there is a GCMouse present.
    return !_menuPausedInput && !_unfocused && [GCMouse mice].count > 0;
}
#endif

@end
