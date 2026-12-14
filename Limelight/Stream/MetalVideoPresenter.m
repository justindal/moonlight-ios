//
//  MetalVideoPresenter.m
//  Moonlight
//

#import "MetalVideoPresenter.h"

@import Metal;
@import CoreVideo;
@import VideoToolbox;
#include <stdatomic.h>
#include <os/signpost.h>
#include <mach/mach_time.h>
// MetalFX isn't in the simulator SDKs, and tvOS only gets it in 27.2
#if !TARGET_OS_TV && __has_include(<MetalFX/MetalFX.h>)
#define HAS_METALFX 1
@import MetalFX;
#endif

#include <os/lock.h>
#include <simd/simd.h>

// The ML super resolution scaler isn't in the simulator SDKs
#if !TARGET_OS_SIMULATOR
#define HAS_SUPER_RESOLUTION 1
#endif

// Compiled at runtime so the build doesn't need the Metal toolchain
static NSString* const kShaderSource = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct VertexOut { float4 position [[position]]; float2 uv; };\n"
"struct CscParams { float3x3 matrix; float3 offsets; };\n"
"vertex VertexOut videoVertex(uint vid [[vertex_id]]) {\n"
"    // One triangle that covers the whole target\n"
"    float2 uv = float2((vid << 1) & 2, vid & 2);\n"
"    VertexOut out;\n"
"    out.position = float4(uv * float2(2, -2) + float2(-1, 1), 0, 1);\n"
"    out.uv = uv;\n"
"    return out;\n"
"}\n"
"fragment float4 videoFragment(VertexOut in [[stage_in]],\n"
"                              texture2d<float> luma [[texture(0)]],\n"
"                              texture2d<float> chroma [[texture(1)]],\n"
"                              constant CscParams& csc [[buffer(0)]]) {\n"
"    constexpr sampler s(filter::linear, address::clamp_to_edge);\n"
"    float3 yuv = float3(luma.sample(s, in.uv).r, chroma.sample(s, in.uv).rg) - csc.offsets;\n"
"    return float4(saturate(csc.matrix * yuv), 1);\n"
"}\n";

typedef struct {
    simd_float3x3 matrix;
    simd_float3 offsets;
} CscParams;

@interface MetalVideoPresenter () <CAMetalDisplayLinkDelegate>
@end

@implementation MetalVideoPresenter {
    id<MTLCommandQueue> _queue;
    id<MTLRenderPipelineState> _pipelines[2]; // SDR, HDR
    CVMetalTextureCacheRef _textureCache;
    int _frameRate;
    BOOL _upscalingRequested;

    VTDecompressionSessionRef _session;
    CMVideoFormatDescriptionRef _sessionFormat;
    BOOL _decoderFailed;

    // The newest decoded frame that hasn't been drawn yet
    os_unfair_lock _mailboxLock;
    CVPixelBufferRef _pendingFrame;
    
    // Stats, reset each time they're read
    _Atomic uint64_t _decodeTicks;
    _Atomic int _decodedFrames;
    _Atomic int _droppedFrames;
    os_log_t _signpostLog;

    NSThread* _renderThread;
    CAMetalDisplayLink* _displayLink;
    BOOL _renderThreadStopped;
    BOOL _hdrConfigured;
    NSData* _mdcv;
    NSData* _cll;
    BOOL _metadataChanged;

    // MetalFX spatial upscaling, rebuilt when sizes change
    id _scaler;
    
    // VideoToolbox super resolution, set up off the render thread because
    // loading its model takes longer than a frame
    BOOL _superResolutionRequested;
    os_unfair_lock _srLock;
    id _srProcessor;                 // VTFrameProcessor, guarded by _srLock
    CVPixelBufferPoolRef _srPool;    // guarded by _srLock
    size_t _srWidth, _srHeight;      // source size the processor was set up for
    OSType _srFormat;
    _Atomic BOOL _srPreparing;
    BOOL _srStopped;                 // guarded by _srLock, so a setup that finishes late is thrown away
    int64_t _srFrameIndex;
    id<MTLTexture> _scalerInput;
    id<MTLTexture> _scalerOutput;
}

