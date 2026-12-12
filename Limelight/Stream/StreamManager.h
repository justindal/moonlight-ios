//
//  StreamManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamConfiguration.h"
#import "Connection.h"
#import "HostFeatures.h"

@interface StreamManager : NSOperation

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callback;

- (void) stopStream;

// Takes this stream's video off the stream view, once a restarted stream has shown its first frame.
- (void) removeVideo;

// What the host offers beyond GameStream. Nil until the host answered, before the connection starts.
@property (nonatomic, readonly) HostFeatures* hostFeatures;

- (NSString*) getStatsOverlayText;

// What's most likely behind a poor connection, as a StreamProblemCause.
- (NSInteger) likelyProblemCause;

@end
