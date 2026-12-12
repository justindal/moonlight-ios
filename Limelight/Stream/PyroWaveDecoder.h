//
//  PyroWaveDecoder.h
//  Moonlight
//
//  Decodes PyroWave frames from Vibeshine hosts on the GPU. Every frame is
//  independent, so a lost frame costs only itself.
//

@import Foundation;
@import Metal;

@class MetalVideoPresenter;

NS_ASSUME_NONNULL_BEGIN

@interface PyroWaveDecoder : NSObject

// Whether this device's GPU can run the decoder (Apple7 family and newer)
+ (BOOL)isSupported;

// Decoded frames go to the presenter, which must outlive the decoder
- (nullable instancetype)initWithPresenter:(MetalVideoPresenter*)presenter width:(int)width height:(int)height chroma444:(BOOL)chroma444;

// Takes one frame of record-framed data. Returns NO if the frame was dropped.
- (BOOL)decodeFrame:(const uint8_t*)data length:(size_t)length;

@end

NS_ASSUME_NONNULL_END
