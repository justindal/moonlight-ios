//
//  SpatialAudioRenderer.m
//  Moonlight
//

#import "SpatialAudioRenderer.h"

#import <AVFoundation/AVFoundation.h>

// Audio queued beyond this is dropped, to keep latency low
static const double kMaxQueuedMs = 60;
// How far ahead of the clock the first sample plays
static const double kStartDelayMs = 20;

@implementation SpatialAudioRenderer {
    AVSampleBufferAudioRenderer* _renderer;
    AVSampleBufferRenderSynchronizer* _synchronizer;
    CMAudioFormatDescriptionRef _format;
    int _sampleRate;
    int _channels;
    CMTime _nextTime;
    BOOL _started;
}

+ (BOOL)isSpatialAudioActive {
    for (AVAudioSessionPortDescription* port in AVAudioSession.sharedInstance.currentRoute.outputs) {
        if (port.isSpatialAudioEnabled) {
            return YES;
        }
    }
    return NO;
}

+ (int)playableChannelsForRequested:(int)requested {
    // The system spatializes multichannel audio on headphones that report only 2 channels
    if (requested > 2 && [self isSpatialAudioActive]) {
        return requested;
    }
    return MIN(requested, (int)AVAudioSession.sharedInstance.maximumOutputNumberOfChannels);
}

- (nullable instancetype)initWithSampleRate:(int)sampleRate channels:(int)channels {
    self = [super init];
    if (self == nil || (channels != 6 && channels != 8)) {
        return nil;
    }
    _sampleRate = sampleRate;
    _channels = channels;

    AudioStreamBasicDescription asbd = {0};
    asbd.mSampleRate = sampleRate;
    asbd.mFormatID = kAudioFormatLinearPCM;
    asbd.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    asbd.mBitsPerChannel = 16;
    asbd.mChannelsPerFrame = channels;
    asbd.mFramesPerPacket = 1;
    asbd.mBytesPerFrame = 2 * channels;
    asbd.mBytesPerPacket = asbd.mBytesPerFrame;

    // The stream's order: FL FR FC LFE BL BR, then SL SR for 7.1
    AudioChannelLabel labels51[] = {
        kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
        kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround,
    };
    AudioChannelLabel labels71[] = {
        kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
        kAudioChannelLabel_LFEScreen, kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_RearSurroundRight,
        kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround,
    };
    AudioChannelLabel* labels = channels == 8 ? labels71 : labels51;

    size_t layoutSize = offsetof(AudioChannelLayout, mChannelDescriptions) + channels * sizeof(AudioChannelDescription);
    AudioChannelLayout* layout = calloc(1, layoutSize);
    layout->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
    layout->mNumberChannelDescriptions = channels;
    for (int i = 0; i < channels; i++) {
        layout->mChannelDescriptions[i].mChannelLabel = labels[i];
    }

    OSStatus status = CMAudioFormatDescriptionCreate(kCFAllocatorDefault, &asbd, layoutSize, layout, 0, NULL, NULL, &_format);
    free(layout);
    if (status != noErr) {
        return nil;
    }

    _renderer = [[AVSampleBufferAudioRenderer alloc] init];
    _renderer.allowedAudioSpatializationFormats = AVAudioSpatializationFormatMonoStereoAndMultichannel;
    _synchronizer = [[AVSampleBufferRenderSynchronizer alloc] init];
    [_synchronizer addRenderer:_renderer];
    return self;
}

- (void)dealloc {
    [self stop];
    if (_format != NULL) {
        CFRelease(_format);
    }
}

- (double)queuedMilliseconds {
    if (!_started) {
        return 0;
    }
    CMTime queued = CMTimeSubtract(_nextTime, _synchronizer.currentTime);
    return MAX(0, CMTimeGetSeconds(queued) * 1000);
}

- (void)enqueueSamples:(const short*)samples frames:(int)frames {
    if (_renderer.status == AVQueuedSampleBufferRenderingStatusFailed) {
        // The output changed in a way the renderer can't follow. Start over.
        [_renderer flush];
        [_synchronizer setRate:0];
        _started = NO;
    }

    if (_started) {
        double queued = [self queuedMilliseconds];
        if (queued > kMaxQueuedMs) {
            return;
        }
        if (queued == 0) {
            // Ran dry, so this sample would play late. Start again just ahead of the clock.
            _nextTime = CMTimeAdd(_synchronizer.currentTime, CMTimeMakeWithSeconds(kStartDelayMs / 1000, _sampleRate));
        }
    }

    size_t length = (size_t)frames * _channels * sizeof(short);
    CMBlockBufferRef block = NULL;
    if (CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, length, kCFAllocatorDefault, NULL, 0, length, kCMBlockBufferAssureMemoryNowFlag, &block) != noErr) {
        return;
    }
    CMBlockBufferReplaceDataBytes(samples, block, 0, length);

    if (!_started) {
        _nextTime = CMTimeMake(0, _sampleRate);
    }

    CMSampleBufferRef sample = NULL;
    OSStatus status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(kCFAllocatorDefault, block, _format, frames, _nextTime, NULL, &sample);
    CFRelease(block);
    if (status != noErr) {
        return;
    }

    [_renderer enqueueSampleBuffer:sample];
    CFRelease(sample);

    if (!_started) {
        [_synchronizer setRate:1 time:CMTimeSubtract(_nextTime, CMTimeMakeWithSeconds(kStartDelayMs / 1000, _sampleRate))];
        _started = YES;
    }
    _nextTime = CMTimeAdd(_nextTime, CMTimeMake(frames, _sampleRate));
}

- (void)stop {
    [_synchronizer setRate:0];
    [_renderer stopRequestingMediaData];
    [_renderer flush];
    _started = NO;
}

@end
