//
//  StreamConfigurationBuilder.m
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import "StreamConfigurationBuilder.h"
#import "SpatialAudioRenderer.h"
#import "DataManager.h"
#import "TemporarySettings.h"
#import "ControllerSupport.h"
#import "StreamFrameViewController.h"

#import <AVFoundation/AVFoundation.h>
#import <VideoToolbox/VideoToolbox.h>

#if TARGET_OS_TV
#import <sys/utsname.h>
#endif

#include <Limelight.h>

@implementation StreamConfigurationBuilder

+ (StreamConfiguration*) configurationForApp:(TemporaryApp*)app screen:(UIScreen*)screen {
    StreamConfiguration* config = [[StreamConfiguration alloc] init];
    config.host = app.host.activeAddress;
    config.httpsPort = app.host.httpsPort;
    config.appID = app.id;
    config.appName = app.name;
    config.serverCert = app.host.serverCert;
    
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* streamSettings = [dataMan getSettingsForHost:app.host appId:app.id];
    
    config.frameRate = [streamSettings.framerate intValue];
    // Don't stream more FPS than the display can show
    if (screen != nil && config.frameRate > screen.maximumFramesPerSecond) {
        config.frameRate = (int)screen.maximumFramesPerSecond;
        Log(LOG_W, @"Clamping FPS to maximum refresh rate: %d", config.frameRate);
    }
    
    config.height = [streamSettings.height intValue];
    config.width = [streamSettings.width intValue];
#if TARGET_OS_TV
    // Don't allow streaming 4K on the Apple TV HD
    struct utsname systemInfo;
    uname(&systemInfo);
    if (strcmp(systemInfo.machine, "AppleTV5,3") == 0 && config.height >= 2160) {
        Log(LOG_W, @"4K streaming not supported on Apple TV HD");
        config.width = 1920;
        config.height = 1080;
    }
#endif
    
    config.bitRate = [streamSettings.bitrate intValue];
    
    // The bitrate can't change once the stream starts, so go easier from the
    // start when the device is hot or saving battery
    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"disablePowerAdaptation"]) {
        NSProcessInfo* info = [NSProcessInfo processInfo];
        if (info.isLowPowerModeEnabled && config.frameRate > 60) {
            // Low Power Mode caps the screen at 60 Hz, so more frames only cost battery
            Log(LOG_I, @"Low Power Mode is on, streaming at 60 FPS instead of %d", config.frameRate);
            config.bitRate = config.bitRate * 60 / config.frameRate;
            config.frameRate = 60;
        }
        if (info.thermalState >= NSProcessInfoThermalStateSerious) {
            Log(LOG_W, @"Device is hot, lowering the bitrate from %d Kbps", config.bitRate);
            config.bitRate = config.bitRate * 3 / 4;
        }
    }
    config.optimizeGameSettings = streamSettings.optimizeGames;
    config.playAudioOnPC = streamSettings.playAudioOnPC;
    config.useFramePacing = streamSettings.useFramePacing;
    config.swapABXYButtons = streamSettings.swapABXYButtons;
    
    // multiController must be set before calling getConnectedGamepadMask
    config.multiController = streamSettings.multiController;
    config.gamepadMask = [ControllerSupport getConnectedGamepadMask:config];
    
    // Probe for supported channel configurations
    [[AVAudioSession sharedInstance] setSupportsMultichannelContent:YES error:nil];
    Log(LOG_I, @"Audio device supports %d channels, Spatial Audio %@",
        (int)[AVAudioSession sharedInstance].maximumOutputNumberOfChannels,
        [SpatialAudioRenderer isSpatialAudioActive] ? @"on" : @"off");
    
    int numberOfChannels = [SpatialAudioRenderer playableChannelsForRequested:[streamSettings.audioConfig intValue]];
    Log(LOG_I, @"Selected number of audio channels %d", numberOfChannels);
    if (numberOfChannels >= 8) {
        config.audioConfiguration = AUDIO_CONFIGURATION_71_SURROUND;
    }
    else if (numberOfChannels >= 6) {
        config.audioConfiguration = AUDIO_CONFIGURATION_51_SURROUND;
    }
    else {
        config.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    }
    
    config.serverCodecModeSupport = app.host.serverCodecModeSupport;
    
    switch (streamSettings.preferredCodec) {
        case CODEC_PREF_AV1:
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) {
                config.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN8;
            }
#endif
            // Fall-through
            
        case CODEC_PREF_AUTO:
        case CODEC_PREF_HEVC:
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                config.supportedVideoFormats |= VIDEO_FORMAT_H265;
            }
            // Fall-through
            
        case CODEC_PREF_H264:
            config.supportedVideoFormats |= VIDEO_FORMAT_H264;
            break;
    }
    
    // HEVC is supported if the user wants it (or it's required by the chosen resolution) and the SoC supports it
    if ((config.width > 4096 || config.height > 4096 || streamSettings.enableHdr) && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        config.supportedVideoFormats |= VIDEO_FORMAT_H265;
        
        // HEVC Main10 is supported if the user wants it and the display supports it
        if (streamSettings.enableHdr && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
            config.supportedVideoFormats |= VIDEO_FORMAT_H265_MAIN10;
        }
    }
    
    // 4:4:4 HEVC if the user turned it on. The host only picks it if it can encode it.
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"enableYUV444"] && (config.supportedVideoFormats & VIDEO_FORMAT_H265)) {
        config.supportedVideoFormats |= VIDEO_FORMAT_H265_REXT8_444;
        if (config.supportedVideoFormats & VIDEO_FORMAT_H265_MAIN10) {
            config.supportedVideoFormats |= VIDEO_FORMAT_H265_REXT10_444;
        }
    }
    
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
    // Add the AV1 Main10 format if AV1 and HDR are both enabled and supported
    if ((config.supportedVideoFormats & VIDEO_FORMAT_MASK_AV1) && streamSettings.enableHdr &&
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
        config.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN10;
    }
#endif
    
    return config;
}

+ (UIViewController*) streamViewControllerWithConfiguration:(StreamConfiguration*)config overlay:(id<StreamOverlay>)overlay dismissalHandler:(void (^)(void))handler {
    StreamFrameViewController* stream = [[StreamFrameViewController alloc] init];
    stream.streamConfig = config;
    stream.overlay = overlay;
    stream.dismissalHandler = handler;
    return stream;
}

@end
