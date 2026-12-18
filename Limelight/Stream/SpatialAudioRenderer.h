//
//  SpatialAudioRenderer.h
//  Moonlight
//
//  Plays the stream through AVSampleBufferAudioRenderer, so headphones with Spatial
//  Audio, like AirPods Pro, spatialize it: stereo, 5.1 and 7.1, with head tracking.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SpatialAudioRenderer : NSObject

// YES when the current output is headphones with Spatial Audio turned on.
+ (BOOL)isSpatialAudioActive;

// How many channels to ask the PC for, given the profile's setting and the current output.
+ (int)playableChannelsForRequested:(int)requested;

// Interleaved 16-bit samples in the Windows channel order the stream uses.
- (nullable instancetype)initWithSampleRate:(int)sampleRate channels:(int)channels;

// Milliseconds of audio queued and not played yet.
- (double)queuedMilliseconds;

- (void)enqueueSamples:(const short*)samples frames:(int)frames;

// Queues silence, to fill the cushion ahead of the output.
- (void)enqueueSilenceFrames:(int)frames;

// YES when the renderer failed or its clock stopped, so the caller should switch to another output.
- (BOOL)isFailing;

- (void)stop;

@end

NS_ASSUME_NONNULL_END
