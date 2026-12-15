//
//  Connection.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "Connection.h"
#import "Utils.h"
#import "SpatialAudioRenderer.h"

#import <VideoToolbox/VideoToolbox.h>
#import <QuartzCore/QuartzCore.h>

#if !__has_include(<SDL3/SDL.h>) || !__has_include("opus_multistream.h")
#error "Missing dependencies. Please run 'python3 setup-deps.py' to fetch prebuilt libraries."
#endif
#import <SDL3/SDL.h>

#include "Limelight.h"
#include "opus_multistream.h"
#include <pthread.h>
#include <os/lock.h>

@implementation Connection {
    SERVER_INFORMATION _serverInfo;
    STREAM_CONFIGURATION _streamConfig;
    CONNECTION_LISTENER_CALLBACKS _clCallbacks;
    DECODER_RENDERER_CALLBACKS _drCallbacks;
    AUDIO_RENDERER_CALLBACKS _arCallbacks;
    char _hostString[256];
    char _appVersionString[32];
    char _gfeVersionString[32];
    char _rtspSessionUrl[128];
}

static NSLock* initLock;
// Holds a restarted stream back until the one before it has fully stopped
static dispatch_group_t stopping;
static OpusMSDecoder* opusDecoder;
static id<ConnectionCallbacks> _callbacks;
static int lastFrameNumber;
static int activeVideoFormat;
static video_stats_t currentVideoStats;
static video_stats_t lastVideoStats;
static NSLock* videoStatsLock;

static SDL_AudioStream* audioStream;
static OPUS_MULTISTREAM_CONFIGURATION audioConfig;
static void* audioBuffer;
// The newest decoded frame, not yet given to the output (see holdFrame)
static short* heldFrame;
static int heldFrames;
static short* concealBuffer;
static BOOL audioThreadRaised;
// Keeps the output fed between packets (see feedAudio). The lock covers all the audio state
// below, which the feeder and the stream's audio thread both use.
static os_unfair_lock audioLock = OS_UNFAIR_LOCK_INIT;
static dispatch_queue_t audioFeederQueue;
static dispatch_source_t audioFeeder;
static BOOL concealing;
static double concealedMs;
static int audioFrameSize;
// The main output, so the system can spatialize the stream. SDL is the fallback.
static SpatialAudioRenderer* spatialRenderer;

// A small cushion of audio kept queued ahead of the speaker. It grows when packets arrive late
// and the audio runs dry, and shrinks again once the network is calm. It never goes below what
// the output takes at a time plus a margin: the output empties the queue in steps of its I/O
// buffer, so a smaller cushion runs dry on every step even with perfect packet timing.
static const double kCushionMinMs = 20;
static const double kCushionMarginMs = 10;
static const double kCushionMaxMs = 120;
static const double kCushionStepMs = 10;
static const double kCushionCalmMs = 30000;
// The cushion a network needed last time, so the next stream starts there instead of growing
// into it with a dropout each step
static NSString* const kCushionTargetKey = @"AudioCushionTargetMs";
// How long concealment carries on a sound before fading to silence. The host also goes quiet
// at the end of every sound, and concealment much longer than this sounds smeared.
static const double kConcealMaxMs = 100;
// The host sends nothing while the PC is quiet, so a gap longer than the largest cushion is a
// pause in the sound, not a late packet: no cushion would have covered it, so it doesn't grow one.
// The same as kCushionMaxMs.
static const double kAudioPauseMs = 120;
// How far over the target the queue may run before frames are skipped
static const double kCushionSlackMs = 15;
static const double kCushionFarOverMs = 60;
static struct {
    double targetMs;
    double lastUnderrunMs;
    double lastShrinkMs;
    double aboveSinceMs;
    double lastSkipMs;
    double floorMs;
    // Below this, the next packet is late and the gap is filled before the output runs dry
    double lowMs;
    BOOL fadeNext;
} cushion;

// What the audio did over the last few seconds, logged so a hitch can be told apart:
// long gaps between packets mean the network or the PC; a dry queue with short gaps means playback
static const double kAudioStatsIntervalMs = 10000;
static struct {
    double windowStartMs;
    double lastArrivalMs;
    double longestGapMs;
    double queuedSumMs;
    double queuedMinMs;
    int packets;
    int lateGaps;
    int underruns;
    int skipped;
    int dropped;
} audioStats;

static void feedAudio(void);