- (nullable instancetype)initWithFrameRate:(int)frameRate upscaling:(BOOL)upscaling
{
    self = [super init];
    if (self == nil) {
        return nil;
    }

    _signpostLog = os_log_create("com.moonlight-stream.Moonlight", OS_LOG_CATEGORY_POINTS_OF_INTEREST);
    _device = MTLCreateSystemDefaultDevice();
    if (_device == nil) {
        return nil;
    }
    _queue = [_device newCommandQueue];
    _frameRate = frameRate;
    _upscalingRequested = upscaling;
    _superResolutionRequested = [[NSUserDefaults standardUserDefaults] boolForKey:@"superResolution"];
    _srLock = OS_UNFAIR_LOCK_INIT;
    _mailboxLock = OS_UNFAIR_LOCK_INIT;

    NSError* error;
    id<MTLLibrary> library = [_device newLibraryWithSource:kShaderSource options:nil error:&error];
    if (library == nil) {
        Log(LOG_E, @"Failed to compile video shaders: %@", error);
        return nil;
    }

    MTLPixelFormat formats[2] = { MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA16Float };
    for (int i = 0; i < 2; i++) {
        MTLRenderPipelineDescriptor* desc = [[MTLRenderPipelineDescriptor alloc] init];
        desc.vertexFunction = [library newFunctionWithName:@"videoVertex"];
        desc.fragmentFunction = [library newFunctionWithName:@"videoFragment"];
        desc.colorAttachments[0].pixelFormat = formats[i];
        _pipelines[i] = [_device newRenderPipelineStateWithDescriptor:desc error:&error];
        if (_pipelines[i] == nil) {
            Log(LOG_E, @"Failed to create video pipeline: %@", error);
            return nil;
        }
    }

    if (CVMetalTextureCacheCreate(kCFAllocatorDefault, NULL, _device, NULL, &_textureCache) != kCVReturnSuccess) {
        return nil;
    }

    _layer = [CAMetalLayer layer];
    _layer.device = _device;
    _layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _layer.opaque = YES;
    // MetalFX output is copied into the drawable
    _layer.framebufferOnly = NO;
    _layer.backgroundColor = [UIColor blackColor].CGColor;
    CGColorSpaceRef sdr = CGColorSpaceCreateWithName(kCGColorSpaceITUR_709);
    _layer.colorspace = sdr;
    CGColorSpaceRelease(sdr);
    // Hidden until the first frame, so the connection progress stays visible
    _layer.hidden = YES;

    return self;
}

- (void)dealloc
{
    [self invalidateSession];
    if (_pendingFrame != NULL) {
        CVPixelBufferRelease(_pendingFrame);
    }
    if (_textureCache != NULL) {
        CFRelease(_textureCache);
    }
}

#pragma mark - Decoding

- (void)invalidateSession
{
    if (_session != NULL) {
        VTDecompressionSessionWaitForAsynchronousFrames(_session);
        VTDecompressionSessionInvalidate(_session);
        CFRelease(_session);
        _session = NULL;
    }
    if (_sessionFormat != NULL) {
        CFRelease(_sessionFormat);
        _sessionFormat = NULL;
    }
}

static OSType outputPixelFormat(CMVideoFormatDescriptionRef format)
{
    BOOL fullRange = [(__bridge NSNumber*)CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_FullRangeVideo) boolValue];
    NSNumber* bits = (__bridge NSNumber*)CMFormatDescriptionGetExtension(format, (__bridge CFStringRef)@"BitsPerComponent");
    CFStringRef transfer = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_TransferFunction);
    BOOL tenBit = bits.intValue > 8 || (transfer != NULL && CFEqual(transfer, kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ));

    // 4:4:4 streams decode to full chroma; everything else is 4:2:0
    BOOL fullChroma = NO;
    CFDictionaryRef atoms = CMFormatDescriptionGetExtension(format, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
    if (atoms != NULL) {
        NSData* hvcC = ((__bridge NSDictionary*)atoms)[@"hvcC"];
        // hvcC byte 16 holds chroma_format_idc in its low 2 bits, and byte 1 the profile
        if (hvcC.length > 17) {
            const uint8_t* bytes = hvcC.bytes;
            fullChroma = (bytes[16] & 0x3) == 3;
            tenBit = tenBit || ((bytes[17] & 0x7) + 8) > 8;
        }
    }

    if (fullChroma) {
        if (tenBit) {
            return fullRange ? kCVPixelFormatType_444YpCbCr10BiPlanarFullRange : kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange;
        }
        return fullRange ? kCVPixelFormatType_444YpCbCr8BiPlanarFullRange : kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange;
    }
    if (tenBit) {
        return fullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange;
    }
    return fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
}

