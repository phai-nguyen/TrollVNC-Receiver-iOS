// SPDX-License-Identifier: GPL-2.0-only
#import "H264DecoderProbe.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <VideoToolbox/VideoToolbox.h>
#import <CoreImage/CoreImage.h>
#include <time.h>
#include <sys/resource.h>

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

void TVRunH264DecoderProbe(void (^log)(NSString *), void (^completion)(BOOL,NSString *,UIImage *)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        @autoreleasepool {
            void (^say)(NSString *)=^(NSString *line){ if(log) log([@"V0.1.3 H264 " stringByAppendingString:line]); };
            BOOL hw=VTIsHardwareDecodeSupported(kCMVideoCodecType_H264);
            say([NSString stringWithFormat:@"BEGIN hardwareSupported=%d hardwareActive=unknown offline=1",hw]);
            NSURL *url=[NSBundle.mainBundle URLForResource:@"h264-probe" withExtension:@"mp4"];
            NSError *error=nil;
            AVURLAsset *asset=url?[AVURLAsset URLAssetWithURL:url options:nil]:nil;
            AVAssetTrack *track=[[asset tracksWithMediaType:AVMediaTypeVideo] firstObject];
            AVAssetReader *reader=track?[[AVAssetReader alloc]initWithAsset:asset error:&error]:nil;
            AVAssetReaderTrackOutput *source=track?[[AVAssetReaderTrackOutput alloc]initWithTrack:track outputSettings:nil]:nil;
            source.alwaysCopiesSampleData=NO;
            VTDecompressionSessionRef session=NULL;
            ProbeOutput out={0};
            unsigned submitted=0,success=0;
            BOOL sps=NO,pps=NO,dimensionsOK=YES,failed=NO;
            double sumMs=0,maxMs=0,elapsed=0,cpuPct=-1;
            NSString *reason=@"complete";
            if(!url||!reader||!source||![reader canAddOutput:source]) {
                failed=YES;reason=@"fixture/reader";
                say([NSString stringWithFormat:@"reader error=%@",error.localizedDescription?:@"missing fixture/track"]);
            } else {
                [reader addOutput:source];
                if(![reader startReading]) {failed=YES;reason=@"reader-start";}
            }
            uint64_t wall=nowNs();double cpuStart=cpuSeconds();
            while(!failed && submitted<120) {
                @autoreleasepool {
                    CMSampleBufferRef sample=[source copyNextSampleBuffer];
                    if(!sample)break;
                    if(!session) {
                        CMFormatDescriptionRef fmt=CMSampleBufferGetFormatDescription(sample);
                        if(!fmt||CMFormatDescriptionGetMediaSubType(fmt)!=kCMVideoCodecType_H264) {
                            failed=YES;reason=@"not-avc";CFRelease(sample);break;
                        }
                        size_t count=0;int nal=0;
                        OSStatus fs=CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt,0,NULL,NULL,&count,&nal);
                        if(fs==noErr)for(size_t i=0;i<count&&i<32;i++){
                            const uint8_t *param=NULL;size_t len=0;
                            if(CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt,i,&param,&len,NULL,NULL)==noErr&&param&&len){
                                if((param[0]&31)==7)sps=YES;if((param[0]&31)==8)pps=YES;
                            }
                        }
                        CMVideoDimensions size=CMVideoFormatDescriptionGetDimensions(fmt);
                        say([NSString stringWithFormat:@"format status=%d size=%dx%d sps=%d pps=%d nalHeaderLength=%d",(int)fs,size.width,size.height,sps,pps,nal]);
                        NSDictionary *attrs=@{(__bridge NSString*)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                            (__bridge NSString*)kCVPixelBufferIOSurfacePropertiesKey:@{}};
                        VTDecompressionOutputCallbackRecord cb={decoded,&out};
                        OSStatus st=VTDecompressionSessionCreate(kCFAllocatorDefault,fmt,NULL,(__bridge CFDictionaryRef)attrs,&cb,&session);
                        say([NSString stringWithFormat:@"create status=%d",(int)st]);
                        if(st!=noErr||!session){failed=YES;reason=@"decoder-create";CFRelease(sample);break;}
                        OSStatus rt=VTSessionSetProperty(session,kVTDecompressionPropertyKey_RealTime,kCFBooleanTrue);
                        say([NSString stringWithFormat:@"realtime status=%d",(int)rt]);
                    }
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
            if(reader.status==AVAssetReaderStatusFailed){failed=YES;reason=@"reader-failed";say([NSString stringWithFormat:@"reader error=%@",reader.error.localizedDescription?:@"unknown"]);}
            if(session){VTDecompressionSessionInvalidate(session);CFRelease(session);}
            elapsed=(nowNs()-wall)/1e9;double cpuEnd=cpuSeconds();
            if(elapsed>0&&cpuStart>=0&&cpuEnd>=cpuStart)cpuPct=100*(cpuEnd-cpuStart)/elapsed;
            [reader cancelReading];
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