static void resetAudioStats(double now)
{
    double lastArrival = audioStats.lastArrivalMs;
    memset(&audioStats, 0, sizeof(audioStats));
    audioStats.windowStartMs = now;
    audioStats.lastArrivalMs = lastArrival;
    audioStats.queuedMinMs = -1;
}

static void logAudioStats(double now, double frameMs)
{
    if (now - audioStats.windowStartMs < kAudioStatsIntervalMs) {
        return;
    }
    if (audioStats.packets > 0) {
        Log(LOG_I, @"Audio %.0f s: %d packets, longest gap %.0f ms, %d gaps over %.0f ms, queue min %.0f avg %.0f ms, target %.0f ms, %d late, %d skipped, %d dropped",
            (now - audioStats.windowStartMs) / 1000, audioStats.packets, audioStats.longestGapMs,
            audioStats.lateGaps, frameMs * 4, MAX(audioStats.queuedMinMs, 0),
            audioStats.queuedSumMs / audioStats.packets, cushion.targetMs,
            audioStats.underruns, audioStats.skipped, audioStats.dropped);
    }
    resetAudioStats(now);
}

static VideoDecoderRenderer* renderer;

int DrDecoderSetup(int videoFormat, int width, int height, int redrawRate, void* context, int drFlags)
{
    if (![renderer setupWithVideoFormat:videoFormat width:width height:height frameRate:redrawRate]) {
        return -1;
    }
    lastFrameNumber = 0;
    activeVideoFormat = videoFormat;
    memset(&currentVideoStats, 0, sizeof(currentVideoStats));
    memset(&lastVideoStats, 0, sizeof(lastVideoStats));
    return 0;
}

void DrStart(void)
{
    [renderer start];
}

void DrStop(void)
{
    [renderer stop];
}

-(BOOL) getVideoStats:(video_stats_t*)stats
{
    // We return lastVideoStats because it is a complete 1 second window
    [videoStatsLock lock];
    if (lastVideoStats.endTime != 0) {
        memcpy(stats, &lastVideoStats, sizeof(*stats));
        [videoStatsLock unlock];
        return YES;
    }
    
    // No stats yet
    [videoStatsLock unlock];
    return NO;
}

-(NSString*) getRendererStatsText
{
    return [renderer statsText];
}

-(NSString*) getActiveCodecName
{
    switch (activeVideoFormat)
    {
        case VIDEO_FORMAT_H264:
            return @"H.264";
        case VIDEO_FORMAT_H264_HIGH8_444:
            return @"H.264 (4:4:4)";
        case VIDEO_FORMAT_H265:
            return @"HEVC";
        case VIDEO_FORMAT_H265_REXT8_444:
            return @"HEVC (4:4:4)";
        case VIDEO_FORMAT_H265_MAIN10:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"HEVC Main 10 HDR";
            }
            else {
                return @"HEVC Main 10 SDR";
            }
        case VIDEO_FORMAT_H265_REXT10_444:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"HEVC Main 10 HDR (4:4:4)";
            }
            else {
                return @"HEVC Main 10 SDR (4:4:4)";
            }
        case VIDEO_FORMAT_AV1_MAIN8:
            return @"AV1";
        case VIDEO_FORMAT_AV1_HIGH8_444:
            return @"AV1 (4:4:4)";
        case VIDEO_FORMAT_AV1_MAIN10:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"AV1 10-bit HDR";
            }
            else {
                return @"AV1 10-bit SDR";
            }
        case VIDEO_FORMAT_AV1_HIGH10_444:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"AV1 10-bit HDR (4:4:4)";
            }
            else {
                return @"AV1 10-bit SDR (4:4:4)";
            }
        default:
            return @"UNKNOWN";
    }
}

