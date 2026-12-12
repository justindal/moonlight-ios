//
//  SpatialAudioRenderer.m
//  Moonlight
//

#import "SpatialAudioRenderer.h"

#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>

// A backstop only: Connection.m keeps the queue near its own target
static const double kMaxQueuedMs = 250;
// How far ahead of the clock playback starts again after running dry.
// Connection.m adds its own cushion of silence in front.
static const double kStartDelayMs = 5;
// The clock not moving for this long while playing means the output is stuck
static const double kStallSeconds = 1.0;

@implementation SpatialAudioRenderer {
    AVSampleBufferAudioRenderer* _renderer;
    AVSampleBufferRenderSynchronizer* _synchronizer;
    CMAudioFormatDescriptionRef _format;
    int _sampleRate;
    int _channels;
    CMTime _nextTime;
    BOOL _started;
    CMTime _lastClock;
    CFTimeInterval _lastClockChange;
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

    // The stream uses the Windows channel order, which the WAVE layouts describe:
    // L R C LFE Ls Rs for 5.1, and L R C LFE Rls Rrs Ls Rs for 7.1
    AudioChannelLayout layout = {0};
    layout.mChannelLayoutTag = channels == 8 ? kAudioChannelLayoutTag_WAVE_7_1 : kAudioChannelLayoutTag_WAVE_5_1_A;
    size_t layoutSize = sizeof(layout);

    OSStatus status = CMAudioFormatDescriptionCreate(kCFAllocatorDefault, &asbd, layoutSize, &layout, 0, NULL, NULL, &_format);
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

- (void)enqueueSilenceFrames:(int)frames {
    if (frames <= 0) {
        return;
    }
    short* silence = calloc((size_t)frames * _channels, sizeof(short));
    if (silence != NULL) {
        [self enqueueSamples:silence frames:frames];
        free(silence);
    }
}

- (BOOL)isFailing {
    if (_renderer.status == AVQueuedSampleBufferRenderingStatusFailed) {
        return YES;
    }
    if (!_started) {
        return NO;
    }
    CMTime clock = _synchronizer.currentTime;
    CFTimeInterval now = CACurrentMediaTime();
    if (CMTimeCompare(clock, _lastClock) != 0 || _lastClockChange == 0) {
        _lastClock = clock;
        _lastClockChange = now;
        return NO;
    }
    return now - _lastClockChange > kStallSeconds;
}

- (void)stop {
    _lastClockChange = 0;
    [_synchronizer setRate:0];
    [_renderer stopRequestingMediaData];
    [_renderer flush];
    _started = NO;
}

@end
