//
//  DataManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/28/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "AppDelegate.h"
#import "TemporaryHost.h"
#import "TemporaryApp.h"
#import "TemporarySettings.h"

@interface DataManager : NSObject

- (NSArray*) getHosts;
- (void) updateHost:(TemporaryHost*)host;
- (void) updateAppsForExistingHost:(TemporaryHost *)host;
- (void) removeHost:(TemporaryHost*)host;
- (void) removeApp:(TemporaryApp*)app;

- (TemporarySettings*) getSettings;
- (TemporarySettings*) getSettingsForHost:(TemporaryHost*)host;
// Also checks a profile picked for this one launch, then a Focus, then one saved for the game.
- (TemporarySettings*) getSettingsForHost:(TemporaryHost*)host appId:(NSString*)appId;

// Creates the first stream profile from the legacy settings if there is none,
// and makes sure a default profile is set.
- (void) ensureStreamProfiles;

- (void) updateUniqueId:(NSString*)uniqueId;
- (NSString*) getUniqueId;

@end