int DrSubmitDecodeUnit(PDECODE_UNIT decodeUnit)
{
    int offset = 0;
    int ret;
    unsigned char* data = (unsigned char*) malloc(decodeUnit->fullLength);
    if (data == NULL) {
        // A frame was lost due to OOM condition
        return DR_NEED_IDR;
    }
    
    CFTimeInterval now = CACurrentMediaTime();
    if (!lastFrameNumber) {
        currentVideoStats.startTime = now;
        lastFrameNumber = decodeUnit->frameNumber;
    }
    else {
        // Flip stats roughly every second
        if (now - currentVideoStats.startTime >= 1.0f) {
            currentVideoStats.endTime = now;
            
            [videoStatsLock lock];
            lastVideoStats = currentVideoStats;
            [videoStatsLock unlock];
            
            memset(&currentVideoStats, 0, sizeof(currentVideoStats));
            currentVideoStats.startTime = now;
        }
        
        // Any frame number greater than m_LastFrameNumber + 1 represents a dropped frame
        currentVideoStats.networkDroppedFrames += decodeUnit->frameNumber - (lastFrameNumber + 1);
        currentVideoStats.totalFrames += decodeUnit->frameNumber - (lastFrameNumber + 1);
        lastFrameNumber = decodeUnit->frameNumber;
    }
    
    if (decodeUnit->frameHostProcessingLatency != 0) {
        if (currentVideoStats.minHostProcessingLatency == 0 || decodeUnit->frameHostProcessingLatency < currentVideoStats.minHostProcessingLatency) {
            currentVideoStats.minHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        if (decodeUnit->frameHostProcessingLatency > currentVideoStats.maxHostProcessingLatency) {
            currentVideoStats.maxHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        currentVideoStats.framesWithHostProcessingLatency++;
        currentVideoStats.totalHostProcessingLatency += decodeUnit->frameHostProcessingLatency;
    }
    
    // Time between the frame arriving and reaching the decoder
    if (decodeUnit->enqueueTimeUs != 0) {
        uint64_t nowUs = LiGetMicroseconds();
        if (nowUs > decodeUnit->enqueueTimeUs) {
            currentVideoStats.totalQueueDelayUs += nowUs - decodeUnit->enqueueTimeUs;
            currentVideoStats.framesWithQueueDelay++;
        }
    }
    
    currentVideoStats.receivedFrames++;
    currentVideoStats.totalFrames++;

    PLENTRY entry = decodeUnit->bufferList;
    while (entry != NULL) {
        // Submit parameter set NALUs directly since no copy is required by the decoder
        if (entry->bufferType != BUFFER_TYPE_PICDATA) {
            ret = [renderer submitDecodeBuffer:(unsigned char*)entry->data
                                        length:entry->length
                                    bufferType:entry->bufferType
                                     decodeUnit:decodeUnit];
            if (ret != DR_OK) {
                free(data);
                return ret;
            }
        }
        else {
            memcpy(&data[offset], entry->data, entry->length);
            offset += entry->length;
        }

        entry = entry->next;
    }

    // This function will take our picture data buffer
    return [renderer submitDecodeBuffer:data
                                 length:offset
                             bufferType:BUFFER_TYPE_PICDATA
                             decodeUnit:decodeUnit];
}

int ArInit(int audioConfiguration, POPUS_MULTISTREAM_CONFIGURATION opusConfig, void* context, int flags)
{
    int err;
    char samplesPerFrame[16];
    
    if (!SDL_InitSubSystem(SDL_INIT_AUDIO)) {
        Log(LOG_E, @"Failed to initialize audio subsystem: %s\n", SDL_GetError());
        return -1;
    }

    snprintf(samplesPerFrame, sizeof(samplesPerFrame), "%d", opusConfig->samplesPerFrame);
    SDL_SetHint(SDL_HINT_AUDIO_DEVICE_SAMPLE_FRAMES, samplesPerFrame);
        
    audioConfig = *opusConfig;
    memset(&cushion, 0, sizeof(cushion));
    memset(&audioStats, 0, sizeof(audioStats));

    // Play through the system's sample buffer renderer, which lets it spatialize any layout on
    // headphones, stereo included, and offer Spatial Audio and head tracking for the app.
    // Surround is the main audio, like a film, so it doesn't mix with other apps: Control Center
    // then shows it as multichannel. Stereo still mixes.
    AVAudioSession* session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:opusConfig->channelCount > 2 ? 0 : AVAudioSessionCategoryOptionMixWithOthers
                   error:nil];
    [session setSupportsMultichannelContent:YES error:nil];
    NSError* activateError = nil;
    if ([session setActive:YES error:&activateError]) {
        spatialRenderer = [[SpatialAudioRenderer alloc] initWithSampleRate:opusConfig->sampleRate channels:opusConfig->channelCount];
    }
    Log(LOG_I, @"Audio renderer %@ (Spatial Audio %@)%@", spatialRenderer != nil ? @"started" : @"unavailable, using SDL",
        [SpatialAudioRenderer isSpatialAudioActive] ? @"on" : @"off",
        activateError != nil ? activateError.localizedDescription : @"");

    if (spatialRenderer == nil && !openSdlAudio()) {
        ArCleanup();
        return -1;
    }

    // Ask for a short I/O buffer, so the output takes audio in small steps and a small cushion holds.
    // The session may give a longer one, which sets the cushion's floor.
    [session setPreferredIOBufferDuration:0.005 error:nil];
    double ioBufferMs = session.IOBufferDuration * 1000;
    double frameMs = opusConfig->samplesPerFrame * 1000.0 / opusConfig->sampleRate;
    cushion.floorMs = MAX(kCushionMinMs, ioBufferMs + kCushionMarginMs);
    cushion.lowMs = MAX(ioBufferMs, 2 * frameMs);
    double savedTargetMs = [NSUserDefaults.standardUserDefaults doubleForKey:kCushionTargetKey];
    cushion.targetMs = MIN(MAX(savedTargetMs - kCushionStepMs, cushion.floorMs + kCushionStepMs), kCushionMaxMs);
    Log(LOG_I, @"Audio: %d Hz, %d channels, %.1f ms packets, output takes %.1f ms at a time, keeping %.0f ms queued",
        opusConfig->sampleRate, opusConfig->channelCount, frameMs, ioBufferMs, cushion.targetMs);
    
    audioFrameSize = opusConfig->samplesPerFrame * sizeof(short) * opusConfig->channelCount;
    audioBuffer = SDL_malloc(audioFrameSize);
    heldFrame = SDL_malloc(audioFrameSize);
    concealBuffer = SDL_malloc(audioFrameSize);
    heldFrames = 0;
    audioThreadRaised = NO;
    if (audioBuffer == NULL || heldFrame == NULL || concealBuffer == NULL) {
        Log(LOG_E, @"Failed to allocate audio frame buffer");
        ArCleanup();
        return -1;
    }
    
    opusDecoder = opus_multistream_decoder_create(opusConfig->sampleRate,
                                                  opusConfig->channelCount,
                                                  opusConfig->streams,
                                                  opusConfig->coupledStreams,
                                                  opusConfig->mapping,
                                                  &err);
    if (opusDecoder == NULL) {
        Log(LOG_E, @"Failed to create Opus decoder");
        ArCleanup();
        return -1;
    }

    // Fill the cushion now and keep it fed, so the output plays continuously from the start
    // and the first sound doesn't have to start it
    concealing = NO;
    queueSilence(cushion.targetMs);
    audioFeederQueue = dispatch_queue_create("Audio feeder",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    audioFeeder = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, audioFeederQueue);
    uint64_t interval = (uint64_t)(frameMs * NSEC_PER_MSEC);
    dispatch_source_set_timer(audioFeeder, dispatch_time(DISPATCH_TIME_NOW, (int64_t)interval), interval, NSEC_PER_MSEC / 2);
    dispatch_source_set_event_handler(audioFeeder, ^{
        feedAudio();
    });
    dispatch_resume(audioFeeder);

    return 0;
}

void ArCleanup(void)
{
    if (audioFeeder != nil) {
        dispatch_source_cancel(audioFeeder);
        // Wait out a feed that's already running
        dispatch_sync(audioFeederQueue, ^{});
        audioFeeder = nil;
        audioFeederQueue = nil;
    }
    if (cushion.targetMs > 0) {
        [NSUserDefaults.standardUserDefaults setDouble:cushion.targetMs forKey:kCushionTargetKey];
    }

    [spatialRenderer stop];
    spatialRenderer = nil;

    if (opusDecoder != NULL) {
        opus_multistream_decoder_destroy(opusDecoder);
        opusDecoder = NULL;
    }
    
    if (audioStream != NULL) {
        SDL_DestroyAudioStream(audioStream);
        audioStream = NULL;
    }
    
    if (audioBuffer != NULL) {
        SDL_free(audioBuffer);
        audioBuffer = NULL;
    }
    SDL_free(heldFrame);
    heldFrame = NULL;
    SDL_free(concealBuffer);
    concealBuffer = NULL;
    heldFrames = 0;
    
    SDL_QuitSubSystem(SDL_INIT_AUDIO);
}

// Opens SDL's output. Also the fallback when the Spatial Audio renderer stops working.
static BOOL openSdlAudio(void)
{
    SDL_AudioSpec want;
    SDL_zero(want);
    want.freq = audioConfig.sampleRate;
    want.format = SDL_AUDIO_S16;
    want.channels = audioConfig.channelCount;

    // SDL mixes 5.1 and 7.1 down if the output has fewer channels
    audioStream = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &want, NULL, NULL);
    if (audioStream == NULL) {
        Log(LOG_E, @"Failed to open audio device: %s\n", SDL_GetError());
        return NO;
    }
    if (!SDL_ResumeAudioStreamDevice(audioStream)) {
        Log(LOG_E, @"Failed to resume audio device: %s\n", SDL_GetError());
        SDL_DestroyAudioStream(audioStream);
        audioStream = NULL;
        return NO;
    }
    // SDL sets AVAudioSessionCategoryOptionDuckOthers by default, which lowers other apps' audio
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback
                                     withOptions:audioConfig.channelCount > 2 ? 0 : AVAudioSessionCategoryOptionMixWithOthers
                                           error:nil];
    return YES;
}