- (BOOL)createSessionForFormat:(CMVideoFormatDescriptionRef)format
{
    [self invalidateSession];

    NSDictionary* destination = @{
        (__bridge NSString*)kCVPixelBufferPixelFormatTypeKey: @(outputPixelFormat(format)),
        (__bridge NSString*)kCVPixelBufferMetalCompatibilityKey: @YES,
    };
    OSStatus status = VTDecompressionSessionCreate(kCFAllocatorDefault, format, NULL,
                                                   (__bridge CFDictionaryRef)destination, NULL, &_session);
    if (status != noErr) {
        Log(LOG_E, @"VTDecompressionSessionCreate failed: %d", (int)status);
        _session = NULL;
        return NO;
    }
    VTSessionSetProperty(_session, kVTDecompressionPropertyKey_RealTime, kCFBooleanTrue);
    _sessionFormat = (CMVideoFormatDescriptionRef)CFRetain(format);
    return YES;
}

- (BOOL)decodeSampleBuffer:(CMSampleBufferRef)sampleBuffer
{
    CMVideoFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sampleBuffer);

    if (_decoderFailed) {
        // Start over on the next IDR frame, which brings a new format description
        _decoderFailed = NO;
        [self invalidateSession];
        return NO;
    }

    if (format != _sessionFormat) {
        if (_session == NULL || !VTDecompressionSessionCanAcceptFormatDescription(_session, format)) {
            if (![self createSessionForFormat:format]) {
                return NO;
            }
        }
        else {
            CFRelease(_sessionFormat);
            _sessionFormat = (CMVideoFormatDescriptionRef)CFRetain(format);
        }
    }

    __weak typeof(self) weakSelf = self;
    uint64_t start = mach_absolute_time();
    os_signpost_id_t signpost = os_signpost_id_generate(_signpostLog);
    os_signpost_interval_begin(_signpostLog, signpost, "Decode");
    os_log_t signpostLog = _signpostLog;
    OSStatus status = VTDecompressionSessionDecodeFrameWithOutputHandler(_session, sampleBuffer,
                                                                         kVTDecodeFrame_EnableAsynchronousDecompression | kVTDecodeFrame_1xRealTimePlayback,
                                                                         NULL,
                                                                         ^(OSStatus status, VTDecodeInfoFlags infoFlags, CVImageBufferRef imageBuffer, CMTime presentationTimeStamp, CMTime presentationDuration) {
        os_signpost_interval_end(signpostLog, signpost, "Decode");
        [weakSelf decodedFrame:imageBuffer status:status ticks:mach_absolute_time() - start];
    });
    if (status != noErr) {
        Log(LOG_E, @"VTDecompressionSessionDecodeFrame failed: %d", (int)status);
        [self invalidateSession];
        return NO;
    }
    return YES;
}

- (void)decodedFrame:(CVImageBufferRef)imageBuffer status:(OSStatus)status ticks:(uint64_t)ticks
{
    if (status != noErr || imageBuffer == NULL) {
        Log(LOG_W, @"Video decode error: %d", (int)status);
        _decoderFailed = YES;
        return;
    }

    [self showFrame:imageBuffer decodeTicks:ticks];
}

