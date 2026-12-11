// SPDX-License-Identifier: GPL-2.0-or-later
#import "TV106Decoder.h"
#import "TV101OpenH264.h"
#import <VideoToolbox/VideoToolbox.h>
#include <arpa/inet.h>

typedef struct {
    CVPixelBufferRef pixel;
    OSStatus status;
} TV106DecodeOutput;

static void tv106Decoded(void *context, void *frame, OSStatus status, VTDecodeInfoFlags flags,
                         CVImageBufferRef image, CMTime pts, CMTime duration) {
    TV106DecodeOutput *output = frame;
    output->status = status;
    if (status == noErr && image && !(flags & kVTDecodeInfo_FrameDropped) && !output->pixel)
        output->pixel = CVPixelBufferRetain(image);
}

@implementation TV106Decoder {
    CMVideoFormatDescriptionRef _format;
    VTDecompressionSessionRef _session;
    unsigned _sequence;
    NSInteger _hardwareActive;
}

- (instancetype)init {
    if ((self = [super init])) _hardwareActive = -1;
    return self;
}

- (void)reset {
    if (_session) {
        VTDecompressionSessionInvalidate(_session);
        CFRelease(_session);
        _session = NULL;
    }
    if (_format) {
        CFRelease(_format);
        _format = NULL;
    }
    _sequence = 0;
    _hardwareActive = -1;
}

- (void)dealloc { [self reset]; }

- (BOOL)configure:(const uint8_t *const *)sets sizes:(const size_t *)sizes
            width:(int)width height:(int)height {
    if (CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault, 2, sets, sizes, 4,
            &_format) != noErr || !_format) return NO;
    CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(_format);
    if (size.width != ((width + 1) & ~1) || size.height != ((height + 1) & ~1)) return NO;
    VTDecompressionOutputCallbackRecord callback = {tv106Decoded, NULL};
    return VTDecompressionSessionCreate(kCFAllocatorDefault, _format, NULL, NULL, &callback,
                                         &_session) == noErr && _session;
}

- (CVPixelBufferRef)copyFrame:(NSData *)annexB flags:(uint32_t)flags
                       width:(int)width height:(int)height {
    if (flags & 3) [self reset];
    if (!annexB.length || annexB.length > TV101_MAX_AU) return NULL;
    const uint8_t *sets[2] = {NULL, NULL};
    size_t sizes[2] = {0, 0};
    NSMutableData *avcc = [NSMutableData dataWithCapacity:annexB.length];
    size_t offset = 0, length;
    const uint8_t *nal;
    BOOL haveSlice = NO, idr = NO;
    unsigned units = 0;
    while (offset < annexB.length) {
        if (++units > 256 || tv101ReadNAL(annexB.bytes, annexB.length, &offset, &nal, &length) != 1)
            return NULL;
        unsigned type = nal[0] & 31;
        if (type == 7 || type == 8) {
            if (length > 65536) return NULL;
            sets[type - 7] = nal;
            sizes[type - 7] = length;
        } else if (type == 1 || type == 5 || type == 6 || type == 9) {
            if (avcc.length + sizeof(uint32_t) + length > TV101_MAX_AU) return NULL;
            uint32_t n = htonl((uint32_t)length);
            [avcc appendBytes:&n length:sizeof(n)];
            [avcc appendBytes:nal length:length];
            haveSlice |= type == 1 || type == 5;
            idr |= type == 5;
        } else if (type != 12) {
            return NULL;
        }
    }
    if (!haveSlice) return NULL;
    if (!_session && (!idr || !sets[0] || !sets[1] ||
                      ![self configure:sets sizes:sizes width:width height:height])) {
        [self reset];
        return NULL;
    }

    CMBlockBufferRef block = NULL;
    CMSampleBufferRef sample = NULL;
    TV106DecodeOutput output = {NULL, -1};
    size_t n = avcc.length;
    OSStatus code = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, n, kCFAllocatorDefault,
        NULL, 0, n, kCMBlockBufferAssureMemoryNowFlag, &block);
    if (code == noErr) code = CMBlockBufferReplaceDataBytes(avcc.bytes, block, 0, n);
    CMSampleTimingInfo timing = {kCMTimeInvalid, CMTimeMake(_sequence++, 30), kCMTimeInvalid};
    if (code == noErr) code = CMSampleBufferCreateReady(kCFAllocatorDefault, block, _format, 1, 1,
        &timing, 1, &n, &sample);
    if (code == noErr) {
        VTDecodeInfoFlags info = 0;
        code = VTDecompressionSessionDecodeFrame(_session, sample, 0, &output, &info);
        if (code == noErr) code = VTDecompressionSessionWaitForAsynchronousFrames(_session);
    }
    if (sample) CFRelease(sample);
    if (block) CFRelease(block);
    if (code != noErr || output.status != noErr || !output.pixel) {
        if (output.pixel) CVPixelBufferRelease(output.pixel);
        return NULL;
    }
    if (@available(iOS 17.0, *)) {
        if (_hardwareActive < 0) {
            CFTypeRef value = NULL;
            if (VTSessionCopyProperty(_session, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                    kCFAllocatorDefault, &value) == noErr && value && CFGetTypeID(value) == CFBooleanGetTypeID())
                _hardwareActive = CFBooleanGetValue((CFBooleanRef)value) ? 1 : 0;
            if (value) CFRelease(value);
        }
    }
    return output.pixel;
}
@end