static double nowMs(void)
{
    return CACurrentMediaTime() * 1000;
}

// Milliseconds of audio waiting to play
static double queuedAudioMs(void)
{
    if (spatialRenderer != nil) {
        return [spatialRenderer queuedMilliseconds];
    }
    if (audioStream != NULL) {
        double bytesPerMs = audioConfig.sampleRate / 1000.0 * audioConfig.channelCount * sizeof(short);
        return SDL_GetAudioStreamQueued(audioStream) / bytesPerMs;
    }
    return 0;
}

static void queueAudio(const short* samples, int frames)
{
    if (spatialRenderer != nil) {
        [spatialRenderer enqueueSamples:samples frames:frames];
    }
    else if (audioStream != NULL &&
             !SDL_PutAudioStreamData(audioStream, samples, (int)(sizeof(short) * frames * audioConfig.channelCount))) {
        Log(LOG_E, @"Failed to queue audio sample: %s\n", SDL_GetError());
    }
}

static void queueSilence(double ms)
{
    int frames = (int)(ms * audioConfig.sampleRate / 1000);
    if (frames <= 0) {
        return;
    }
    if (spatialRenderer != nil) {
        [spatialRenderer enqueueSilenceFrames:frames];
        return;
    }
    short* silence = SDL_calloc((size_t)frames * audioConfig.channelCount, sizeof(short));
    if (silence != NULL) {
        queueAudio(silence, frames);
        SDL_free(silence);
    }
}