- (void)showFrame:(CVPixelBufferRef)frame decodeTicks:(uint64_t)ticks
{
    atomic_fetch_add(&_decodeTicks, ticks);
    atomic_fetch_add(&_decodedFrames, 1);
    
    CVPixelBufferRetain(frame);
    os_unfair_lock_lock(&_mailboxLock);
    CVPixelBufferRef dropped = _pendingFrame;
    _pendingFrame = frame;
    os_unfair_lock_unlock(&_mailboxLock);
    if (dropped != NULL) {
        // A newer frame arrived before the screen showed this one
        atomic_fetch_add(&_droppedFrames, 1);
        CVPixelBufferRelease(dropped);
    }
}

- (void)takeAverageDecodeTime:(double*)decodeMs droppedFrames:(int*)dropped
{
    uint64_t ticks = atomic_exchange(&_decodeTicks, 0);
    int frames = atomic_exchange(&_decodedFrames, 0);
    *dropped = atomic_exchange(&_droppedFrames, 0);
    
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    *decodeMs = frames > 0 ? (double)ticks * timebase.numer / timebase.denom / frames / 1e6 : 0;
}

- (void)setMasteringDisplayColorVolume:(NSData*)mdcv contentLightLevel:(NSData*)cll
{
    @synchronized (self) {
        _mdcv = mdcv;
        _cll = cll;
        _metadataChanged = YES;
    }
}

#pragma mark - Rendering

- (void)start
{
    os_unfair_lock_lock(&_srLock);
    _srStopped = NO;
    os_unfair_lock_unlock(&_srLock);
    _renderThreadStopped = NO;
    _renderThread = [[NSThread alloc] initWithTarget:self selector:@selector(renderThreadMain) object:nil];
    _renderThread.name = @"Metal Video";
    _renderThread.qualityOfService = NSQualityOfServiceUserInteractive;
    [_renderThread start];
}

- (void)renderThreadMain
{
    @autoreleasepool {
        _displayLink = [[CAMetalDisplayLink alloc] initWithMetalLayer:_layer];
        _displayLink.delegate = self;
        _displayLink.preferredFrameLatency = 1;
        _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(_frameRate, _frameRate, _frameRate);
        [_displayLink addToRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
    }

    while (!_renderThreadStopped) {
        @autoreleasepool {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate distantFuture]];
        }
    }
}

- (void)stopRenderThread
{
    [_displayLink invalidate];
    _displayLink = nil;
    _renderThreadStopped = YES;
    CFRunLoopStop(CFRunLoopGetCurrent());
}

- (void)stop
{
    if (_renderThread != nil) {
        [self performSelector:@selector(stopRenderThread) onThread:_renderThread withObject:nil waitUntilDone:YES];
        _renderThread = nil;
    }
    [self invalidateSession];
    os_unfair_lock_lock(&_srLock);
    _srStopped = YES;
    os_unfair_lock_unlock(&_srLock);
    [self endSuperResolution];
}

- (void)endSuperResolution
{
    os_unfair_lock_lock(&_srLock);
    id processor = _srProcessor;
    CVPixelBufferPoolRef pool = _srPool;
    _srProcessor = nil;
    _srPool = NULL;
    os_unfair_lock_unlock(&_srLock);
#if HAS_SUPER_RESOLUTION
    if (@available(iOS 26.0, tvOS 26.0, *)) {
        [(VTFrameProcessor*)processor endSession];
    }
#else
    (void)processor;
#endif
    if (pool != NULL) {
        CVPixelBufferPoolRelease(pool);
    }
}

// Starts a super resolution session for this source size on a background queue
- (void)prepareSuperResolutionForFrame:(CVPixelBufferRef)frame drawableSize:(CGSize)drawableSize
{
#if HAS_SUPER_RESOLUTION
    if (@available(iOS 26.0, tvOS 26.0, *)) {
        size_t width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame);
        OSType format = CVPixelBufferGetPixelFormatType(frame);
        if (_srPreparing || (width == _srWidth && height == _srHeight && format == _srFormat)) {
            return;
        }
        _srPreparing = YES;
        _srWidth = width;
        _srHeight = height;
        _srFormat = format;
        [self endSuperResolution];
        
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [self startSuperResolutionWidth:width height:height format:format target:drawableSize.width / width];
            self->_srPreparing = NO;
        });
    }
