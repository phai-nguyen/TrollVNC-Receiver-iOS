// SPDX-License-Identifier: GPL-2.0-only
#import "H264DecoderProbe.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <VideoToolbox/VideoToolbox.h>
#import <CoreImage/CoreImage.h>
#include <time.h>
#include <sys/resource.h>
#include <string.h>

typedef struct {
    CVPixelBufferRef last;
    OSStatus status;
    unsigned callbacks, images;
    uint64_t endNs;
    size_t width,height;
    OSType pixelFormat;
} ProbeOutput;

static uint64_t nowNs(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static double cpuSeconds(void) {
    struct rusage u = {0};
    if (getrusage(RUSAGE_SELF,&u)!=0) return -1;
    return u.ru_utime.tv_sec+u.ru_utime.tv_usec/1e6+u.ru_stime.tv_sec+u.ru_stime.tv_usec/1e6;
}
static void decoded(void *ref, void *frameRef, OSStatus status, VTDecodeInfoFlags flags,
                    CVImageBufferRef image, CMTime pts, CMTime duration) {
    ProbeOutput *out=ref;
    out->callbacks++;out->status=status;out->endNs=nowNs();
    if(status!=noErr || !image || (flags & kVTDecodeInfo_FrameDropped)) return;
    out->images++;
    out->width=CVPixelBufferGetWidth(image);out->height=CVPixelBufferGetHeight(image);
    out->pixelFormat=CVPixelBufferGetPixelFormatType(image);
    if(out->last) CVPixelBufferRelease(out->last);
    out->last=CVPixelBufferRetain(image);
}

// Diagnostic only: do not feed AVAssetReader samples into the decoder.
static void inspectMP4(void (^say)(NSString *)) {
    NSURL *url=[NSBundle.mainBundle URLForResource:@"h264-probe" withExtension:@"mp4"];
    if(!url){say(@"mp4 diagnostic missing");return;}
    AVURLAsset *asset=[AVURLAsset URLAssetWithURL:url options:nil];
    AVAssetTrack *track=[[asset tracksWithMediaType:AVMediaTypeVideo] firstObject];
    if(!track){say(@"mp4 diagnostic no video track");return;}
    for(id item in track.formatDescriptions){
        CMFormatDescriptionRef fmt=(__bridge CMFormatDescriptionRef)item;
        say([NSString stringWithFormat:@"mp4 track media=0x%08x subtype=0x%08x",(unsigned)CMFormatDescriptionGetMediaType(fmt),(unsigned)CMFormatDescriptionGetMediaSubType(fmt)]);
    }
    NSError *error=nil;
    AVAssetReader *reader=[[AVAssetReader alloc]initWithAsset:asset error:&error];
    AVAssetReaderTrackOutput *src=[[AVAssetReaderTrackOutput alloc]initWithTrack:track outputSettings:nil];
    if(!reader||![reader canAddOutput:src]){say([NSString stringWithFormat:@"mp4 diagnostic reader error=%@",error.localizedDescription?:@"cannot add output"]);return;}
    [reader addOutput:src];
    if(![reader startReading]){say([NSString stringWithFormat:@"mp4 start error=%@",reader.error.localizedDescription?:@"unknown"]);return;}
    for(unsigned i=0;i<8;i++){
        CMSampleBufferRef sample=[src copyNextSampleBuffer];
        if(!sample)break;
        CMFormatDescriptionRef fmt=CMSampleBufferGetFormatDescription(sample);
        CMBlockBufferRef block=CMSampleBufferGetDataBuffer(sample);
        size_t bytes=block?CMBlockBufferGetDataLength(block):0;
        CMItemCount n=CMSampleBufferGetNumSamples(sample);
        say([NSString stringWithFormat:@"mp4 sample=%u media=0x%08x subtype=0x%08x samples=%ld bytes=%zu image=%d marker=%d",i,(unsigned)(fmt?CMFormatDescriptionGetMediaType(fmt):0),(unsigned)(fmt?CMFormatDescriptionGetMediaSubType(fmt):0),(long)n,bytes,CMSampleBufferGetImageBuffer(sample)!=NULL,(int)(n==0||bytes==0)]);
        CFRelease(sample);
        if(n>0&&bytes>0)break;
    }
    [reader cancelReading];
}
// TVP1 is a private, local, CI-generated fixture format; not a network protocol.
static BOOL readU32(NSData *d, NSUInteger *pos, uint32_t *v) {
    if(*pos>d.length || d.length-*pos<4)return NO;
    const uint8_t *p=(const uint8_t *)d.bytes+*pos;
    *v=((uint32_t)p[0]<<24)|((uint32_t)p[1]<<16)|((uint32_t)p[2]<<8)|p[3];
    *pos+=4;return YES;
}
static NSData *readField(NSData *d, NSUInteger *pos, uint32_t limit) {
    uint32_t n=0;
    if(!readU32(d,pos,&n)||!n||n>limit||*pos>d.length||n>d.length-*pos)return nil;
    NSData *v=[d subdataWithRange:NSMakeRange(*pos,n)];*pos+=n;return v;
}
static BOOL validAU(NSData *au, BOOL *idr) {
    NSUInteger pos=0;BOOL vcl=NO;*idr=NO;
    while(pos<au.length){
        uint32_t n=0;
        if(!readU32(au,&pos,&n)||!n||n>au.length-pos)return NO;
        unsigned t=((const uint8_t *)au.bytes)[pos]&31;
        if(t==1||t==5)vcl=YES;
        if(t==5)*idr=YES;
        pos+=n;
    }
    return vcl;
}
static OSStatus makeSample(NSData *au, CMVideoFormatDescriptionRef fmt, unsigned i, BOOL idr, CMSampleBufferRef *sample) {
    CMBlockBufferRef block=NULL;
    OSStatus st=CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault,NULL,au.length,kCFAllocatorDefault,NULL,0,au.length,0,&block);
    if(st==noErr) st=CMBlockBufferReplaceDataBytes(au.bytes,block,0,au.length);
    if(st==noErr){
        CMSampleTimingInfo time={CMTimeMake(1,30),CMTimeMake(i,30),CMTimeMake(i,30)};
        size_t n=au.length;
        st=CMSampleBufferCreateReady(kCFAllocatorDefault,block,fmt,1,1,&time,1,&n,sample);
    }
    if(block)CFRelease(block);
    if(st==noErr&&!idr){
        CFArrayRef a=CMSampleBufferGetSampleAttachmentsArray(*sample,true);
        if(a&&CFArrayGetCount(a))CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(a,0),kCMSampleAttachmentKey_NotSync,kCFBooleanTrue);
    }
    return st;
}