// Ramps the start of a frame up from silence, so a gap or a skipped frame doesn't click
static void fadeIn(short* samples, int frames)
{
    int rampFrames = MIN(frames, audioConfig.sampleRate / 1000);
    for (int i = 0; i < rampFrames; i++) {
        float gain = (float)i / rampFrames;
        for (int c = 0; c < audioConfig.channelCount; c++) {
            samples[i * audioConfig.channelCount + c] *= gain;
        }
    }
}

// Holds the newest decoded frame back from the output, so a skip can blend it into the frame
// before it instead of cutting between them, which clicks
static void holdFrame(const short* samples, int frames)
{
    if (heldFrames > 0) {
        queueAudio(heldFrame, heldFrames);
    }
    memcpy(heldFrame, samples, (size_t)frames * audioConfig.channelCount * sizeof(short));
    heldFrames = frames;
}

// Blends the held frame into the next one over a frame's length, which drops a frame's worth of time
static void crossfadeIntoHeld(const short* samples, int frames)
{
    for (int i = 0; i < frames; i++) {
        float gain = (float)i / frames;
        for (int c = 0; c < audioConfig.channelCount; c++) {
            int n = i * audioConfig.channelCount + c;
            heldFrame[n] = (short)(heldFrame[n] * (1 - gain) + samples[n] * gain);
        }
    }
}

// Grows the cushion after a packet came too late for it, so the same delay is absorbed next time
static void growCushion(double now)
{
    cushion.targetMs = MIN(cushion.targetMs + kCushionStepMs, kCushionMaxMs);
    cushion.lastUnderrunMs = now;
    cushion.lastShrinkMs = now;
    audioStats.underruns++;
}

// Runs every frame. When the next packet is late and the queue is about to run out, it fills in
// a frame with Opus's concealment, which carries on from the last audio. The output then never
// runs dry, which would cut the sound and make it restart. When the PC is quiet the host sends
// nothing, so after a while it fills with silence instead, and the next sound starts on time.
static void feedAudio(void)
{
    os_unfair_lock_lock(&audioLock);
    double queued = queuedAudioMs();
    if (queued < cushion.lowMs) {
        double frameMs = audioConfig.samplesPerFrame * 1000.0 / audioConfig.sampleRate;
        if (!concealing) {
            concealing = YES;
            concealedMs = 0;
        }
        int len = concealedMs < kConcealMaxMs ?
            opus_multistream_decode(opusDecoder, NULL, 0, concealBuffer, audioConfig.samplesPerFrame, 0) : 0;
        if (len > 0) {
            holdFrame(concealBuffer, len);
            concealedMs += frameMs;
        }
        else {
            // Concealment has faded out by now. Keep the output fed with silence, and fade the
            // next sound in, since it no longer follows on from what was played.
            if (heldFrames > 0) {
                queueAudio(heldFrame, heldFrames);
                heldFrames = 0;
            }
            queueSilence(cushion.targetMs - queued);
            cushion.fadeNext = YES;
        }
    }
    os_unfair_lock_unlock(&audioLock);
}

