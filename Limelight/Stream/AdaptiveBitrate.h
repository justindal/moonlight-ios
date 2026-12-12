//
//  AdaptiveBitrate.h
//  Moonlight
//

#import <Foundation/Foundation.h>

@class HostFeatures;

NS_ASSUME_NONNULL_BEGIN

@protocol AdaptiveBitrateDelegate <NSObject>

// The bitrate in use changed, in kbps.
- (void)adaptiveBitrateChanged:(int)kbps;
// The host can't change bitrate mid-stream, so the stream has to restart at this one.
- (void)adaptiveBitrateNeedsRestartAt:(int)kbps;

@end

// Lowers the bitrate while the network can't keep up, and on hosts that can change it
// mid-stream, raises it back once the network recovers. Main thread only.
@interface AdaptiveBitrate : NSObject

@property (nonatomic, readonly) int bitrateKbps;

- (instancetype)initWithBitrate:(int)kbps delegate:(id<AdaptiveBitrateDelegate>)delegate;

// Set once the host answered. Until then, nothing changes.
@property (nonatomic, nullable) HostFeatures* hostFeatures;

// The connection turned poor or recovered. Only network trouble counts: a lower bitrate
// doesn't help a busy PC or device.
- (void)connectionPoor:(BOOL)poor fromNetwork:(BOOL)fromNetwork;

// The stream restarted at the bitrate asked for.
- (void)restartedAt:(int)kbps;

- (void)stop;

@end

NS_ASSUME_NONNULL_END
