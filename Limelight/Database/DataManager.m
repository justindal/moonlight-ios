//
//  DataManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/28/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "DataManager.h"
#import "TemporaryApp.h"
#import "TemporarySettings.h"

@implementation DataManager {
    NSManagedObjectContext *_managedObjectContext;
    AppDelegate *_appDelegate;
}

- (id) init {
    self = [super init];
    
    // HACK: Avoid calling [UIApplication delegate] off the UI thread to keep
    // Main Thread Checker happy.
    if ([NSThread isMainThread]) {
        _appDelegate = (AppDelegate *)[[UIApplication sharedApplication] delegate];
    }
    else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            self->_appDelegate = (AppDelegate *)[[UIApplication sharedApplication] delegate];
        });
    }
    
    _managedObjectContext = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
    [_managedObjectContext setParentContext:[_appDelegate managedObjectContext]];
    
    return self;
}

- (void) updateUniqueId:(NSString*)uniqueId {
    [_managedObjectContext performBlockAndWait:^{
        [self retrieveSettings].uniqueId = uniqueId;
        [self saveData];
    }];
}

- (NSString*) getUniqueId {
    __block NSString *uid;
    
    [_managedObjectContext performBlockAndWait:^{
        uid = [self retrieveSettings].uniqueId;
    }];

    return uid;
}

- (void) updateHost:(TemporaryHost *)host {
    [_managedObjectContext performBlockAndWait:^{
        // Add a new persistent managed object if one doesn't exist
        Host* parent = [self getHostForTemporaryHost:host withHostRecords:[self fetchRecords:@"Host"]];
        if (parent == nil) {
            NSEntityDescription* entity = [NSEntityDescription entityForName:@"Host" inManagedObjectContext:self->_managedObjectContext];
            parent = [[Host alloc] initWithEntity:entity insertIntoManagedObjectContext:self->_managedObjectContext];
        }
        
        // Push changes from the temp host to the persistent one
        [host propagateChangesToParent:parent];
        
        [self saveData];
    }];
}

- (void) updateAppsForExistingHost:(TemporaryHost *)host {
    [_managedObjectContext performBlockAndWait:^{
        Host* parent = [self getHostForTemporaryHost:host withHostRecords:[self fetchRecords:@"Host"]];
        if (parent == nil) {
            // The host must exist to be updated
            return;
        }
        
        NSMutableSet *applist = [[NSMutableSet alloc] init];
        NSArray *appRecords = [self fetchRecords:@"App"];
        for (TemporaryApp* app in host.appList) {
            // Add a new persistent managed object if one doesn't exist
            App* parentApp = [self getAppForTemporaryApp:app withAppRecords:appRecords];
            if (parentApp == nil) {
                NSEntityDescription* entity = [NSEntityDescription entityForName:@"App" inManagedObjectContext:self->_managedObjectContext];
                parentApp = [[App alloc] initWithEntity:entity insertIntoManagedObjectContext:self->_managedObjectContext];
            }
            
            [app propagateChangesToParent:parentApp withHost:parent];
            
            [applist addObject:parentApp];
        }
        
        parent.appList = applist;
        
        [self saveData];
    }];
}

- (TemporarySettings*) getSettings {
    return [self getSettingsForHost:nil];
}

- (TemporarySettings*) getSettingsForHost:(TemporaryHost*)host {
    return [self getSettingsForHost:host appId:nil];
}

- (TemporarySettings*) getSettingsForHost:(TemporaryHost*)host appId:(NSString*)appId {
    __block TemporarySettings *tempSettings;
    
    [_managedObjectContext performBlockAndWait:^{
        Settings* settings = [self retrieveSettings];
        StreamProfile* profile = [self retrieveDefaultProfile:settings];
        if (host != nil) {
            Host* managedHost = [self getHostForTemporaryHost:host withHostRecords:[self fetchRecords:@"Host"]];
            if (managedHost.streamProfile != nil) {
                profile = managedHost.streamProfile;
            }
        }
        if (host != nil && appId != nil) {
            NSDictionary* gameProfiles = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"gameProfiles"];
            NSString* gameId = [NSString stringWithFormat:@"%@/%@", host.uuid, appId];
            StreamProfile* gameProfile = [self retrieveProfileWithUUID:gameProfiles[gameId]];
            if (gameProfile != nil) {
                profile = gameProfile;
            }
        }
        StreamProfile* focusProfile = [self retrieveFocusProfile];
        if (focusProfile != nil) {
            profile = focusProfile;
        }
        StreamProfile* launchProfile = [self retrieveProfileWithUUID:[[NSUserDefaults standardUserDefaults] stringForKey:@"launchProfileUUID"]];
        if (launchProfile != nil) {
            profile = launchProfile;
        }
        tempSettings = [[TemporarySettings alloc] initFromSettings:settings profile:profile];
    }];
    
    return tempSettings;
}

