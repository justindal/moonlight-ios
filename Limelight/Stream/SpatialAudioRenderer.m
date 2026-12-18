//
//  SpatialAudioRenderer.m
//  Moonlight
//

#import "SpatialAudioRenderer.h"

#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#include <stdatomic.h>

// A backstop only: Connection.m keeps the queue near its own target
static const double kMaxQueuedMs = 250;
// How far ahead of the output playback starts again after running dry.
// Connection.m adds its own cushion of silence in front.
static const double kStartDelayMs = 5;
// The clock not moving for this long while playing means the output is stuck.
// Before it first moves, allow longer: Bluetooth headphones can take a while to wake up.
static const double kStallSeconds = 1.0;
static const double kStartStallSeconds = 5.0;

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
    BOOL _clockMoved;
    // The clock tells when audio is heard. The renderer hands audio to the output this much
    // earlier, like 160 ms for AirPods, and throws away any sample that arrives after that.
    CMTime _outputLatency;
    atomic_bool _latencyChanged;
    // Set from any thread when the system flushed the renderer or changed its output,
    // and handled on the next enqueue, so it stays in order with enqueueing
    atomic_bool _needsFlush;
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
    if (self == nil || (channels != 1 && channels != 2 && channels != 6 && channels != 8)) {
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
    switch (channels) {
        case 1: layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono; break;
        case 2: layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo; break;
        case 6: layout.mChannelLayoutTag = kAudioChannelLayoutTag_WAVE_5_1_A; break;
        default: layout.mChannelLayoutTag = kAudioChannelLayoutTag_WAVE_7_1; break;
    }
    size_t layoutSize = sizeof(layout);

    OSStatus status = CMAudioFormatDescriptionCreate(kCFAllocatorDefault, &asbd, layoutSize, &layout, 0, NULL, NULL, &_format);
    if (status != noErr) {
        return nil;
    }

    _renderer = [[AVSampleBufferAudioRenderer alloc] init];
    _renderer.allowedAudioSpatializationFormats = AVAudioSpatializationFormatMonoStereoAndMultichannel;
    _synchronizer = [[AVSampleBufferRenderSynchronizer alloc] init];
    // Live audio: play what's there now rather than wait for the renderer's usual preroll
    _synchronizer.delaysRateChangeUntilHasSufficientMediaData = NO;
    [_synchronizer addRenderer:_renderer];

    [self updateOutputLatency];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(routeChanged:)
                                               name:AVAudioSessionRouteChangeNotification object:nil];

    // The output can be set up for another format when playback starts, like stereo without
    // Spatial Audio on AirPods, and then plays nothing until the renderer is flushed and fed again
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(outputChanged:)
                   name:AVSampleBufferAudioRendererOutputConfigurationDidChangeNotification object:_renderer];
    [center addObserver:self selector:@selector(outputChanged:)
                   name:AVSampleBufferAudioRendererWasFlushedAutomaticallyNotification object:_renderer];

    // Start the clock before the renderer has any audio. If the first sample starts it instead,
    // the renderer sets up its output around starting the clock, and with Spatial Audio on that
    // output stays silent until macOS rebuilds it, like when Spatial Audio is switched off and on.
    [_synchronizer setRate:1 time:kCMTimeZero];
    _started = YES;
    _nextTime = [self playableTime];
    return self;
}

- (void)outputChanged:(NSNotification*)notification {
    Log(LOG_I, @"Audio renderer output changed: %@", notification.name);
    atomic_store(&_latencyChanged, true);
    atomic_store(&_needsFlush, true);
}

- (void)routeChanged:(NSNotification*)notification {
    atomic_store(&_latencyChanged, true);
}

- (void)updateOutputLatency {
    NSTimeInterval latency = AVAudioSession.sharedInstance.outputLatency;
    _outputLatency = CMTimeMakeWithSeconds(MAX(latency, 0), _sampleRate);
    Log(LOG_I, @"Audio output latency %.0f ms", latency * 1000);
}

// The earliest time a new sample can still be played
- (CMTime)playableTime {
    if (atomic_exchange(&_latencyChanged, false)) {
        [self updateOutputLatency];
    }
    return CMTimeAdd(_synchronizer.currentTime, _outputLatency);
}

- (void)dealloc {
    [self stop];
    if (_format != NULL) {
        CFRelease(_format);
    }
}

// Called before reading or feeding the queue, so the caller sees it empty and builds it up again
- (void)flushIfNeeded {
    if (atomic_exchange(&_needsFlush, false) && _started) {
        [_renderer flush];
        _nextTime = [self playableTime];
    }
}

- (double)queuedMilliseconds {
    [self flushIfNeeded];
    if (!_started) {
        return 0;
    }
    CMTime queued = CMTimeSubtract(_nextTime, [self playableTime]);
    return MAX(0, CMTimeGetSeconds(queued) * 1000);
}

- (void)enqueueSamples:(const short*)samples frames:(int)frames {
    [self flushIfNeeded];

    // A stopped or failed renderer isn't restarted here: isFailing reports it and the caller switches to SDL
    if (!_started) {
        return;
    }
    double queued = [self queuedMilliseconds];
    if (queued > kMaxQueuedMs) {
        return;
    }
    if (queued == 0) {
        // Ran dry, so this sample would play late. Start again just ahead of the output.
        _nextTime = CMTimeAdd([self playableTime], CMTimeMakeWithSeconds(kStartDelayMs / 1000, _sampleRate));
    }

    size_t length = (size_t)frames * _channels * sizeof(short);
    CMBlockBufferRef block = NULL;
    if (CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, length, kCFAllocatorDefault, NULL, 0, length, kCMBlockBufferAssureMemoryNowFlag, &block) != noErr) {
        return;
    }
    CMBlockBufferReplaceDataBytes(samples, block, 0, length);

    CMSampleBufferRef sample = NULL;
    OSStatus status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(kCFAllocatorDefault, block, _format, frames, _nextTime, NULL, &sample);
    CFRelease(block);
    if (status != noErr) {
        return;
    }

    [_renderer enqueueSampleBuffer:sample];
    CFRelease(sample);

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
        _clockMoved = _clockMoved || _lastClockChange != 0;
        _lastClock = clock;
        _lastClockChange = now;
        return NO;
    }
    return now - _lastClockChange > (_clockMoved ? kStallSeconds : kStartStallSeconds);
}

- (void)stop {
    _lastClockChange = 0;
    _clockMoved = NO;
    [_synchronizer setRate:0];
    [_renderer stopRequestingMediaData];
    [_renderer flush];
    _started = NO;
}

@end