static void decodeAndPlaySample(char* sampleData, int sampleLength);

void ArDecodeAndPlaySample(char* sampleData, int sampleLength)
{
    if (!audioThreadRaised) {
        // A late wakeup here is heard as a gap, like a late packet
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        audioThreadRaised = YES;
    }
    os_unfair_lock_lock(&audioLock);
    decodeAndPlaySample(sampleData, sampleLength);
    concealing = NO;
    os_unfair_lock_unlock(&audioLock);
}

static void decodeAndPlaySample(char* sampleData, int sampleLength)
{
    double now = nowMs();
    if (audioStats.windowStartMs == 0) {
        resetAudioStats(now);
    }
    double gapMs = audioStats.lastArrivalMs > 0 ? now - audioStats.lastArrivalMs : 0;
    audioStats.lastArrivalMs = now;
    if (concealing && gapMs <= kAudioPauseMs) {
        // The gap was filled in, so the output kept playing, but this packet was late
        growCushion(now);
        Log(LOG_I, @"Audio packet %.0f ms late, filled in; keeping %.0f ms queued", gapMs, cushion.targetMs);
    }
    audioStats.packets++;
    audioStats.longestGapMs = MAX(audioStats.longestGapMs, gapMs);
    if (gapMs > audioConfig.samplesPerFrame * 4000.0 / audioConfig.sampleRate) {
        audioStats.lateGaps++;
    }

    // Only when something upstream is badly stuck. Normally every packet is decoded,
    // so the decoder's state stays continuous and packet loss concealment works.
    if (LiGetPendingAudioDuration() > 200) {
        audioStats.dropped++;
        cushion.fadeNext = YES;
        return;
    }

    if (spatialRenderer != nil && [spatialRenderer isFailing]) {
        Log(LOG_W, @"Audio renderer stopped playing. Switching to SDL.");
        [spatialRenderer stop];
        spatialRenderer = nil;
        if (!openSdlAudio()) {
            return;
        }
    }

    double frameMs = audioConfig.samplesPerFrame * 1000.0 / audioConfig.sampleRate;
    double queued = queuedAudioMs();
    audioStats.queuedSumMs += queued;
    audioStats.queuedMinMs = audioStats.queuedMinMs < 0 ? queued : MIN(audioStats.queuedMinMs, queued);
    logAudioStats(now, frameMs);

    if (queued <= 0) {
        // The feeder keeps the output from running dry, so this is a stall, or the switch to SDL.
        // Rebuild the cushion, and grow it if this packet was late rather than after a pause.
        if (gapMs <= kAudioPauseMs && !concealing) {
            growCushion(now);
            Log(LOG_I, @"Audio ran dry after a %.0f ms gap between packets; keeping %.0f ms queued", gapMs, cushion.targetMs);
        }
        cushion.aboveSinceMs = 0;
        queueSilence(cushion.targetMs - frameMs - heldFrames * 1000.0 / audioConfig.sampleRate);
        if (heldFrames > 0) {
            // The held frame now starts from silence, and this packet follows on from it
            fadeIn(heldFrame, heldFrames);
        }
        else {
            cushion.fadeNext = YES;
        }
    }

    int decodeLen = opus_multistream_decode(opusDecoder, (unsigned char *)sampleData, sampleLength,
                                            (short*)audioBuffer, audioConfig.samplesPerFrame, 0);
    if (decodeLen <= 0) {
        return;
    }

    // After a calm stretch, give back some latency
    if (cushion.targetMs > cushion.floorMs &&
        now - cushion.lastUnderrunMs > kCushionCalmMs && now - cushion.lastShrinkMs > kCushionCalmMs) {
        cushion.targetMs = MAX(cushion.targetMs - kCushionStepMs / 2, cushion.floorMs);
        cushion.lastShrinkMs = now;
    }

    // Late packets that arrive together pile up. Skip a frame now and then until the queue is
    // back near its target, rather than throwing away a whole burst.
    if (queued > cushion.targetMs + kCushionSlackMs) {
        if (cushion.aboveSinceMs == 0) {
            cushion.aboveSinceMs = now;
        }
        BOOL farOver = queued > cushion.targetMs + kCushionFarOverMs;
        BOOL overForAWhile = now - cushion.aboveSinceMs > 500 && now - cushion.lastSkipMs > 50;
        if (farOver || overForAWhile) {
            cushion.lastSkipMs = now;
            audioStats.skipped++;
            if (heldFrames == decodeLen && !cushion.fadeNext) {
                crossfadeIntoHeld((short*)audioBuffer, decodeLen);
            }
            else {
                cushion.fadeNext = YES;
            }
            return;
        }
    }
    else {
        cushion.aboveSinceMs = 0;
    }

    if (cushion.fadeNext) {
        fadeIn((short*)audioBuffer, decodeLen);
        cushion.fadeNext = NO;
    }
    holdFrame((short*)audioBuffer, decodeLen);
}