- (void) ensureStreamProfiles {
    [_managedObjectContext performBlockAndWait:^{
        [self retrieveDefaultProfile:[self retrieveSettings]];
    }];
}

// The profile a Focus filter picked, which every PC uses while that Focus is on.
// Only call from within performBlockAndWait!!!
- (StreamProfile*) retrieveFocusProfile {
    return [self retrieveProfileWithUUID:[[NSUserDefaults standardUserDefaults] stringForKey:@"focusProfileUUID"]];
}

// Only call from within performBlockAndWait!!!
- (StreamProfile*) retrieveProfileWithUUID:(NSString*)uuid {
    if (![uuid isKindOfClass:[NSString class]] || uuid.length == 0) {
        return nil;
    }
    
    NSFetchRequest* fetchRequest = [[NSFetchRequest alloc] initWithEntityName:@"StreamProfile"];
    fetchRequest.predicate = [NSPredicate predicateWithFormat:@"uuid == %@", uuid];
    return [[_managedObjectContext executeFetchRequest:fetchRequest error:nil] firstObject];
}

// Only call from within performBlockAndWait!!!
- (StreamProfile*) retrieveDefaultProfile:(Settings*)settings {
    if (settings.defaultProfile != nil) {
        return settings.defaultProfile;
    }
    
    NSFetchRequest* fetchRequest = [[NSFetchRequest alloc] initWithEntityName:@"StreamProfile"];
    fetchRequest.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"sortOrder" ascending:YES]];
    StreamProfile* profile = [[_managedObjectContext executeFetchRequest:fetchRequest error:nil] firstObject];
    
    if (profile == nil) {
        // Carry the settings from before stream profiles over into the first profile
        NSEntityDescription* entity = [NSEntityDescription entityForName:@"StreamProfile" inManagedObjectContext:_managedObjectContext];
        profile = [[StreamProfile alloc] initWithEntity:entity insertIntoManagedObjectContext:_managedObjectContext];
        profile.uuid = [[NSUUID UUID] UUIDString];
        profile.name = @"Standard";
        profile.bitrate = [settings.bitrate intValue];
        profile.framerate = [settings.framerate intValue];
        profile.width = [settings.width intValue];
        profile.height = [settings.height intValue];
        profile.audioConfig = [settings.audioConfig intValue];
        profile.preferredCodec = settings.preferredCodec;
        profile.useFramePacing = settings.useFramePacing;
        profile.playAudioOnPC = settings.playAudioOnPC;
        profile.enableHdr = settings.enableHdr;
        profile.optimizeGames = settings.optimizeGames;
#if TARGET_OS_TV
        [self carryOverTVSettingsAppValues:profile];
#endif
    }
    
    settings.defaultProfile = profile;
    
    // Settings can't be saved until the unique ID has been assigned
    if (settings.uniqueId != nil) {
        [self saveData];
    }
    
    return profile;
}

