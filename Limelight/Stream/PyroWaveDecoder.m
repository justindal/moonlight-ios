//
//  PyroWaveDecoder.m
//  Moonlight
//

#import "PyroWaveDecoder.h"
#import "MetalVideoPresenter.h"

@import CoreVideo;
#include <stdatomic.h>
#include <mach/mach_time.h>
#include "pyrowave_metal.h"

// Frames on the GPU at once. Past this the GPU can't keep up, so newer frames are dropped.
static const int kMaxFramesInFlight = 3;

// PyroWave writes Cb and Cr as separate planes, and the presenter reads them interleaved
static NSString* const kInterleaveSource = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"kernel void interleaveChroma(texture2d<float, access::read> cb [[texture(0)]],\n"
"                             texture2d<float, access::read> cr [[texture(1)]],\n"
"                             texture2d<float, access::write> out [[texture(2)]],\n"
"                             uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;\n"
"    out.write(float4(cb.read(gid).r, cr.read(gid).r, 0, 1), gid);\n"
"}\n";

static uint32_t readWord(const uint8_t* p)
{
    uint32_t word;
    memcpy(&word, p, sizeof(word));
    return CFSwapInt32LittleToHost(word);
}

// Record framing: a sequence header, then block records in any order, with padding
// records anywhere between them. The decoder parses everything but the padding.
static BOOL pushRecords(pyrowave_decoder decoder, const uint8_t* data, size_t length)
{
    size_t offset = 0, runStart = 0;
    BOOL sawSequenceHeader = NO;
    while (offset < length) {
        if (length - offset < 8) {
            return NO;
        }
        uint32_t word = readWord(data + offset);
        if (word == 0xFFFFFFFF) {
            size_t size = 8 + 4 * (size_t)readWord(data + offset + 4);
            if (size > length - offset) {
                return NO;
            }
            if (offset > runStart && pyrowave_decoder_push_packet(decoder, data + runStart, offset - runStart) != PYROWAVE_SUCCESS) {
                return NO;
            }
            offset += size;
            runStart = offset;
        }
        else if (word & 0x80000000) {
            // Only one sequence header, before any block
            if (sawSequenceHeader) {
                return NO;
            }
            sawSequenceHeader = YES;
            offset += 8;
        }
        else {
            size_t words = (word >> 16) & 0xFFF;
            if (!sawSequenceHeader || words < 2 || 4 * words > length - offset) {
                return NO;
            }
            offset += 4 * words;
        }
    }
    if (offset > runStart && pyrowave_decoder_push_packet(decoder, data + runStart, offset - runStart) != PYROWAVE_SUCCESS) {
        return NO;
    }
    return sawSequenceHeader;
}

static void logMessage(void* userdata, const char* message)
{
    Log(LOG_W, @"PyroWave: %s", message);
}

@implementation PyroWaveDecoder {
    MetalVideoPresenter* _presenter;
    id<MTLCommandQueue> _queue;
    id<MTLComputePipelineState> _interleave;
    pyrowave_device _device;
    pyrowave_decoder _decoder;
    int _width, _height;
    BOOL _chroma444;
    id<MTLTexture> _cb, _cr;
    CVPixelBufferPoolRef _pool;
    CVMetalTextureCacheRef _textureCache;
    _Atomic int _inFlight;
    id<MTLCommandBuffer> _lastCommandBuffer;
    int _badFrames;
}

+ (BOOL)isSupported
{
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    return device != nil && pyrowave_device_is_supported((__bridge void*)device);
}

