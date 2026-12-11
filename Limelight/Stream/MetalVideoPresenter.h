//
//  MetalVideoPresenter.h
//  Moonlight
//
//  Decodes with VideoToolbox and draws with Metal, as an alternative to
//  AVSampleBufferDisplayLayer. The newest decoded frame always wins.
//

@import AVFoundation;
@import QuartzCore;

NS_ASSUME_NONNULL_BEGIN

@interface MetalVideoPresenter : NSObject

// Nil if this device has no Metal support
- (nullable instancetype)initWithFrameRate:(int)frameRate upscaling:(BOOL)upscaling;

// Sized and positioned by StreamView like the system video layer
@property (nonatomic, readonly) CAMetalLayer* layer;

// Decodes the frame. Returns NO when the decoder needs a new IDR frame.
- (BOOL)decodeSampleBuffer:(CMSampleBufferRef)sampleBuffer;

// HDR10 metadata in the same big-endian layout as the format description extensions
- (void)setMasteringDisplayColorVolume:(nullable NSData*)mdcv contentLightLevel:(nullable NSData*)cll;

- (void)start;
- (void)stop;

// Average decode time and frames replaced before they were shown, since the last call
- (void)takeAverageDecodeTime:(double*)decodeMs droppedFrames:(int*)dropped;

@end

NS_ASSUME_NONNULL_END