#endif
}

#if HAS_SUPER_RESOLUTION
- (void)startSuperResolutionWidth:(size_t)width height:(size_t)height format:(OSType)format target:(double)target API_AVAILABLE(ios(26.0), tvos(26.0))
{
    if (!VTLowLatencySuperResolutionScalerConfiguration.isSupported) {
        Log(LOG_W, @"Super resolution isn't supported on this device");
        return;
    }
    
    // The smallest scale that fills the screen, or the biggest one there is
    NSArray<NSNumber*>* factors = [VTLowLatencySuperResolutionScalerConfiguration supportedScaleFactorsForFrameWidth:width frameHeight:height];
    float scale = 0;
    for (NSNumber* factor in [factors sortedArrayUsingSelector:@selector(compare:)]) {
        scale = factor.floatValue;
        if (scale >= target) {
            break;
        }
    }
    if (scale <= 1) {
        Log(LOG_W, @"Super resolution can't scale %zux%zu", width, height);
        return;
    }
    
    VTLowLatencySuperResolutionScalerConfiguration* config =
        [[VTLowLatencySuperResolutionScalerConfiguration alloc] initWithFrameWidth:width frameHeight:height scaleFactor:scale];
    if (![config.frameSupportedPixelFormats containsObject:@(format)]) {
        Log(LOG_W, @"Super resolution doesn't take pixel format %08x", (unsigned)format);
        return;
    }
    // The output keeps the source format, which the renderer knows how to draw
    id outputFormats = config.destinationPixelBufferAttributes[(__bridge NSString*)kCVPixelBufferPixelFormatTypeKey];
    if ([outputFormats isKindOfClass:[NSArray class]] ? ![outputFormats containsObject:@(format)] :
        (outputFormats != nil && ![outputFormats isEqual:@(format)])) {
        Log(LOG_W, @"Super resolution can't output pixel format %08x", (unsigned)format);
        return;
    }
    
    VTFrameProcessor* processor = [[VTFrameProcessor alloc] init];
    NSError* error;
    if (![processor startSessionWithConfiguration:config error:&error]) {
        Log(LOG_W, @"Super resolution failed to start: %@", error);
        return;
    }
    
    NSMutableDictionary* attributes = [config.destinationPixelBufferAttributes mutableCopy];
    attributes[(__bridge NSString*)kCVPixelBufferWidthKey] = @((size_t)(width * scale));
    attributes[(__bridge NSString*)kCVPixelBufferHeightKey] = @((size_t)(height * scale));
    attributes[(__bridge NSString*)kCVPixelBufferPixelFormatTypeKey] = @(format);
    attributes[(__bridge NSString*)kCVPixelBufferMetalCompatibilityKey] = @YES;
    attributes[(__bridge NSString*)kCVPixelBufferIOSurfacePropertiesKey] = @{};
    CVPixelBufferPoolRef pool = NULL;
    if (CVPixelBufferPoolCreate(kCFAllocatorDefault, NULL, (__bridge CFDictionaryRef)attributes, &pool) != kCVReturnSuccess) {
        Log(LOG_W, @"Super resolution couldn't make output buffers");
        [processor endSession];
        return;
    }
    
    os_unfair_lock_lock(&_srLock);
    BOOL stopped = _srStopped;
    if (!stopped) {
        _srProcessor = processor;
        _srPool = pool;
    }
    os_unfair_lock_unlock(&_srLock);
    if (stopped) {
        // The stream ended while this was setting up
        [processor endSession];
        CVPixelBufferPoolRelease(pool);
        return;
    }
    Log(LOG_I, @"Super resolution scaling %zux%zu by %.1fx", width, height, scale);
}
#endif