#if TARGET_OS_TV
// Apple TV used to keep stream settings in the Settings app. Bring over any the user changed there.
- (void) carryOverTVSettingsAppValues:(StreamProfile*)profile {
    NSDictionary* saved = [[NSUserDefaults standardUserDefaults] persistentDomainForName:[[NSBundle mainBundle] bundleIdentifier]];
    if (saved[@"bitrate"]) profile.bitrate = [saved[@"bitrate"] intValue];
    if (saved[@"framerate"]) profile.framerate = [saved[@"framerate"] intValue];
    if (saved[@"audioConfig"]) profile.audioConfig = [saved[@"audioConfig"] intValue];
    if (saved[@"preferredCodec"]) profile.preferredCodec = [saved[@"preferredCodec"] intValue];
    if (saved[@"useFramePacing"]) profile.useFramePacing = [saved[@"useFramePacing"] intValue] != 0;
    if (saved[@"audioOnPC"]) profile.playAudioOnPC = [saved[@"audioOnPC"] boolValue];
    if (saved[@"enableHdr"]) profile.enableHdr = [saved[@"enableHdr"] boolValue];
    if (saved[@"optimizeGames"]) profile.optimizeGames = [saved[@"optimizeGames"] boolValue];
    if (saved[@"streamResolution"]) {
        static const int sizes[][2] = { {1280, 720}, {1920, 1080}, {3840, 2160}, {2560, 1440} };
        int index = [saved[@"streamResolution"] intValue];
        if (index >= 0 && index < 4) {
            profile.width = sizes[index][0];
            profile.height = sizes[index][1];
        }
    }
}
#endif

- (Settings*) retrieveSettings {
    NSArray* fetchedRecords = [self fetchRecords:@"Settings"];
    if (fetchedRecords.count == 0) {
        // create a new settings object with the default values
        NSEntityDescription* entity = [NSEntityDescription entityForName:@"Settings" inManagedObjectContext:_managedObjectContext];
        Settings* settings = [[Settings alloc] initWithEntity:entity insertIntoManagedObjectContext:_managedObjectContext];
        
        return settings;
    } else {
        // we should only ever have 1 settings object stored
        return [fetchedRecords objectAtIndex:0];
    }
}

- (void) removeApp:(TemporaryApp*)app {
    [_managedObjectContext performBlockAndWait:^{
        App* managedApp = [self getAppForTemporaryApp:app withAppRecords:[self fetchRecords:@"App"]];
        if (managedApp != nil) {
            [self->_managedObjectContext deleteObject:managedApp];
            [self saveData];
        }
    }];
}

- (void) removeHost:(TemporaryHost*)host {
    [_managedObjectContext performBlockAndWait:^{
        Host* managedHost = [self getHostForTemporaryHost:host withHostRecords:[self fetchRecords:@"Host"]];
        if (managedHost != nil) {
            [self->_managedObjectContext deleteObject:managedHost];
            [self saveData];
        }
    }];
}

- (void) saveData {
    NSError* error;
    if ([_managedObjectContext hasChanges] && ![_managedObjectContext save:&error]) {
        Log(LOG_E, @"Unable to save hosts to database: %@", error);
    }

    [_appDelegate saveContext];
}

- (NSArray*) getHosts {
    __block NSMutableArray *tempHosts = [[NSMutableArray alloc] init];
    
    [_managedObjectContext performBlockAndWait:^{
        NSArray *hosts = [self fetchRecords:@"Host"];
        
        for (Host* host in hosts) {
            [tempHosts addObject:[[TemporaryHost alloc] initFromHost:host]];
        }
    }];
    
    return tempHosts;
}

// Only call from within performBlockAndWait!!!
- (Host*) getHostForTemporaryHost:(TemporaryHost*)tempHost withHostRecords:(NSArray*)hosts {
    for (Host* host in hosts) {
        if ([tempHost.uuid isEqualToString:host.uuid]) {
            return host;
        }
    }
    
    return nil;
}

// Only call from within performBlockAndWait!!!
- (App*) getAppForTemporaryApp:(TemporaryApp*)tempApp withAppRecords:(NSArray*)apps {
    for (App* app in apps) {
        if ([app.id isEqualToString:tempApp.id] &&
            [app.host.uuid isEqualToString:tempApp.host.uuid]) {
            return app;
        }
    }
    
    return nil;
}

- (NSArray*) fetchRecords:(NSString*)entityName {
    NSArray* fetchedRecords;
    
    NSFetchRequest* fetchRequest = [[NSFetchRequest alloc] init];
    NSEntityDescription* entity = [NSEntityDescription entityForName:entityName inManagedObjectContext:_managedObjectContext];
    [fetchRequest setEntity:entity];
    
    NSError* error;
    fetchedRecords = [_managedObjectContext executeFetchRequest:fetchRequest error:&error];
    //TODO: handle errors
    
    return fetchedRecords;
}

@end