void TVRunH264DecoderProbe(void (^log)(NSString *), void (^completion)(BOOL,NSString *,UIImage *)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        @autoreleasepool {
            void (^say)(NSString *)=^(NSString *line){ if(log) log([@"V0.1.4 H264 " stringByAppendingString:line]); };
            BOOL hw=VTIsHardwareDecodeSupported(kCMVideoCodecType_H264);
            say([NSString stringWithFormat:@"BEGIN hardwareSupported=%d hardwareActive=unknown offline=1 source=direct-avc",hw]);
            inspectMP4(say);
            NSURL *url=[NSBundle.mainBundle URLForResource:@"h264-probe" withExtension:@"avcpack"];
            NSData *data=url?[NSData dataWithContentsOfURL:url]:nil;
            NSUInteger pos=4;
            uint32_t frameCount=0;
            NSData *spsData=nil,*ppsData=nil;
            NSMutableArray<NSData *> *frames=[NSMutableArray array];
            BOOL fixtureOK=data.length>=4 && data.length<=16*1024*1024 && memcmp(data.bytes,"TVP1",4)==0;
            if(fixtureOK){
                spsData=readField(data,&pos,65536);ppsData=readField(data,&pos,65536);
                fixtureOK=spsData&&ppsData&&readU32(data,&pos,&frameCount)&&frameCount==120;
            }
            if(fixtureOK)for(unsigned i=0;i<frameCount;i++){
                NSData *au=readField(data,&pos,2*1024*1024);
                BOOL idr=NO;
                if(!au||!validAU(au,&idr)||(i==0&&!idr)){fixtureOK=NO;break;}
                [frames addObject:au];
            }
            fixtureOK=fixtureOK&&pos==data.length&&frames.count==120;
            BOOL sps=spsData.length&&(((const uint8_t *)spsData.bytes)[0]&31)==7;
            BOOL pps=ppsData.length&&(((const uint8_t *)ppsData.bytes)[0]&31)==8;
            VTDecompressionSessionRef session=NULL;
            CMVideoFormatDescriptionRef fmt=NULL;
            ProbeOutput out={0};
            unsigned submitted=0,success=0;
            BOOL dimensionsOK=YES,failed=NO;
            double sumMs=0,maxMs=0,elapsed=0,cpuPct=-1;
            NSString *reason=@"complete";
            say([NSString stringWithFormat:@"fixture source=direct-avc bytes=%zu frames=%lu valid=%d sps=%d pps=%d nalHeaderLength=4",(size_t)data.length,(unsigned long)frames.count,fixtureOK,sps,pps]);
            if(!fixtureOK||!sps||!pps){failed=YES;reason=@"fixture-invalid";}
            if(!failed){
                const uint8_t *sets[]={spsData.bytes,ppsData.bytes};
                size_t sizes[]={spsData.length,ppsData.length};
                OSStatus fs=CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault,2,sets,sizes,4,&fmt);
                say([NSString stringWithFormat:@"format create status=%d subtype=0x%08x",(int)fs,(unsigned)(fmt?CMFormatDescriptionGetMediaSubType(fmt):0)]);
                if(fs!=noErr||!fmt){failed=YES;reason=@"format-create";}
            }
            if(!failed){
                CMVideoDimensions size=CMVideoFormatDescriptionGetDimensions(fmt);
                dimensionsOK=size.width==628&&size.height==1116;
                say([NSString stringWithFormat:@"format size=%dx%d dimensionsOK=%d",size.width,size.height,dimensionsOK]);
                if(!dimensionsOK){failed=YES;reason=@"format-dimensions";}
            }
            if(!failed){
                NSDictionary *attrs=@{(__bridge NSString*)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                    (__bridge NSString*)kCVPixelBufferIOSurfacePropertiesKey:@{}};
                VTDecompressionOutputCallbackRecord cb={decoded,&out};
                OSStatus st=VTDecompressionSessionCreate(kCFAllocatorDefault,fmt,NULL,(__bridge CFDictionaryRef)attrs,&cb,&session);
                say([NSString stringWithFormat:@"create status=%d",(int)st]);
                if(st!=noErr||!session){failed=YES;reason=@"decoder-create";}
                else {
                    OSStatus rt=VTSessionSetProperty(session,kVTDecompressionPropertyKey_RealTime,kCFBooleanTrue);
                    say([NSString stringWithFormat:@"realtime status=%d",(int)rt]);
                }
            }
            uint64_t wall=nowNs();double cpuStart=cpuSeconds();
            while(!failed && submitted<120) {
                @autoreleasepool {
                    NSData *au=frames[submitted];
                    BOOL idr=NO;
                    CMSampleBufferRef sample=NULL;
                    if(!validAU(au,&idr)){failed=YES;reason=@"invalid-au";break;}
                    OSStatus mk=makeSample(au,fmt,submitted,idr,&sample);
                    if(mk!=noErr||!sample){say([NSString stringWithFormat:@"sample create status=%d",(int)mk]);if(sample)CFRelease(sample);failed=YES;reason=@"sample-create";break;}
                    // Baseline, no B-frames. No async or temporal flags; wait before inspecting callback.
                    unsigned old=out.images;out.status=noErr;out.endNs=0;
                    uint64_t begin=nowNs();VTDecodeInfoFlags flags=0;submitted++;
                    OSStatus st=VTDecompressionSessionDecodeFrame(session,sample,0,NULL,&flags);
                    OSStatus drain=VTDecompressionSessionWaitForAsynchronousFrames(session);
                    CFRelease(sample);
                    if(st!=noErr||drain!=noErr||out.status!=noErr||out.images!=old+1){
                        say([NSString stringWithFormat:@"decode error frame=%u submit=%d wait=%d callback=%d images=%u flags=%u",submitted,(int)st,(int)drain,(int)out.status,out.images,(unsigned)flags]);
                        failed=YES;reason=@"decode-output";break;
                    }
                    success++;double ms=out.endNs>=begin?(out.endNs-begin)/1e6:0;sumMs+=ms;if(ms>maxMs)maxMs=ms;
                    dimensionsOK &= out.width==628&&out.height==1116;
                    if(success==1||success%30==0) say([NSString stringWithFormat:@"frame=%u decodeMs=%.2f size=%zux%zu pixelFormat=0x%08x",success,ms,out.width,out.height,(unsigned)out.pixelFormat]);
                }
            }
            if(session){VTDecompressionSessionInvalidate(session);CFRelease(session);}
            elapsed=(nowNs()-wall)/1e9;double cpuEnd=cpuSeconds();
            if(elapsed>0&&cpuStart>=0&&cpuEnd>=cpuStart)cpuPct=100*(cpuEnd-cpuStart)/elapsed;
            if(fmt)CFRelease(fmt);
            UIImage *preview=nil;
            if(out.last){
                CIImage *ci=[CIImage imageWithCVPixelBuffer:out.last];
                CIContext *ctx=[CIContext contextWithOptions:nil];
                CGImageRef cg=[ctx createCGImage:ci fromRect:ci.extent];
                if(cg){preview=[UIImage imageWithCGImage:cg];CGImageRelease(cg);}
                CVPixelBufferRelease(out.last);
            }
            BOOL pass=!failed&&submitted==120&&success==120&&sps&&pps&&dimensionsOK;
            if(!pass&&[reason isEqualToString:@"complete"])reason=@"incomplete/format";
            say([NSString stringWithFormat:@"SUMMARY result=%@ reason=%@ submitted=%u decoded=%u callbacks=%u sps=%d pps=%d dimensionsOK=%d elapsed=%.3fs throughputFPS=%.2f avgDecodeMs=%.2f maxDecodeMs=%.2f processCPUPercent=%.1f hardwareSupported=%d hardwareActive=unknown preview=%d",pass?@"PASS":@"FAIL",reason,submitted,success,out.callbacks,sps,pps,dimensionsOK,elapsed,elapsed>0?success/elapsed:0,success?sumMs/success:0,maxMs,cpuPct,hw,preview!=nil]);
            NSString *summary=[NSString stringWithFormat:@"%@ · %u/120 khung · %.2f ms/khung\nHỗ trợ HW: %@ · Phiên HW: chưa xác minh",pass?@"PASS":@"FAIL",success,success?sumMs/success:0,hw?@"Có":@"Không"];
            dispatch_async(dispatch_get_main_queue(),^{if(completion)completion(pass,summary,preview);});
        }
    });
}