// Encodes super resolution of the frame into the command buffer. Returns the
// bigger frame (retained) or NULL when super resolution isn't running.
- (CVPixelBufferRef)superResolveFrame:(CVPixelBufferRef)frame commandBuffer:(id<MTLCommandBuffer>)commandBuffer drawableSize:(CGSize)drawableSize CF_RETURNS_RETAINED
{
#if HAS_SUPER_RESOLUTION
    if (@available(iOS 26.0, tvOS 26.0, *)) {
        if (!_superResolutionRequested || drawableSize.width <= CVPixelBufferGetWidth(frame)) {
            return NULL;
        }
        [self prepareSuperResolutionForFrame:frame drawableSize:drawableSize];
        
        os_unfair_lock_lock(&_srLock);
        VTFrameProcessor* processor = _srProcessor;
        CVPixelBufferPoolRef pool = _srPool;
        if (pool != NULL) CVPixelBufferPoolRetain(pool);
        os_unfair_lock_unlock(&_srLock);
        if (processor == nil || pool == NULL || CVPixelBufferGetWidth(frame) != _srWidth || CVPixelBufferGetHeight(frame) != _srHeight) {
            if (pool != NULL) CVPixelBufferPoolRelease(pool);
            return NULL;
        }
        
        CVPixelBufferRef output = NULL;
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output);
        CVPixelBufferPoolRelease(pool);
        if (output == NULL) {
            return NULL;
        }
        // Keep the color matrix and HDR tags for the color conversion
        CVBufferPropagateAttachments(frame, output);
        
        CMTime time = CMTimeMake(_srFrameIndex++, 1000);
        VTFrameProcessorFrame* source = [[VTFrameProcessorFrame alloc] initWithBuffer:frame presentationTimeStamp:time];
        VTFrameProcessorFrame* destination = [[VTFrameProcessorFrame alloc] initWithBuffer:output presentationTimeStamp:time];
        if (source == nil || destination == nil) {
            CVPixelBufferRelease(output);
            return NULL;
        }
        VTLowLatencySuperResolutionScalerParameters* parameters =
            [[VTLowLatencySuperResolutionScalerParameters alloc] initWithSourceFrame:source destinationFrame:destination];
        [processor processWithCommandBuffer:commandBuffer parameters:parameters];
        return output;
    }
#endif
    return NULL;
}

static BOOL isTenBit(OSType format)
{
    return format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
           format == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange || format == kCVPixelFormatType_444YpCbCr10BiPlanarFullRange;
}

static BOOL isFullRange(OSType format)
{
    return format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
           format == kCVPixelFormatType_444YpCbCr8BiPlanarFullRange || format == kCVPixelFormatType_444YpCbCr10BiPlanarFullRange;
}

static CscParams cscParamsForFrame(CVPixelBufferRef frame)
{
    // Luma weights for the frame's color matrix
    float kr = 0.2126f, kb = 0.0722f;
    CFTypeRef matrix = CVBufferCopyAttachment(frame, kCVImageBufferYCbCrMatrixKey, NULL);
    if (matrix != NULL) {
        if (CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4) || CFEqual(matrix, kCVImageBufferYCbCrMatrix_SMPTE_240M_1995)) {
            kr = 0.299f; kb = 0.114f;
        }
        else if (CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_2020)) {
            kr = 0.2627f; kb = 0.0593f;
        }
        CFRelease(matrix);
    }
    float kg = 1.0f - kr - kb;

    OSType format = CVPixelBufferGetPixelFormatType(frame);
    // Unorm samples of 8 bit values, or of 10 bit values in the top of 16 bits
    float maxCode = isTenBit(format) ? 1023.0f : 255.0f;
    float step = isTenBit(format) ? 4.0f : 1.0f;
    float yOffset = 0, yScale = 1, cScale = 1;
    float cOffset = 128.0f * step / maxCode;
    if (!isFullRange(format)) {
        yOffset = 16.0f * step / maxCode;
        yScale = maxCode / (219.0f * step);
        cScale = maxCode / (224.0f * step);
    }

    CscParams params;
    // Columns are Y, Cb, Cr
    params.matrix = simd_matrix(simd_make_float3(yScale, yScale, yScale),
                                simd_make_float3(0, -2.0f * kb * (1 - kb) / kg * cScale, 2.0f * (1 - kb) * cScale),
                                simd_make_float3(2.0f * (1 - kr) * cScale, -2.0f * kr * (1 - kr) / kg * cScale, 0));
    params.offsets = simd_make_float3(yOffset, cOffset, cOffset);
    return params;
}