void ClStageStarting(int stage)
{
    [_callbacks stageStarting:LiGetStageName(stage)];
}

void ClStageComplete(int stage)
{
    [_callbacks stageComplete:LiGetStageName(stage)];
}

void ClStageFailed(int stage, int errorCode)
{
    [_callbacks stageFailed:LiGetStageName(stage) withError:errorCode portTestFlags:LiGetPortFlagsFromStage(stage)];
}

void ClConnectionStarted(void)
{
    [_callbacks connectionStarted];
}

void ClConnectionTerminated(int errorCode)
{
    [_callbacks connectionTerminated: errorCode];
}

void ClRumble(unsigned short controllerNumber, unsigned short lowFreqMotor, unsigned short highFreqMotor)
{
    [_callbacks rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

void ClConnectionStatusUpdate(int status)
{
    [_callbacks connectionStatusUpdate:status];
}

void ClSetHdrMode(bool enabled)
{
    [renderer setHdrMode:enabled];
    [_callbacks setHdrMode:enabled];
}

void ClRumbleTriggers(uint16_t controllerNumber, uint16_t leftTriggerMotor, uint16_t rightTriggerMotor)
{
    [_callbacks rumbleTriggers:controllerNumber leftTrigger:leftTriggerMotor rightTrigger:rightTriggerMotor];
}

void ClSetMotionEventState(uint16_t controllerNumber, uint8_t motionType, uint16_t reportRateHz)
{
    [_callbacks setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

void ClSetControllerLED(uint16_t controllerNumber, uint8_t r, uint8_t g, uint8_t b)
{
    [_callbacks setControllerLed:controllerNumber r:r g:g b:b];
}

void ClSetAdaptiveTriggers(uint16_t controllerNumber, uint8_t eventFlags, uint8_t typeLeft, uint8_t typeRight, uint8_t *left, uint8_t *right)
{
    [_callbacks setAdaptiveTriggers:controllerNumber
                         eventFlags:eventFlags
                           typeLeft:typeLeft
                          typeRight:typeRight
                               left:[NSData dataWithBytes:left length:DS_EFFECT_PAYLOAD_SIZE]
                              right:[NSData dataWithBytes:right length:DS_EFFECT_PAYLOAD_SIZE]];
}

-(void) terminate
{
    // Interrupt any action blocking LiStartConnection(). This is
    // thread-safe and done outside initLock on purpose, since we
    // won't be able to acquire it if LiStartConnection is in
    // progress.
    LiInterruptConnection();
    
    dispatch_group_enter(stopping);
    // We dispatch this async to get out because this can be invoked
    // on a thread inside common and we don't want to deadlock. It also avoids
    // blocking on the caller's thread waiting to acquire initLock.
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        [initLock lock];
        LiStopConnection();
        [initLock unlock];
        dispatch_group_leave(stopping);
    });
}

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks
{
    self = [super init];

    // Use a lock to ensure that only one thread is initializing
    // or deinitializing a connection at a time.
    if (initLock == nil) {
        initLock = [[NSLock alloc] init];
        stopping = dispatch_group_create();
    }
    
    if (videoStatsLock == nil) {
        videoStatsLock = [[NSLock alloc] init];
    }
    
    NSString *rawAddress = [Utils addressPortStringToAddress:config.host];
    strncpy(_hostString,
            [rawAddress cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_hostString) - 1);
    strncpy(_appVersionString,
            [config.appVersion cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_appVersionString) - 1);
    if (config.gfeVersion != nil) {
        strncpy(_gfeVersionString,
                [config.gfeVersion cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_gfeVersionString) - 1);
    }
    if (config.rtspSessionUrl != nil) {
        strncpy(_rtspSessionUrl,
                [config.rtspSessionUrl cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_rtspSessionUrl) - 1);
    }

    LiInitializeServerInformation(&_serverInfo);
    _serverInfo.address = _hostString;
    _serverInfo.serverInfoAppVersion = _appVersionString;
    if (config.gfeVersion != nil) {
        _serverInfo.serverInfoGfeVersion = _gfeVersionString;
    }
    if (config.rtspSessionUrl != nil) {
        _serverInfo.rtspSessionUrl = _rtspSessionUrl;
    }
    _serverInfo.serverCodecModeSupport = config.serverCodecModeSupport;

    renderer = myRenderer;
    _callbacks = callbacks;

    LiInitializeStreamConfiguration(&_streamConfig);
    _streamConfig.width = config.width;
    _streamConfig.height = config.height;
    _streamConfig.fps = config.frameRate;
    _streamConfig.bitrate = config.bitRate;
    _streamConfig.supportedVideoFormats = config.supportedVideoFormats;
    _streamConfig.audioConfiguration = config.audioConfiguration;
    
    // Since we require iOS 12 or above, we're guaranteed to be running
    // on a 64-bit device with ARMv8 crypto instructions, so we don't
    // need to check for that here.
    _streamConfig.encryptionFlags = ENCFLG_ALL;
    
    if ([Utils isActiveNetworkVPN]) {
        // Force remote streaming mode when a VPN is connected
        _streamConfig.streamingRemotely = STREAM_CFG_REMOTE;
        _streamConfig.packetSize = 1024;
    }
    else {
        // Detect remote streaming automatically based on the IP address of the target
        _streamConfig.streamingRemotely = STREAM_CFG_AUTO;
        _streamConfig.packetSize = 1392;
    }

    memcpy(_streamConfig.remoteInputAesKey, [config.riKey bytes], [config.riKey length]);
    memset(_streamConfig.remoteInputAesIv, 0, 16);
    int riKeyId = htonl(config.riKeyId);
    memcpy(_streamConfig.remoteInputAesIv, &riKeyId, sizeof(riKeyId));

    LiInitializeVideoCallbacks(&_drCallbacks);
    _drCallbacks.setup = DrDecoderSetup;
    _drCallbacks.start = DrStart;
    _drCallbacks.stop = DrStop;
    _drCallbacks.capabilities = CAPABILITY_PULL_RENDERER |
                                CAPABILITY_REFERENCE_FRAME_INVALIDATION_HEVC |
                                CAPABILITY_REFERENCE_FRAME_INVALIDATION_AV1;

    LiInitializeAudioCallbacks(&_arCallbacks);
    _arCallbacks.init = ArInit;
    _arCallbacks.cleanup = ArCleanup;
    _arCallbacks.decodeAndPlaySample = ArDecodeAndPlaySample;
    _arCallbacks.capabilities = CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION;

    LiInitializeConnectionCallbacks(&_clCallbacks);
    _clCallbacks.stageStarting = ClStageStarting;
    _clCallbacks.stageComplete = ClStageComplete;
    _clCallbacks.stageFailed = ClStageFailed;
    _clCallbacks.connectionStarted = ClConnectionStarted;
    _clCallbacks.connectionTerminated = ClConnectionTerminated;
    _clCallbacks.rumble = ClRumble;
    _clCallbacks.connectionStatusUpdate = ClConnectionStatusUpdate;
    _clCallbacks.setHdrMode = ClSetHdrMode;
    _clCallbacks.rumbleTriggers = ClRumbleTriggers;
    _clCallbacks.setMotionEventState = ClSetMotionEventState;
    _clCallbacks.setControllerLED = ClSetControllerLED;
    _clCallbacks.setAdaptiveTriggers = ClSetAdaptiveTriggers;

    return self;
}

-(void) main
{
    dispatch_group_wait(stopping, DISPATCH_TIME_FOREVER);
    [initLock lock];
    LiStartConnection(&_serverInfo,
                      &_streamConfig,
                      &_clCallbacks,
                      &_drCallbacks,
                      &_arCallbacks,
                      NULL, 0,
                      NULL, 0);
    [initLock unlock];
}

@end
