//
//  TemporarySettings.m
//  Moonlight
//
//  Created by Cameron Gutman on 12/1/15.
//  Copyright © 2015 Moonlight Stream. All rights reserved.
//

#import "TemporarySettings.h"
#import "OnScreenControls.h"

@implementation TemporarySettings

- (id) initFromSettings:(Settings*)settings profile:(StreamProfile*)profile {
    self = [self init];
    
    self.parent = settings;
    
    self.bitrate = [NSNumber numberWithInt:profile.bitrate];
    self.framerate = [NSNumber numberWithInt:profile.framerate];
    self.height = [NSNumber numberWithInt:profile.height];
    self.width = [NSNumber numberWithInt:profile.width];
    self.audioConfig = [NSNumber numberWithInt:profile.audioConfig];
    self.preferredCodec = (typeof(self.preferredCodec))profile.preferredCodec;
    self.useFramePacing = profile.useFramePacing;
    self.playAudioOnPC = profile.playAudioOnPC;
    self.enableHdr = profile.enableHdr;
    self.optimizeGames = profile.optimizeGames;
    self.multiController = settings.multiController;
    self.swapABXYButtons = settings.swapABXYButtons;
    self.btMouseSupport = settings.btMouseSupport;
    self.statsOverlay = settings.statsOverlay;
#if TARGET_OS_TV
    self.onscreenControls = [NSNumber numberWithInteger:OnScreenControlsLevelOff];
#else
    self.onscreenControls = settings.onscreenControls;
    self.absoluteTouchMode = settings.absoluteTouchMode;
#endif
    self.uniqueId = settings.uniqueId;
    
    return self;
}

@end