- (nullable instancetype)initWithPresenter:(MetalVideoPresenter*)presenter width:(int)width height:(int)height chroma444:(BOOL)chroma444
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _presenter = presenter;
    _width = width;
    _height = height;
    _chroma444 = chroma444;

    id<MTLDevice> mtl = presenter.device;
    if (!pyrowave_device_is_supported((__bridge void*)mtl)) {
        Log(LOG_E, @"This GPU can't decode PyroWave");
        return nil;
    }

    pyrowave_device_create_info deviceInfo = {
        .mtl_device = (__bridge void*)mtl,
        .message_callback = logMessage,
    };
    pyrowave_result result = pyrowave_device_create(&deviceInfo, &_device);
    if (result != PYROWAVE_SUCCESS) {
        Log(LOG_E, @"PyroWave device setup failed: %s", pyrowave_result_to_string(result));
        return nil;
    }

    pyrowave_decoder_create_info decoderInfo = {
        .device = _device,
        .width = width,
        .height = height,
        .chroma = chroma444 ? PYROWAVE_CHROMA_SUBSAMPLING_444 : PYROWAVE_CHROMA_SUBSAMPLING_420,
    };
    result = pyrowave_decoder_create(&decoderInfo, &_decoder);
    if (result != PYROWAVE_SUCCESS) {
        Log(LOG_E, @"PyroWave decoder setup failed: %s", pyrowave_result_to_string(result));
        return nil;
    }

    NSError* error;
    id<MTLLibrary> library = [mtl newLibraryWithSource:kInterleaveSource options:nil error:&error];
    id<MTLFunction> function = [library newFunctionWithName:@"interleaveChroma"];
    _interleave = function != nil ? [mtl newComputePipelineStateWithFunction:function error:&error] : nil;
    if (_interleave == nil) {
        Log(LOG_E, @"Failed to build the chroma shader: %@", error);
        return nil;
    }

    int chromaWidth = chroma444 ? width : width / 2;
    int chromaHeight = chroma444 ? height : height / 2;
    MTLTextureDescriptor* plane = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                                     width:chromaWidth
                                                                                    height:chromaHeight
                                                                                 mipmapped:NO];
    plane.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    plane.storageMode = MTLStorageModePrivate;
    _cb = [mtl newTextureWithDescriptor:plane];
    _cr = [mtl newTextureWithDescriptor:plane];

    // The host uses BT.601 limited range unless asked otherwise, as for the other codecs
    NSDictionary* attributes = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(chroma444 ? kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
        (id)kCVPixelBufferWidthKey: @(width),
        (id)kCVPixelBufferHeightKey: @(height),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        (id)kCVPixelBufferMetalCompatibilityKey: @YES,
    };
    if (_cb == nil || _cr == nil ||
        CVPixelBufferPoolCreate(kCFAllocatorDefault, NULL, (__bridge CFDictionaryRef)attributes, &_pool) != kCVReturnSuccess ||
        CVMetalTextureCacheCreate(kCFAllocatorDefault, NULL, mtl, NULL, &_textureCache) != kCVReturnSuccess) {
        return nil;
    }

    _queue = [mtl newCommandQueue];
    Log(LOG_I, @"PyroWave decoder ready for %dx%d %@", width, height, chroma444 ? @"4:4:4" : @"4:2:0");
    return self;
}

- (void)dealloc
{
    // The decoder's buffers must stay alive until the GPU is done with them
    [_lastCommandBuffer waitUntilCompleted];
    if (_decoder != NULL) {
        pyrowave_decoder_destroy(_decoder);
    }
    if (_device != NULL) {
        pyrowave_device_destroy(_device);
    }
    if (_pool != NULL) {
        CVPixelBufferPoolRelease(_pool);
    }
    if (_textureCache != NULL) {
        CFRelease(_textureCache);
    }
}

- (id<MTLTexture>)writableTexture:(CVPixelBufferRef)buffer plane:(size_t)plane format:(MTLPixelFormat)format holder:(CVMetalTextureRef*)holder
{
    NSDictionary* attributes = @{ (id)kCVMetalTextureUsage: @(MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite) };
    if (CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _textureCache, buffer, (__bridge CFDictionaryRef)attributes, format,
                                                  CVPixelBufferGetWidthOfPlane(buffer, plane), CVPixelBufferGetHeightOfPlane(buffer, plane),
                                                  plane, holder) != kCVReturnSuccess) {
        return nil;
    }
    return CVMetalTextureGetTexture(*holder);
}