- (void)configureLayerForFrame:(CVPixelBufferRef)frame
{
    CFTypeRef transfer = CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, NULL);
    BOOL hdr = transfer != NULL && CFEqual(transfer, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ);
    if (transfer != NULL) {
        CFRelease(transfer);
    }

    BOOL metadataChanged;
    NSData* mdcv;
    NSData* cll;
    @synchronized (self) {
        metadataChanged = _metadataChanged;
        _metadataChanged = NO;
        mdcv = _mdcv;
        cll = _cll;
    }

    if (hdr == _hdrConfigured && !metadataChanged) {
        return;
    }
    _hdrConfigured = hdr;

    // The PQ signal passes straight through and the system maps it to the display's headroom
    CGColorSpaceRef colorspace = CGColorSpaceCreateWithName(hdr ? kCGColorSpaceITUR_2100_PQ : kCGColorSpaceITUR_709);
    _layer.pixelFormat = hdr ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm;
    _layer.colorspace = colorspace;
    CGColorSpaceRelease(colorspace);
#if !TARGET_OS_TV
    _layer.wantsExtendedDynamicRangeContent = hdr;
    if (hdr) {
        _layer.EDRMetadata = [CAEDRMetadata HDR10MetadataWithDisplayInfo:mdcv contentInfo:cll opticalOutputScale:203];
    }
    else {
        _layer.EDRMetadata = nil;
    }
#endif
    _scaler = nil;
}

- (id<MTLTexture>)texture:(CVPixelBufferRef)frame plane:(size_t)plane format:(MTLPixelFormat)format holder:(CVMetalTextureRef*)holder
{
    size_t width = CVPixelBufferGetWidthOfPlane(frame, plane);
    size_t height = CVPixelBufferGetHeightOfPlane(frame, plane);
    if (CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _textureCache, frame, NULL,
                                                  format, width, height, plane, holder) != kCVReturnSuccess) {
        return nil;
    }
    return CVMetalTextureGetTexture(*holder);
}

- (BOOL)prepareScalerFrom:(id<MTLTexture>)luma to:(CGSize)drawableSize
{
#if !HAS_METALFX
    return NO;
#else
    if (!_upscalingRequested || ![MTLFXSpatialScalerDescriptor supportsDevice:_device]) {
        return NO;
    }
    NSUInteger inWidth = luma.width, inHeight = luma.height;
    NSUInteger outWidth = drawableSize.width, outHeight = drawableSize.height;
    if (outWidth <= inWidth || outHeight <= inHeight) {
        return NO;
    }

    id<MTLFXSpatialScaler> scaler = _scaler;
    if (scaler != nil && scaler.inputWidth == inWidth && scaler.inputHeight == inHeight &&
        scaler.outputWidth == outWidth && scaler.outputHeight == outHeight && scaler.colorTextureFormat == _layer.pixelFormat) {
        return YES;
    }

    MTLFXSpatialScalerDescriptor* desc = [[MTLFXSpatialScalerDescriptor alloc] init];
    desc.inputWidth = inWidth;
    desc.inputHeight = inHeight;
    desc.outputWidth = outWidth;
    desc.outputHeight = outHeight;
    desc.colorTextureFormat = _layer.pixelFormat;
    desc.outputTextureFormat = _layer.pixelFormat;
    desc.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
    scaler = [desc newSpatialScalerWithDevice:_device];
    if (scaler == nil) {
        _scaler = nil;
        return NO;
    }

    MTLTextureDescriptor* input = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:_layer.pixelFormat width:inWidth height:inHeight mipmapped:NO];
    input.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    input.storageMode = MTLStorageModePrivate;
    MTLTextureDescriptor* output = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:_layer.pixelFormat width:outWidth height:outHeight mipmapped:NO];
    output.usage = scaler.outputTextureUsage;
    output.storageMode = MTLStorageModePrivate;
    _scalerInput = [_device newTextureWithDescriptor:input];
    _scalerOutput = [_device newTextureWithDescriptor:output];
    _scaler = scaler;
    Log(LOG_I, @"MetalFX upscaling %lux%lu to %lux%lu", (unsigned long)inWidth, (unsigned long)inHeight, (unsigned long)outWidth, (unsigned long)outHeight);
    return YES;
