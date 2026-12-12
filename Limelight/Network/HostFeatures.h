//
//  HostFeatures.h
//  Moonlight
//

#import <Foundation/Foundation.h>

@class StreamConfiguration;
@class ServerInfoResponse;

NS_ASSUME_NONNULL_BEGIN

// Routes some hosts add on top of GameStream: Apollo-style clipboard sync, and the runtime
// bitrate route from foundation-sunshine and Vibeshine. Nothing is sent to a host that
// hasn't advertised it, so stock Sunshine never sees these requests.
@interface HostFeatures : NSObject

@property (nonatomic, readonly) BOOL canSendClipboard;
@property (nonatomic, readonly) BOOL canReadClipboard;
@property (nonatomic, readonly) BOOL canChangeBitrate;

- (instancetype)initWithConfig:(StreamConfiguration*)config;

// Reads this client's permissions from serverinfo and asks whether the host can change bitrate
// mid-stream. Blocks, so call it off the main thread.
- (void)probeWithServerInfo:(ServerInfoResponse*)serverInfo;

// Sets the host's clipboard to this text.
- (void)sendClipboardText:(NSString*)text completion:(void (^)(BOOL sent))completion;
// The host's clipboard text, or nil.
- (void)readClipboardText:(void (^)(NSString* _Nullable text))completion;
// Changes the bitrate of the running stream. Hands back what the host applied after its own cap, or 0.
- (void)setBitrate:(int)kbps completion:(void (^)(int appliedKbps))completion;

@end

NS_ASSUME_NONNULL_END