- (void)dropBadFrame:(NSString*)reason
{
    // Every frame stands alone, so the next one decodes as usual
    if (_badFrames++ % 120 == 0) {
        Log(LOG_W, @"Dropped a PyroWave frame: %@ (%d so far)", reason, _badFrames);
    }
}

- (BOOL)decodeFrame:(const uint8_t*)data length:(size_t)length
{
    // Clearing first keeps the 3-bit sequence counter from rejecting frames after drops
    pyrowave_decoder_clear(_decoder);
    if (!pushRecords(_decoder, data, length)) {
        [self dropBadFrame:@"malformed records"];
        return NO;
    }
    if (!pyrowave_decoder_decode_is_ready(_decoder, false)) {
        [self dropBadFrame:@"incomplete"];
        return NO;
    }
    if (atomic_load(&_inFlight) >= kMaxFramesInFlight) {
        [self dropBadFrame:@"GPU is behind"];
        return NO;
    }

    CVPixelBufferRef buffer = NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pool, &buffer) != kCVReturnSuccess) {
        [self dropBadFrame:@"no output buffer"];
        return NO;
    }
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4, kCVAttachmentMode_ShouldPropagate);

    CVMetalTextureRef lumaHolder = NULL, chromaHolder = NULL;
    id<MTLTexture> luma = [self writableTexture:buffer plane:0 format:MTLPixelFormatR8Unorm holder:&lumaHolder];
    id<MTLTexture> chroma = [self writableTexture:buffer plane:1 format:MTLPixelFormatRG8Unorm holder:&chromaHolder];
    if (luma == nil || chroma == nil) {
        if (lumaHolder != NULL) CFRelease(lumaHolder);
        if (chromaHolder != NULL) CFRelease(chromaHolder);
        CVPixelBufferRelease(buffer);
        [self dropBadFrame:@"no output texture"];
        return NO;
    }

    id<MTLCommandBuffer> commandBuffer = [_queue commandBuffer];
    // Luma goes straight into the output, and chroma through the interleave pass
    pyrowave_gpu_buffers planes = { .planes = { (__bridge void*)luma, (__bridge void*)_cb, (__bridge void*)_cr } };
    pyrowave_result result = pyrowave_decoder_decode_gpu_buffer(_decoder, (__bridge void*)commandBuffer, &planes);
    if (result != PYROWAVE_SUCCESS) {
        CFRelease(lumaHolder);
        CFRelease(chromaHolder);
        CVPixelBufferRelease(buffer);
        [self dropBadFrame:@(pyrowave_result_to_string(result))];
        return NO;
    }

    id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
    [encoder setComputePipelineState:_interleave];
    [encoder setTexture:_cb atIndex:0];
    [encoder setTexture:_cr atIndex:1];
    [encoder setTexture:chroma atIndex:2];
    MTLSize group = MTLSizeMake(16, 16, 1);
    MTLSize groups = MTLSizeMake((chroma.width + 15) / 16, (chroma.height + 15) / 16, 1);
    [encoder dispatchThreadgroups:groups threadsPerThreadgroup:group];
    [encoder endEncoding];

    atomic_fetch_add(&_inFlight, 1);
    uint64_t start = mach_absolute_time();
    MetalVideoPresenter* presenter = _presenter;
    __weak typeof(self) weakSelf = self;
    [commandBuffer addCompletedHandler:^(id<MTLCommandBuffer> finished) {
        if (finished.status == MTLCommandBufferStatusCompleted) {
            [presenter showFrame:buffer decodeTicks:mach_absolute_time() - start];
        }
        CFRelease(lumaHolder);
        CFRelease(chromaHolder);
        CVPixelBufferRelease(buffer);
        typeof(self) strongSelf = weakSelf;
        if (strongSelf != nil) {
            atomic_fetch_sub(&strongSelf->_inFlight, 1);
        }
    }];
    [commandBuffer commit];
    _lastCommandBuffer = commandBuffer;
    return YES;
}

@end