#endif
}

- (void)metalDisplayLink:(CAMetalDisplayLink*)link needsUpdate:(CAMetalDisplayLinkUpdate*)update
{
    os_unfair_lock_lock(&_mailboxLock);
    CVPixelBufferRef frame = _pendingFrame;
    _pendingFrame = NULL;
    os_unfair_lock_unlock(&_mailboxLock);
    if (frame == NULL) {
        // Nothing new, so the screen keeps the last frame
        return;
    }

    [self configureLayerForFrame:frame];

    id<CAMetalDrawable> drawable = update.drawable;
    if (drawable.texture.pixelFormat != _layer.pixelFormat) {
        // The drawable predates a switch between SDR and HDR
        CVPixelBufferRelease(frame);
        return;
    }

    id<MTLCommandBuffer> commandBuffer = [_queue commandBuffer];
    CGSize drawableSize = CGSizeMake(drawable.texture.width, drawable.texture.height);
    CVPixelBufferRef superResolved = [self superResolveFrame:frame commandBuffer:commandBuffer drawableSize:drawableSize];
    if (superResolved != NULL) {
        // Draw the bigger frame, and keep the original alive until the GPU is done
        CVPixelBufferRef original = frame;
        [commandBuffer addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
            CVPixelBufferRelease(original);
        }];
        frame = superResolved;
    }

    BOOL tenBit = isTenBit(CVPixelBufferGetPixelFormatType(frame));
    CVMetalTextureRef lumaHolder = NULL, chromaHolder = NULL;
    id<MTLTexture> luma = [self texture:frame plane:0 format:tenBit ? MTLPixelFormatR16Unorm : MTLPixelFormatR8Unorm holder:&lumaHolder];
    id<MTLTexture> chroma = [self texture:frame plane:1 format:tenBit ? MTLPixelFormatRG16Unorm : MTLPixelFormatRG8Unorm holder:&chromaHolder];
    if (luma == nil || chroma == nil) {
        if (lumaHolder) CFRelease(lumaHolder);
        if (chromaHolder) CFRelease(chromaHolder);
        CVPixelBufferRelease(frame);
        // Still commit, so any super resolution work and its cleanup run
        [commandBuffer commit];
        return;
    }

    CscParams csc = cscParamsForFrame(frame);
    BOOL upscale = [self prepareScalerFrom:luma to:drawableSize];

    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = upscale ? _scalerInput : drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [commandBuffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:_pipelines[_hdrConfigured ? 1 : 0]];
    [encoder setFragmentTexture:luma atIndex:0];
    [encoder setFragmentTexture:chroma atIndex:1];
    [encoder setFragmentBytes:&csc length:sizeof(csc) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];

#if HAS_METALFX
    if (upscale) {
        id<MTLFXSpatialScaler> scaler = _scaler;
        scaler.colorTexture = _scalerInput;
        scaler.outputTexture = _scalerOutput;
        [scaler encodeToCommandBuffer:commandBuffer];
        id<MTLBlitCommandEncoder> blit = [commandBuffer blitCommandEncoder];
        [blit copyFromTexture:_scalerOutput toTexture:drawable.texture];
        [blit endEncoding];
    }
#endif

    [commandBuffer presentDrawable:drawable];
    [commandBuffer addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
        // Keep the decoded frame alive until the GPU is done with it
        CFRelease(lumaHolder);
        CFRelease(chromaHolder);
        CVPixelBufferRelease(frame);
    }];
    [commandBuffer commit];

    if (_layer.hidden) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_layer.hidden = NO;
        });
    }
}

@end
