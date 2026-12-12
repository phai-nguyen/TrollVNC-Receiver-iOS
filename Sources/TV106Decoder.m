// SPDX-License-Identifier: GPL-2.0-or-later
#import "TV106Decoder.h"
#import "TV101OpenH264.h"
#import <VideoToolbox/VideoToolbox.h>
#import <CoreMedia/CMSync.h>
#include <arpa/inet.h>
#include <string.h>

typedef struct {
    const uint8_t *bytes;
    size_t length;
} TV106NAL;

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
                       width:(int)width height:(int)height timing:(TV106DecodeTiming *)timing {
    CMClockRef clock = CMClockGetHostTimeClock();
    CMTime begin = CMClockGetTime(clock);
    if (flags & 3) [self reset];
    if (!annexB.length || annexB.length > TV101_MAX_AU) return NULL;
    const uint8_t *sets[2] = {NULL, NULL};
    size_t sizes[2] = {0, 0};
    enum { MaxNALUnits = 256 };
    TV106NAL slices[MaxNALUnits];
    size_t offset = 0, length, avccLength = 0;
    unsigned sliceCount = 0;
    const uint8_t *nal;
    BOOL haveSlice = NO, idr = NO;
    unsigned units = 0;
    while (offset < annexB.length) {
        if (++units > MaxNALUnits || tv101ReadNAL(annexB.bytes, annexB.length, &offset, &nal, &length) != 1)
            return NULL;
        unsigned type = nal[0] & 31;
        if (type == 7 || type == 8) {
            if (length > 65536) return NULL;
            sets[type - 7] = nal;
            sizes[type - 7] = length;
        } else if (type == 1 || type == 5 || type == 6 || type == 9) {
            if (avccLength + sizeof(uint32_t) + length > TV101_MAX_AU) return NULL;
            slices[sliceCount++] = (TV106NAL){nal, length};
            avccLength += sizeof(uint32_t) + length;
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
    OSStatus code = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, avccLength,
        kCFAllocatorDefault, NULL, 0, avccLength, kCMBlockBufferAssureMemoryNowFlag, &block);
    char *target = NULL;
    size_t span = 0;
    if (code == noErr) code = CMBlockBufferGetDataPointer(block, 0, &span, NULL, &target);
    if (code != noErr || !target || span < avccLength) {
        if (block) CFRelease(block);
        return NULL;
    }
    // VideoToolbox consumes AVCC, so assemble it directly in the sample's owned buffer.
    for (unsigned i = 0; i < sliceCount; i++) {
        uint32_t size = htonl((uint32_t)slices[i].length);
        memcpy(target, &size, sizeof(size));
        target += sizeof(size);
        memcpy(target, slices[i].bytes, slices[i].length);
        target += slices[i].length;
    }
    CMSampleTimingInfo sampleTiming = {kCMTimeInvalid, begin, kCMTimeInvalid};
    code = CMSampleBufferCreateReady(kCFAllocatorDefault, block, _format, 1, 1,
        &sampleTiming, 1, &avccLength, &sample);
    const CMTime ready = CMClockGetTime(clock);
    timing->prepareMs = CMTimeGetSeconds(CMTimeSubtract(ready, begin)) * 1000.0;
    if (code == noErr) {
        VTDecodeInfoFlags info = 0;
        // With both async and temporal-processing flags clear, the callback completes inline.
        code = VTDecompressionSessionDecodeFrame(_session, sample, 0, &output, &info);
        timing->decodeMs = CMTimeGetSeconds(CMTimeSubtract(CMClockGetTime(clock), ready)) * 1000.0;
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
