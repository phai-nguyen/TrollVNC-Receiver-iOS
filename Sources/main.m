#include <arpa/inet.h>
#include <stdint.h>
#include <errno.h>
// SPDX-License-Identifier: GPL-2.0-or-later
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <rfb/rfbclient.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>
#import <AVFoundation/AVFoundation.h>
#import "TV106Decoder.h"
#import "TV101OpenH264.h"
#import "TV108RFBRead.h"

@class VNCSession;
static char sessionTag;
@interface VNCSession : NSObject {
@public
    uint8_t *_pixels;
    atomic_bool _cancel;
    BOOL _framePending;
    CFTimeInterval _lastFrame;
    BOOL _videoRect, _rawRect, _displayingH264;
    unsigned _videoFrames, _decodeDrops, _pointerEvents, _keyEvents;
    unsigned _submitted, _presentationDrops, _sampleDecoded, _sampleSubmitted, _sampleDrops;
    CFTimeInterval _sampleStarted, _previousDecode;
    double _longestDecodeGap;
    int64_t _longestReadMs;
    BOOL _didConnect;
    NSString *_failurePhase;
    NSString *_h264FailureReason;
    int _h264FailureError;
    uint64_t _h264FramesReceived;
}
@property(nonatomic,copy) NSString *host,*password;
@property(nonatomic) int port;
@property(nonatomic) BOOL useH264;
@property(nonatomic,strong) TV106Decoder *decoder;
@property(nonatomic,copy) BOOL (^video)(CVPixelBufferRef, int, int, BOOL);
@property(nonatomic,strong) NSMutableArray<NSArray<NSNumber *> *> *events;
@property(nonatomic,copy) void (^frame)(UIImage *, int, int);
@property(nonatomic,copy) void (^status)(NSString *, BOOL);
@property(nonatomic,copy) void (^log)(NSString *);
- (void)start;
- (void)stop;
- (void)pointerX:(int)x y:(int)y mask:(int)mask;
- (void)key:(uint32_t)key down:(BOOL)down;
@end
static VNCSession *owner(rfbClient *cl) { return (__bridge VNCSession *)rfbClientGetClientData(cl, &sessionTag); }
static char *passwordFor(rfbClient *cl) { return strdup(owner(cl).password.UTF8String ?: ""); }
static rfbBool allocFB(rfbClient *cl) {
    VNCSession *s=owner(cl);
    if (!s || cl->width<1 || cl->height<1 || cl->width>4096 || cl->height>4096) return FALSE;
    size_t count=(size_t)cl->width*cl->height*4;
    uint8_t *p=calloc(1,count); if(!p) return FALSE;
    free(s->_pixels); s->_pixels=p; cl->frameBuffer=p;
    [s.decoder reset];
    s->_videoRect = s->_rawRect = NO;
    s.log([NSString stringWithFormat:@"Framebuffer: %d × %d",cl->width,cl->height]);
    return TRUE;
}
static rfbBool h264ReadFailure(VNCSession *session, NSString *phase, NSString *reason,
                             size_t expected, TV108ReadResult read) {
    if (session) {
        session->_failurePhase = phase;
        session->_h264FailureReason = reason;
        session->_h264FailureError = read.error;
        session.log([NSString stringWithFormat:@"V10.8 RFB50 phase=%@ reason=%@ frame=%llu expected=%zu received=%zu firstMs=%lld lastMs=%lld elapsedMs=%lld errno=%d",
            phase, reason, (unsigned long long)(session->_h264FramesReceived + 1), expected, read.bytes,
            (long long)read.firstMs, (long long)read.lastMs, (long long)read.elapsedMs, read.error]);
    }
    return FALSE;
}

static NSString *h264ReadReason(TV108ReadStatus status) {
    switch (status) {
        case TV108ReadComplete: return @"complete";
        case TV108ReadInactivity: return @"timeout-idle";
        case TV108ReadDeadline: return @"timeout-total";
        case TV108ReadEOF: return @"peer-eof";
        case TV108ReadSocketError: return @"socket-error";
        case TV108ReadCancelled: return @"user-stop";
    }
    return @"unknown";
}

static void reportVideoRate(VNCSession *session) {
    CFTimeInterval now = CACurrentMediaTime();
    if (session->_previousDecode > 0)
        session->_longestDecodeGap = MAX(session->_longestDecodeGap, now - session->_previousDecode);
    session->_previousDecode = now;
    if (!session->_sampleStarted) {
        session->_sampleStarted = now;
        session.log([NSString stringWithFormat:@"V10.8 RFB50 encoding=50 hardwareActive=%ld",
            (long)session.decoder.hardwareActive]);
    } else if (now - session->_sampleStarted >= 2.0) {
        unsigned submitted, dropped;
        @synchronized (session) {
            submitted = session->_submitted;
            dropped = session->_presentationDrops;
        }
        double elapsed = now - session->_sampleStarted;
        session.log([NSString stringWithFormat:@"V10.8 RFB50 frame=%llu decodeFPS=%.1f submitFPS=%.1f renderDrops=%u longestDecodeGapMs=%.0f longestReadMs=%lld",
            (unsigned long long)session->_h264FramesReceived,
            (session->_videoFrames - session->_sampleDecoded) / elapsed,
            (submitted - session->_sampleSubmitted) / elapsed, dropped - session->_sampleDrops,
            session->_longestDecodeGap * 1000.0, (long long)session->_longestReadMs]);
        session->_sampleStarted = now;
        session->_sampleDecoded = session->_videoFrames;
        session->_sampleSubmitted = submitted;
        session->_sampleDrops = dropped;
        session->_longestDecodeGap = 0;
        session->_longestReadMs = 0;
    }
}

static rfbBool openH264Rect(rfbClient *cl, rfbFramebufferUpdateRectHeader *rect) {
    VNCSession *session = owner(cl);
    if (!session.useH264 || rect->encoding != 50 || rect->r.x || rect->r.y ||
        rect->r.w != cl->width || rect->r.h != cl->height ||
        (size_t)cl->width * cl->height > 3000000) {
        if (rect->encoding != 50) return FALSE;
        return h264ReadFailure(session, @"rectangle-invalid", @"invalid-dimensions", 0,
                               (TV108ReadResult){.firstMs = -1, .lastMs = -1});
    }
    // This extension is used by the password-authenticated TCP connection only.
    if (cl->tlsSession || cl->serverPort == -1)
        return h264ReadFailure(session, @"rectangle-header-read", @"unsupported-transport", 0,
                               (TV108ReadResult){.firstMs = -1, .lastMs = -1});

    uint8_t header[8];
    const int idleTimeoutMs = 8000, frameDeadlineMs = 15000;
    TV108ReadResult headerRead = tv108ReadExact(cl->sock, &cl->bufoutptr, &cl->buffered,
        header, sizeof(header), idleTimeoutMs, frameDeadlineMs, &session->_cancel);
    if (headerRead.status != TV108ReadComplete)
        return h264ReadFailure(session, @"rectangle-header-read", h264ReadReason(headerRead.status),
                               sizeof(header), headerRead);
    uint32_t size = tv101BE32(header), flags = tv101BE32(header + 4);
    if (size > TV101_MAX_AU)
        return h264ReadFailure(session, @"payload-length-invalid", @"size-limit", size,
                               (TV108ReadResult){.firstMs = -1, .lastMs = -1});
    session->_videoRect = YES;
    if (!size) {
        if (flags & 3) [session.decoder reset];
        return TRUE;
    }
    NSMutableData *payload = [NSMutableData dataWithLength:size];
    if (!payload)
        return h264ReadFailure(session, @"payload-read", @"allocation-failed", size,
                               (TV108ReadResult){.error = ENOMEM, .firstMs = -1, .lastMs = -1});
    TV108ReadResult read = tv108ReadExact(cl->sock, &cl->bufoutptr, &cl->buffered,
        payload.mutableBytes, size, idleTimeoutMs, frameDeadlineMs, &session->_cancel);
    if (read.status != TV108ReadComplete)
        return h264ReadFailure(session, @"payload-read", h264ReadReason(read.status), size, read);
    uint64_t frame = ++session->_h264FramesReceived;
    session->_longestReadMs = MAX(session->_longestReadMs, headerRead.elapsedMs + read.elapsedMs);
    if (frame == 1 || frame % 120 == 0) {
        session.log([NSString stringWithFormat:@"V10.8 RFB50 phase=received frame=%llu received=%zu reset=%d headerMs=%lld firstMs=%lld lastMs=%lld",
            (unsigned long long)frame, read.bytes, (flags & 3) != 0, (long long)headerRead.elapsedMs,
            (long long)read.firstMs, (long long)read.lastMs]);
    }
    CVPixelBufferRef pixel = [session.decoder copyFrame:payload flags:flags width:cl->width height:cl->height];
    if (!pixel) {
        if (++session->_decodeDrops == 1 || session->_decodeDrops % 60 == 0)
            session.log(@"V10.8 RFB50 đang chờ khung khóa sau lỗi giải mã");
        [session.decoder reset];
        return TRUE;
    }
    session->_displayingH264 = YES;
    session->_videoFrames++;
    reportVideoRate(session);
    BOOL queued = NO;
    @synchronized(session) {
        if (!session->_framePending) {
            session->_framePending = YES;
            queued = YES;
        }
    }
    if (queued) {
        int w = cl->width, h = cl->height;
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL submitted = !atomic_load(&session->_cancel) &&
                session.video(pixel, w, h, (flags & 3) != 0);
            CVPixelBufferRelease(pixel);
            @synchronized (session) {
                session->_framePending = NO;
                if (submitted) session->_submitted++;
                else session->_presentationDrops++;
            }
        });
    } else {
        CVPixelBufferRelease(pixel);
        @synchronized (session) { session->_presentationDrops++; }
    }
    return TRUE;
}

static rfbClientProtocolExtension tv106ClientExtension = {
    .handleEncoding = openH264Rect
};

static void rectUpdate(rfbClient *cl,int x,int y,int w,int h) {
    VNCSession *session = owner(cl);
    if (session->_videoRect) return;
    session->_rawRect = YES;
}
static void finishFrame(rfbClient *cl) {
    VNCSession *s=owner(cl);
    if(!s || !cl->frameBuffer || atomic_load(&s->_cancel)) return;
    if (s.useH264) {
        BOOL pixels = s->_rawRect && !s->_videoRect;
        s->_videoRect = s->_rawRect = NO;
        if (!pixels) return;
        if (s->_displayingH264) {
            s.log(@"V10.8 RFB50 fallback=image-rfb");
            s->_displayingH264 = NO;
            [s.decoder reset];
        }
    }
    CFTimeInterval now=CACurrentMediaTime();
    @synchronized(s) { if(s->_framePending || now-s->_lastFrame<1.0/30.0) return; s->_framePending=YES;s->_lastFrame=now; }
    int w=cl->width,h=cl->height;
    NSData *d=[NSData dataWithBytes:cl->frameBuffer length:(size_t)w*h*4];
    CGDataProviderRef provider=CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
    CGColorSpaceRef cs=CGColorSpaceCreateDeviceRGB();
    CGImageRef cg=CGImageCreate(w,h,8,32,(size_t)w*4,cs,kCGBitmapByteOrder32Little|kCGImageAlphaNoneSkipFirst,provider,NULL,false,kCGRenderingIntentDefault);
    UIImage *image=cg?[UIImage imageWithCGImage:cg]:nil;
    if(cg)CGImageRelease(cg);CGColorSpaceRelease(cs);CGDataProviderRelease(provider);
    dispatch_async(dispatch_get_main_queue(), ^{
        if(image&&!atomic_load(&s->_cancel))s.frame(image,w,h);
        @synchronized(s){s->_framePending=NO;}
    });
}
@implementation VNCSession
- (instancetype)init { if((self=[super init])) { atomic_init(&_cancel,false);_events=[NSMutableArray array]; } return self; }
- (void)stop { atomic_store(&_cancel,true); }
- (void)pointerX:(int)x y:(int)y mask:(int)mask {
    @synchronized(self){
        if(atomic_load(&_cancel))return;
        NSArray *last=_events.lastObject;
        // Only coalesce motion with the same mask; preserve down/up transitions.
        if(last.count==4 && [last[0] intValue]==0 && [last[3] intValue]==mask && mask==1)
            [_events removeLastObject];
        if(_events.count>=256){ [_events removeAllObjects]; [_events addObject:@[@0,@(x),@(y),@0]]; }
        [_events addObject:@[@0,@(x),@(y),@(mask)]];
    }
}
- (void)key:(uint32_t)key down:(BOOL)down {
    @synchronized(self){if(!atomic_load(&_cancel)&&_events.count<256)[_events addObject:@[@1,@(key),@(down)]];}
}
- (void)start {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        @autoreleasepool{
            if (self.useH264) {
                static dispatch_once_t once;
                dispatch_once(&once, ^{ rfbClientRegisterExtension(&tv106ClientExtension); });
                self.decoder = [TV106Decoder new];
            }
            rfbClient *cl=rfbGetClient(8,3,4);
            if(!cl){self.status(@"Không thể tạo phiên VNC",NO);return;}
            rfbClientSetClientData(cl,&sessionTag,(__bridge void *)self);
            cl->GetPassword=passwordFor;cl->MallocFrameBuffer=allocFB;cl->GotFrameBufferUpdate=rectUpdate;cl->FinishedFrameBufferUpdate=finishFrame;
            cl->canHandleNewFBSize=TRUE;cl->connectTimeout=8;cl->readTimeout=8;
            cl->format.bitsPerPixel=32;cl->format.depth=24;cl->format.bigEndian=FALSE;cl->format.trueColour=TRUE;
            cl->format.redMax=255;cl->format.greenMax=255;cl->format.blueMax=255;cl->format.redShift=16;cl->format.greenShift=8;cl->format.blueShift=0;
            cl->appData.encodingsString=self.useH264 ? "openh264 tight zrle hextile raw" : "tight zrle hextile copyrect raw";
            cl->appData.compressLevel=2;cl->appData.qualityLevel=7;
            // Require password authentication for this LAN-only baseline.
            const uint32_t auth[]={rfbVncAuth};SetClientAuthSchemes(cl,auth,1);
            free(cl->serverHost);cl->serverHost=strdup(self.host.UTF8String);cl->serverPort=self.port;
            self.log(@"Bắt đầu kết nối RFB (TCP)");
            if(!rfbInitClient(cl,NULL,NULL)){
                free(self->_pixels);self->_pixels=NULL;
                self.status(@"Không kết nối được hoặc xác thực thất bại",NO);return;
            }
            if(cl->authScheme!=rfbVncAuth){rfbClientCleanup(cl);free(self->_pixels);self->_pixels=NULL;self.status(@"Máy chủ không dùng xác thực VNC yêu cầu",NO);return;}
            self->_didConnect = YES;
            self.status(@"Đã kết nối",YES);
            BOOL ok=YES;
            while(!atomic_load(&self->_cancel)&&ok){
                @autoreleasepool {
                    NSArray *batch;
                    @synchronized(self){batch=[self.events copy];[self.events removeAllObjects];}
                    for(NSArray *e in batch){
                        if(atomic_load(&self->_cancel))break;
                        if([e[0] intValue]==0){
                            int x=MAX(0,MIN(cl->width-1,[e[1] intValue])),y=MAX(0,MIN(cl->height-1,[e[2] intValue]));
                            if(!SendPointerEvent(cl,x,y,[e[3] intValue])) {
                                self->_failurePhase = @"pointer-write";
                                ok=NO;break;
                            }
                            self->_pointerEvents++;
                        } else {
                            if(!SendKeyEvent(cl,[e[1] unsignedIntValue],[e[2] boolValue])) {
                                self->_failurePhase = @"key-write";
                                ok=NO;break;
                            }
                            self->_keyEvents++;
                        }
                    }
                    if(!ok)break;
                    errno = 0;
                    int n = self.useH264 && cl->buffered ? 1 : WaitForMessage(cl,12000);
                    if (n < 0) {
                        self->_failurePhase = @"socket-wait";
                        ok = NO;
                    } else if (n > 0) {
                        errno = 0;
                        if (!HandleRFBServerMessage(cl)) {
                            if (!self->_failurePhase) self->_failurePhase = @"rfb-message-read";
                            ok = NO;
                        }
                    }
                }
            }
            int terminalError = self->_h264FailureReason ? self->_h264FailureError : errno;
            if(ok)SendPointerEvent(cl,0,0,0);
            unsigned submitted, dropped;
            @synchronized (self) {
                submitted = self->_submitted;
                dropped = self->_presentationDrops;
                [self.events removeAllObjects];
            }
            self.log([NSString stringWithFormat:@"V10.8 RFB ended mode=%@ phase=%@ reason=%@ errno=%d received=%llu decoded=%u submitted=%u decodeDrops=%u renderDrops=%u pointer=%u key=%u",
                self.useH264 ? @"H264" : @"RFB", atomic_load(&self->_cancel) ? @"user-stop" : (self->_failurePhase ?: @"unknown"),
                self->_h264FailureReason ?: @"-", ok ? 0 : terminalError, (unsigned long long)self->_h264FramesReceived,
                self->_videoFrames, submitted, self->_decodeDrops, dropped,
                self->_pointerEvents, self->_keyEvents]);
            [self.decoder reset];
            rfbClientCleanup(cl);free(self->_pixels);self->_pixels=NULL;
            self.status(atomic_load(&self->_cancel)?@"Đã ngắt kết nối":@"Mất kết nối",NO);
        }
    });
}
@end

@interface RemoteCanvas : UIView
@property(nonatomic,strong) UIImage *image;
@property(nonatomic,strong) AVSampleBufferDisplayLayer *videoLayer;
- (BOOL)showVideoPixel:(CVPixelBufferRef)pixel reset:(BOOL)reset;
@property(nonatomic) int pixelW,pixelH;
@property(nonatomic,copy) void (^pointer)(int,int,int);
@property(nonatomic) BOOL viewOnly,active;
@property(nonatomic,weak) UITouch *primary;
@property(nonatomic) CGPoint lastPixel;
- (void)releaseTouch;
@end
static BOOL tv104ShowPixel(AVSampleBufferDisplayLayer *layer, CVPixelBufferRef pixel);

@implementation RemoteCanvas
- (CGRect)imageRect {
    if(_pixelW<=0||_pixelH<=0)return CGRectZero;
    CGFloat f=MIN(self.bounds.size.width/_pixelW,self.bounds.size.height/_pixelH);
    CGSize z=CGSizeMake(_pixelW*f,_pixelH*f);
    return CGRectMake((self.bounds.size.width-z.width)/2,(self.bounds.size.height-z.height)/2,z.width,z.height);
}
- (void)setImage:(UIImage *)image {
    _image=image;
    if (_videoLayer) {
        [_videoLayer flushAndRemoveImage];
        _videoLayer.hidden = YES;
    }
    [self setNeedsDisplay];
}
- (BOOL)showVideoPixel:(CVPixelBufferRef)pixel reset:(BOOL)reset {
    if (!_videoLayer) {
        _videoLayer = [AVSampleBufferDisplayLayer new];
        _videoLayer.hidden = YES;
        _videoLayer.videoGravity = AVLayerVideoGravityResize;
        [self.layer addSublayer:_videoLayer];
    }
    if (reset || _videoLayer.status == AVQueuedSampleBufferRenderingStatusFailed)
        [_videoLayer flushAndRemoveImage];
    if (_videoLayer.hidden || reset || _image || !CGRectEqualToRect(_videoLayer.frame, [self imageRect])) {
        _videoLayer.frame = [self imageRect];
        _videoLayer.hidden = NO;
        _image = nil;
        [self setNeedsDisplay];
    }
    return tv104ShowPixel(_videoLayer, pixel);
}
- (void)layoutSubviews {
    [super layoutSubviews];
    _videoLayer.frame = [self imageRect];
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect { [[UIColor blackColor]setFill];UIRectFill(rect);[_image drawInRect:[self imageRect]]; }
- (void)sendTouch:(UITouch *)t mask:(int)mask {
    CGRect r=[self imageRect];if(CGRectIsEmpty(r)||!_pointer)return;
    CGPoint p=[t locationInView:self];
    int x=MAX(0,MIN(_pixelW-1,(int)((p.x-r.origin.x)*_pixelW/r.size.width)));
    int y=MAX(0,MIN(_pixelH-1,(int)((p.y-r.origin.y)*_pixelH/r.size.height)));
    _lastPixel=CGPointMake(x,y);_pointer(x,y,mask);
}
- (void)touchesBegan:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e {
    if(_viewOnly||_active||(!_image&&(!_videoLayer||_videoLayer.hidden)))return;UITouch *p=t.anyObject;
    if(!CGRectContainsPoint([self imageRect],[p locationInView:self]))return;
    _primary=p;_active=YES;[self sendTouch:p mask:1];
}
- (void)touchesMoved:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e {if(_active&&[t containsObject:_primary])[self sendTouch:_primary mask:1];}
- (void)touchesEnded:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e {if(_active&&[t containsObject:_primary]){[self sendTouch:_primary mask:0];_active=NO;_primary=nil;}}
- (void)touchesCancelled:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e {[self releaseTouch];}
- (void)releaseTouch {if(_active&&_pointer)_pointer((int)_lastPixel.x,(int)_lastPixel.y,0);_active=NO;_primary=nil;}
@end

static UIColor *accent(void){return [UIColor colorWithRed:.27 green:.83 blue:.78 alpha:1];}
static UILabel *label(NSString *s,CGFloat size,BOOL bold){UILabel*l=[UILabel new];l.text=s;l.font=bold?[UIFont boldSystemFontOfSize:size]:[UIFont systemFontOfSize:size];l.textColor=UIColor.labelColor;l.numberOfLines=0;return l;}
static UIStackView *stack(NSArray *v,CGFloat space){UIStackView*s=[[UIStackView alloc]initWithArrangedSubviews:v];s.axis=UILayoutConstraintAxisVertical;s.spacing=space;s.translatesAutoresizingMaskIntoConstraints=NO;return s;}
static UIButton *button(NSString *title,id target,SEL sel){UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];UIButtonConfiguration*c=[UIButtonConfiguration filledButtonConfiguration];c.title=title;c.baseBackgroundColor=accent();c.baseForegroundColor=UIColor.blackColor;c.cornerStyle=UIButtonConfigurationCornerStyleLarge;b.configuration=c;[b.heightAnchor constraintGreaterThanOrEqualToConstant:46].active=YES;[b addTarget:target action:sel forControlEvents:UIControlEventTouchUpInside];return b;}
static UITextField *field(NSString *placeholder,NSString *value,BOOL secret){UITextField*t=[UITextField new];t.borderStyle=UITextBorderStyleRoundedRect;t.placeholder=placeholder;t.text=value;t.secureTextEntry=secret;t.autocapitalizationType=UITextAutocapitalizationTypeNone;t.autocorrectionType=UITextAutocorrectionTypeNo;t.clearButtonMode=UITextFieldViewModeWhileEditing;[t.heightAnchor constraintGreaterThanOrEqualToConstant:48].active=YES;return t;}
#import "H264DecoderProbe.h"
#import <AVFoundation/AVFoundation.h>

@interface TV104Preview : UIView
@end

@implementation TV104Preview
+ (Class)layerClass {
    return AVSampleBufferDisplayLayer.class;
}
@end

static BOOL tv104ShowPixel(AVSampleBufferDisplayLayer *layer, CVPixelBufferRef pixel) {
    if (@available(iOS 17.0, *)) {
        if (!layer.sampleBufferRenderer.readyForMoreMediaData) return NO;
    } else if (!layer.readyForMoreMediaData) {
        return NO;
    }
    CMVideoFormatDescriptionRef format = NULL;
    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixel, &format) != noErr) return NO;
    CMSampleTimingInfo timing = {kCMTimeInvalid, kCMTimeZero, kCMTimeInvalid};
    CMSampleBufferRef sample = NULL;
    OSStatus status = CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pixel, format, &timing, &sample);
    CFRelease(format);
    if (status != noErr || !sample) return NO;
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
    if (attachments && CFArrayGetCount(attachments)) {
        CFMutableDictionaryRef entry = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
        CFDictionarySetValue(entry, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
    }
    if (@available(iOS 17.0, *)) {
        [layer.sampleBufferRenderer enqueueSampleBuffer:sample];
    } else {
        [layer enqueueSampleBuffer:sample];
    }
    CFRelease(sample);
    return YES;
}
#import "TransportProbeController.h"
#import "LiveCastController.h"

@interface MainController : UITabBarController <UITextFieldDelegate, UITabBarControllerDelegate>
@property(nonatomic,strong) UITextField *hostField,*portField,*passwordField;
@property(nonatomic,strong) UILabel *connectionState,*viewerState;
@property(nonatomic,strong) RemoteCanvas *canvas;
@property(nonatomic,strong) UITextView *logs;
@property(nonatomic,strong) VNCSession *session;
@property(nonatomic,strong) UIViewController *viewer,*connection,*logVC,*settingsVC;
@property(nonatomic,strong) UIStackView *viewerBar;
@property(nonatomic,strong) NSMutableArray<NSString*> *entries;
@property(nonatomic) BOOL connected,full,viewOnly;
@property(nonatomic,strong) UIButton *connectButton,*probeButton,*rawProbeButton;
@property(nonatomic,strong) UILabel *probeState;
@property(nonatomic,strong) UIImageView *probePreview;
@property(nonatomic,strong) TV104Preview *encodedPreview;
@property(nonatomic) BOOL probeRunning;
@property(nonatomic,strong) UISegmentedControl *videoMode;
@property(nonatomic,strong) UISwitch *h264Switch;
@property(nonatomic,strong) UISwitch *reconnectSwitch;
@property(nonatomic) BOOL reconnectPending;
@property(nonatomic,strong) UIStackView *h264Row;
@property(atomic) BOOL probeCancelled;
@end
@implementation MainController
- (void)viewDidLoad{
    [super viewDidLoad];self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;self.view.tintColor=accent();self.tabBar.tintColor=accent();_entries=[NSMutableArray array];
    [self makeConnection];[self makeViewer];[self makeLogs];[self makeSettings];
    self.viewControllers=@[_connection,_viewer,_logVC,_settingsVC];
    self.delegate = self;
    [[NSNotificationCenter defaultCenter]addObserver:self selector:@selector(backgrounded) name:UIApplicationWillResignActiveNotification object:nil];
    [self addLog:@"Receiver v0.3.10 · RFB native · LAN"];
}
- (UIViewController *)page:(NSString *)title icon:(NSString *)icon{
    UIViewController*v=[UIViewController new];v.title=title;v.view.backgroundColor=UIColor.systemBackgroundColor;v.tabBarItem=[[UITabBarItem alloc]initWithTitle:title image:[UIImage systemImageNamed:icon] selectedImage:nil];return v;
}
- (void)scroll:(UIStackView*)s in:(UIViewController*)vc {
    UIScrollView *sc=[UIScrollView new];sc.translatesAutoresizingMaskIntoConstraints=NO;sc.keyboardDismissMode=UIScrollViewKeyboardDismissModeOnDrag;[vc.view addSubview:sc];[sc addSubview:s];
    UILayoutGuide*g=vc.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[sc.topAnchor constraintEqualToAnchor:g.topAnchor],[sc.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],[sc.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],[sc.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],[s.topAnchor constraintEqualToAnchor:sc.contentLayoutGuide.topAnchor constant:20],[s.bottomAnchor constraintEqualToAnchor:sc.contentLayoutGuide.bottomAnchor constant:-20],[s.leadingAnchor constraintEqualToAnchor:sc.contentLayoutGuide.leadingAnchor constant:20],[s.trailingAnchor constraintEqualToAnchor:sc.contentLayoutGuide.trailingAnchor constant:-20],[s.widthAnchor constraintEqualToAnchor:sc.frameLayoutGuide.widthAnchor constant:-40]]];
}
- (void)makeConnection{
    _connection=[self page:@"Kết nối" icon:@"link"];
    _hostField=field(@"Địa chỉ IP máy chủ",[[NSUserDefaults standardUserDefaults]stringForKey:@"host"]?:@"192.168.43.182",NO);
    _portField=field(@"5901",[[NSUserDefaults standardUserDefaults]stringForKey:@"port"]?:@"5901",NO);_portField.keyboardType=UIKeyboardTypeNumberPad;
    _passwordField=field(@"Mật khẩu VNC (tối đa 8 ký tự)",@"",YES);
    for (UITextField *input in @[_hostField, _portField, _passwordField]) {
        input.delegate = self;
        input.returnKeyType = UIReturnKeyDone;
    }
    _portField.inputAccessoryView = [self numberPadToolbar];
    _connectionState=label(@"Chưa kết nối",15,YES);_connectionState.textColor=accent();
    _connectButton=button(@"Kết nối",self,@selector(connect));
    _videoMode=[[UISegmentedControl alloc]initWithItems:@[@"RFB",@"Mẫu TCP",@"Mẫu TLS",@"Mã hóa",@"Trực tiếp"]];
    _videoMode.selectedSegmentIndex=0;
    [_videoMode addTarget:self action:@selector(videoModeChanged:) forControlEvents:UIControlEventValueChanged];
    _h264Switch = [UISwitch new];
    _reconnectSwitch = [UISwitch new];
    UIStackView *reconnect = [[UIStackView alloc] initWithArrangedSubviews:
        @[label(@"Tự kết nối lại RFB", 15, YES), _reconnectSwitch]];
    reconnect.alignment = UIStackViewAlignmentCenter;
    reconnect.distribution = UIStackViewDistributionEqualSpacing;
    _reconnectSwitch.accessibilityLabel = @"Tự kết nối lại RFB";
    _h264Row = [[UIStackView alloc] initWithArrangedSubviews:@[label(@"H.264 (thử nghiệm RFB)", 15, YES), _h264Switch]];
    _h264Row.alignment = UIStackViewAlignmentCenter;
    _h264Row.distribution = UIStackViewDistributionEqualSpacing;
    UILabel *note=label(@"Chỉ dùng trên Wi-Fi nội bộ tin cậy. RFB cổ điển không mã hóa luồng hình ảnh. Mật khẩu không được lưu trong bản thử nghiệm này.",13,NO);note.textColor=UIColor.secondaryLabelColor;
    [self scroll:stack(@[label(@"TrollVNC Receiver",30,YES),_videoMode,_h264Row,reconnect,_connectionState,label(@"Địa chỉ IP",14,YES),_hostField,label(@"Cổng TCP",14,YES),_portField,label(@"Mật khẩu",14,YES),_passwordField,_connectButton,note,label(@"v0.3.10 · Native RFB",12,NO)],13) in:_connection];
}
- (void)makeViewer{
    _viewer=[self page:@"Điều khiển" icon:@"display"];
    _canvas=[RemoteCanvas new];_canvas.backgroundColor=UIColor.blackColor;_canvas.translatesAutoresizingMaskIntoConstraints=NO;_canvas.contentMode=UIViewContentModeRedraw;_canvas.multipleTouchEnabled=NO;
    __weak typeof(self)weak=self;_canvas.pointer=^(int x,int y,int m){[weak.session pointerX:x y:y mask:m];};
    _viewerState=label(@"Chưa kết nối · Vừa màn hình",13,YES);_viewerState.textAlignment=NSTextAlignmentCenter;
    UIButton *keyboard=button(@"Bàn phím",self,@selector(showKeyboard)),*full=button(@"Toàn màn",self,@selector(toggleFull)),*stop=button(@"Ngắt",self,@selector(disconnect));
    UIStackView*actions=[[UIStackView alloc]initWithArrangedSubviews:@[keyboard,full,stop]];actions.axis=UILayoutConstraintAxisHorizontal;actions.distribution=UIStackViewDistributionFillEqually;actions.spacing=8;
    _viewerBar=stack(@[_viewerState,actions],8);
    UIView *v=_viewer.view;[v addSubview:_canvas];[v addSubview:_viewerBar];UILayoutGuide*g=v.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[_canvas.topAnchor constraintEqualToAnchor:g.topAnchor],[_canvas.leadingAnchor constraintEqualToAnchor:v.leadingAnchor],[_canvas.trailingAnchor constraintEqualToAnchor:v.trailingAnchor],[_canvas.bottomAnchor constraintEqualToAnchor:_viewerBar.topAnchor constant:-4],[_viewerBar.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:8],[_viewerBar.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-8],[_viewerBar.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-8]]];
    // Keep one compact exit button in fullscreen; no cropping or zoom.
    UIButton *exit=[UIButton buttonWithType:UIButtonTypeSystem];exit.translatesAutoresizingMaskIntoConstraints=NO;[exit setImage:[UIImage systemImageNamed:@"arrow.down.right.and.arrow.up.left"] forState:UIControlStateNormal];exit.backgroundColor=[UIColor colorWithWhite:0 alpha:.65];exit.layer.cornerRadius=20;exit.tag=901;exit.hidden=YES;[exit addTarget:self action:@selector(toggleFull) forControlEvents:UIControlEventTouchUpInside];[v addSubview:exit];[NSLayoutConstraint activateConstraints:@[[exit.topAnchor constraintEqualToAnchor:g.topAnchor constant:5],[exit.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-8],[exit.widthAnchor constraintEqualToConstant:42],[exit.heightAnchor constraintEqualToConstant:42]]];
}
- (void)makeLogs{
    _logVC=[self page:@"Nhật ký" icon:@"doc.text"];_logs=[UITextView new];_logs.editable=NO;_logs.font=[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];_logs.backgroundColor=UIColor.secondarySystemBackgroundColor;_logs.translatesAutoresizingMaskIntoConstraints=NO;
    UIStackView*s=stack(@[label(@"Nhật ký",28,YES),button(@"Xuất nhật ký TXT",self,@selector(exportLog)),_logs],10);[_logVC.view addSubview:s];UILayoutGuide*g=_logVC.view.safeAreaLayoutGuide;[NSLayoutConstraint activateConstraints:@[[s.topAnchor constraintEqualToAnchor:g.topAnchor constant:14],[s.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-10],[s.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:14],[s.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-14]]];
}
- (void)makeSettings{
    _settingsVC=[self page:@"Cài đặt" icon:@"gearshape"];UISwitch *sw=[UISwitch new];[sw addTarget:self action:@selector(viewOnlyChanged:) forControlEvents:UIControlEventValueChanged];UIStackView*row=[[UIStackView alloc]initWithArrangedSubviews:@[label(@"Chỉ xem (không điều khiển)",16,YES),sw]];row.axis=UILayoutConstraintAxisHorizontal;row.alignment=UIStackViewAlignmentCenter;row.distribution=UIStackViewDistributionEqualSpacing;
    _probeButton=button(@"Open H.264 50 · mẫu chung",self,@selector(runDecoderProbe));
    _rawProbeButton=button(@"Kiểm thử BGRA thô (offline)",self,@selector(runRawProbe));
    _probeState=label(@"Chưa kiểm thử · 120 khung mẫu",14,NO);
    _probePreview=[UIImageView new];_probePreview.contentMode=UIViewContentModeScaleAspectFit;_probePreview.backgroundColor=UIColor.blackColor;
    [_probePreview.heightAnchor constraintEqualToConstant:240].active=YES;_probePreview.hidden=YES;
    _encodedPreview=[TV104Preview new];
    _encodedPreview.backgroundColor=UIColor.blackColor;
    ((AVSampleBufferDisplayLayer *)_encodedPreview.layer).videoGravity=AVLayerVideoGravityResizeAspect;
    [_encodedPreview.heightAnchor constraintEqualToConstant:240].active=YES;
    _encodedPreview.hidden=YES;
    [self scroll:stack(@[label(@"Cài đặt",28,YES),row,label(@"Kiểm thử video",20,YES),label(@"RFB là chế độ kết nối mặc định. H.264 và BGRA dưới đây là kiểm thử nội bộ, không truyền mạng. Ngắt RFB trước khi thử.",14,NO),_probeButton,_rawProbeButton,button(@"Dừng kiểm thử",self,@selector(stopProbe)),_probeState,_encodedPreview,_probePreview,label(@"V9-P Transport Probe",20,YES),button(@"Nhận video mẫu V9-P",self,@selector(openTransportProbe)),label(@"V9-L.2 Live Cast",20,YES),button(@"Nhận chia sẻ ứng dụng V9-L.2",self,@selector(openLiveCast)),label(@"Hiển thị: vừa màn hình, tự đổi kích thước theo framebuffer. Một ngón tay điều khiển trực tiếp. Không dùng quyền hệ thống đặc biệt ở Receiver.",15,NO),label(@"TrollVNC Receiver v0.3.10\nRFB native · LibVNCClient\nH.264 offline, V9-P mẫu và V9-L.2 chia sẻ ứng dụng có đồng ý. Chưa phản chiếu toàn hệ thống.",14,NO)],20) in:_settingsVC];
}
- (void)openLiveCast {
    if(_session||_probeRunning){_probeState.text=@"Ngắt RFB và kết thúc kiểm thử offline trước.";return;}
    __weak typeof(self) weak=self;
    LiveCastController *vc=[LiveCastController new];
    vc.log=^(NSString *line){[weak addLog:line];};
    vc.modalPresentationStyle=UIModalPresentationFullScreen;
    [self presentViewController:vc animated:YES completion:nil];
}
- (void)openTransportProbe {
    if(_session||_probeRunning){_probeState.text=@"Ngắt RFB và kết thúc kiểm thử offline trước.";return;}
    __weak typeof(self) weak=self;
    TransportProbeController *vc=[TransportProbeController new];
    vc.log=^(NSString *line){[weak addLog:line];};
    vc.modalPresentationStyle=UIModalPresentationFullScreen;
    [self presentViewController:vc animated:YES completion:nil];
}
- (void)dismissConnectionKeyboard {
    [_connection.viewIfLoaded endEditing:YES];
}

- (UIToolbar *)numberPadToolbar {
    UIToolbar *toolbar = [UIToolbar new];
    UIBarButtonItem *spacer = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *done = [[UIBarButtonItem alloc]
        initWithTitle:@"Xong" style:UIBarButtonItemStyleDone
        target:self action:@selector(dismissConnectionKeyboard)];
    toolbar.items = @[spacer, done];
    [toolbar sizeToFit];
    return toolbar;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return NO;
}

- (BOOL)tabBarController:(UITabBarController *)tabBarController
    shouldSelectViewController:(UIViewController *)viewController {
    if (self.selectedViewController == _connection && viewController != _connection)
        [self dismissConnectionKeyboard];
    return YES;
}

- (void)videoModeChanged:(UISegmentedControl *)sender {
    [self dismissConnectionKeyboard];
    if(_session||_probeRunning){sender.selectedSegmentIndex=sender.selectedSegmentIndex?0:1;return;}
    BOOL sample=sender.selectedSegmentIndex!=0;
    _h264Row.hidden = sample;
    BOOL secure=sender.selectedSegmentIndex>=2;
    BOOL live=sender.selectedSegmentIndex==4;
    if([_portField.text isEqualToString:@"5901"]||[_portField.text isEqualToString:@"5902"])
        _portField.text=sample?@"5902":@"5901";
    _passwordField.text=@"";
    _passwordField.placeholder=live?@"Mật khẩu anh đặt trên A11":secure?@"Mật khẩu TLS 64 ký tự trên A11":sample?@"Mã thử 8 số đang hiện trên A11":@"Mật khẩu VNC (tối đa 8 ký tự)";
    BOOL usesNumberPad = sample && !secure;
    _passwordField.keyboardType = usesNumberPad ? UIKeyboardTypeNumberPad : UIKeyboardTypeDefault;
    _passwordField.inputAccessoryView = usesNumberPad ? [self numberPadToolbar] : nil;
    _connectionState.text=live?@"Bật Chia sẻ trực tiếp trên A11 rồi nhập IP, cổng và mật khẩu.":sender.selectedSegmentIndex==3?@"A11 → Phát mẫu → Mã hóa TLS. Dán mật khẩu TLS 64 ký tự rồi Kết nối.":secure?@"A11 → Phát mẫu → Mẫu TLS. Dán mật khẩu TLS 64 ký tự, nhập IP/cổng rồi Kết nối.":sample?@"A11 → Codec → Phát mẫu. Nhập mã 8 số đang hiển thị rồi nhấn Kết nối.":@"Chưa kết nối";
}
- (void)runNetworkSample {
    if(_probeRunning||_session){_connectionState.text=@"Ngắt phiên hiện tại trước khi thử H.264.";return;}
    [self.view endEditing:YES];
    NSString *host=[_hostField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL runtime=_videoMode.selectedSegmentIndex>=3;
    BOOL live=_videoMode.selectedSegmentIndex==4;
    BOOL secure=_videoMode.selectedSegmentIndex>=2;
    NSString *rawPassword=_passwordField.text?:@"";
    NSString *code=live?rawPassword:[rawPassword stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSUInteger passwordBytes=[code lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    BOOL validLivePassword=passwordBytes>=16&&passwordBytes<=128&&
        [code rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location==NSNotFound;
    BOOL validPassword=live?validLivePassword:secure?(code.length==64&&[code rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].location==NSNotFound):(code.length==8&&[code rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location==NSNotFound);
    NSInteger port=_portField.text.integerValue;
    struct in_addr address;
    if(inet_pton(AF_INET,host.UTF8String,&address)!=1||port<1024||port>65535||
        ![_portField.text isEqualToString:@(port).stringValue]||!validPassword) {
        _connectionState.text=live?@"Nhập IPv4, cổng và mật khẩu chia sẻ anh đặt trên A11.":secure?@"Nhập IPv4, cổng 5902 và mật khẩu TLS gồm 64 ký tự hex trên A11.":@"Nhập IPv4, cổng thử (mặc định 5902) và mã 8 số trên TrollVNC → Phát mẫu.";
        return;
    }
    _videoMode.enabled=NO;
    _probeRunning=YES;self.probeCancelled=NO;
    _probeButton.enabled=NO;_rawProbeButton.enabled=NO;_connectButton.enabled=NO;
    _probePreview.image=nil;_probePreview.hidden=YES;
    [(AVSampleBufferDisplayLayer *)self.encodedPreview.layer flushAndRemoveImage];
    self.encodedPreview.hidden=!runtime;
    _probeState.text=@"Đang kết nối để nhận mẫu H.264…";
    _connectionState.text=@"Đang thử H.264 trong mục Cài đặt.";
    self.selectedViewController=_settingsVC;
    __weak typeof(self) weak=self;
    TVRunH264NetworkSample(host,(uint16_t)port,code,secure,runtime,live,^(NSString *line){[weak addLog:line];},
        ^BOOL{return !weak||weak.probeCancelled;},^(UIImage *frame,unsigned number){
            dispatch_async(dispatch_get_main_queue(),^{
                MainController *me=weak;if(!me||!me.probeRunning||me.probeCancelled)return;
                me.probeState.text=[NSString stringWithFormat:@"Đang nhận H.264 · %u/120 khung",number];
                me.probePreview.image=frame;me.probePreview.hidden=NO;
            });
        },^BOOL(CVPixelBufferRef pixel,unsigned number){
            __block BOOL queued=NO;
            dispatch_sync(dispatch_get_main_queue(), ^{
                MainController *me=weak;
                if(!me||!me.probeRunning||me.probeCancelled)return;
                queued=tv104ShowPixel((AVSampleBufferDisplayLayer *)me.encodedPreview.layer,pixel);
                if(number==1||number%5==0)
                    me.probeState.text=[NSString stringWithFormat:@"Đã giải mã %u/%u khung",number,live?600U:120U];
            });
            return queued;
        },^(BOOL pass,NSString *summary,UIImage *preview){
            MainController *me=weak;if(!me)return;
            if(runtime){
                if(!pass)[(AVSampleBufferDisplayLayer *)me.encodedPreview.layer flushAndRemoveImage];
                me.encodedPreview.hidden=!pass;
            }
            if(secure)me.passwordField.text=@"";
            me.probeRunning=NO;me.videoMode.enabled=YES;me.probeButton.enabled=YES;me.rawProbeButton.enabled=YES;me.connectButton.enabled=YES;
            me.probeState.text=summary;me.probePreview.image=pass&&!runtime?preview:nil;me.probePreview.hidden=me.probePreview.image==nil;
            me.connectionState.text=pass?(live?@"Chia sẻ trực tiếp: PASS":@"Thử H.264 qua RFB: PASS"):@"Xem kết quả thử H.264 trong mục Cài đặt.";
        });
}
- (void)runDecoderProbe {
    if (_probeRunning) return;
    if (_session) { _probeState.text=@"Ngắt kết nối RFB trước khi kiểm thử."; return; }
    _probeRunning=YES;self.probeCancelled=NO;_probeButton.enabled=NO;_rawProbeButton.enabled=NO;_connectButton.enabled=NO;
    self.encodedPreview.hidden=YES;
    _probeState.text=@"Đang giải mã video mẫu…";_probePreview.hidden=YES;_probePreview.image=nil;
    __weak typeof(self) weak=self;
    [self addLog:@"V10.1 LAB A14 Open H.264 50 frozen fixture 120 frames; network=none"];
    TVRunH264DecoderProbe(^(NSString *line){[weak addLog:line];},^BOOL{return !weak||weak.probeCancelled;},^(BOOL pass,NSString *summary,UIImage *preview){
        MainController *me=weak;if(!me)return;
        me.probeRunning=NO;me.videoMode.enabled=YES;me.probeButton.enabled=YES;me.rawProbeButton.enabled=YES;me.connectButton.enabled=YES;
        me.probeState.text=summary;me.probePreview.image=preview;me.probePreview.hidden=(preview==nil);
        [me addLog:pass?@"Decoder Probe: PASS":@"Decoder Probe: FAIL"];
    });
}
- (void)runRawProbe {
    if(_probeRunning)return;
    if(_session){_probeState.text=@"Ngắt kết nối RFB trước khi kiểm thử.";return;}
    _probeRunning=YES;self.probeCancelled=NO;_probeButton.enabled=NO;_rawProbeButton.enabled=NO;_connectButton.enabled=NO;
    self.encodedPreview.hidden=YES;
    _probeState.text=@"Đang kiểm thử bộ đệm BGRA nội bộ…";_probePreview.hidden=YES;_probePreview.image=nil;
    [self addLog:[NSString stringWithFormat:@"V10.1 LAB caseID=TVNC-BGRA-COPY-001 runID=%@ role=A14 synthetic-only 120 frames 628x1116; network=none",NSUUID.UUID.UUIDString]];
    __weak typeof(self) weak=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool {
            const int w=628,h=1116,n=120;const size_t bytes=(size_t)w*h*4;
            NSMutableData *src=[NSMutableData dataWithLength:bytes],*dst=[NSMutableData dataWithLength:bytes];
            unsigned copied=0;double genSum=0,copySum=0,copyMax=0;
            NSTimeInterval start=NSProcessInfo.processInfo.systemUptime;
            if(src&&dst)for(int i=0;i<n&&!weak.probeCancelled&&NSProcessInfo.processInfo.systemUptime-start<20;i++){
                NSTimeInterval g=NSProcessInfo.processInfo.systemUptime;
                uint32_t *pixels=src.mutableBytes;
                for(int y=0;y<h;y++)for(int x=0;x<w;x++){
                    unsigned band=((x+i*5)/80+(y/140))&7;
                    pixels[y*w+x]=0xff000000U|((band&1)?0x00e00000U:0)|((band&2)?0x0000e000U:0)|((band&4)?0x000000e0U:0);
                }
                genSum+=(NSProcessInfo.processInfo.systemUptime-g)*1000;
                NSTimeInterval t=NSProcessInfo.processInfo.systemUptime;
                memcpy(dst.mutableBytes,src.bytes,bytes);
                double ms=(NSProcessInfo.processInfo.systemUptime-t)*1000;copySum+=ms;copyMax=MAX(copyMax,ms);
                if(memcmp(dst.bytes,src.bytes,bytes))break;
                copied++;
            }
            BOOL pass=copied==n;
            NSString *summary=[NSString stringWithFormat:@"V10 RAW SUMMARY result=%@ copied=%u rawBGRABytes=%llu avgGenerateMs=%.2f avgCopyMs=%.2f maxCopyMs=%.2f elapsed=%.3fs network=none",pass?@"PASS":@"FAIL",copied,(unsigned long long)copied*bytes,copied?genSum/copied:0,copied?copySum/copied:0,copyMax,NSProcessInfo.processInfo.systemUptime-start];
            dispatch_async(dispatch_get_main_queue(),^{
                MainController *me=weak;if(!me)return;me.probeRunning=NO;me.videoMode.enabled=YES;me.probeButton.enabled=YES;me.rawProbeButton.enabled=YES;me.connectButton.enabled=YES;
                me.probeState.text=[NSString stringWithFormat:@"%@ · %u/120 khung BGRA · %.2f ms/copy",pass?@"PASS":@"FAIL",copied,copied?copySum/copied:0];[me addLog:summary];
            });
        }
    });
}
- (void)viewOnlyChanged:(UISwitch*)sw{[_canvas releaseTouch];_canvas.viewOnly=sw.on;[self addLog:sw.on?@"Chế độ chỉ xem":@"Chế độ điều khiển"];}
- (void)addLog:(NSString*)message{
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{[self addLog:message];});return;}
    NSDateFormatter*f=[NSDateFormatter new];f.dateFormat=@"HH:mm:ss.SSS";[_entries addObject:[NSString stringWithFormat:@"[%@] %@",[f stringFromDate:NSDate.date],message]];if(_entries.count>500)[_entries removeObjectAtIndex:0];_logs.text=[_entries componentsJoinedByString:@"\n"];if(_logs.text.length)[_logs scrollRangeToVisible:NSMakeRange(_logs.text.length-1,1)];
}
- (void)connect{
    if(_probeRunning)return;
    [self.view endEditing:YES];if(_session){[self disconnect];return;}
    if(_videoMode.selectedSegmentIndex!=0){[self runNetworkSample];return;}
    NSString*host=[_hostField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];int port=_portField.text.intValue;NSString*pw=_passwordField.text?:@"";
    if(!host.length||port<1||port>65535||!pw.length||[pw lengthOfBytesUsingEncoding:NSUTF8StringEncoding]>8){[self addLog:@"IP/cổng/mật khẩu không hợp lệ"];_connectionState.text=@"Kiểm tra IP, cổng và mật khẩu (1–8 byte)";return;}
    [[NSUserDefaults standardUserDefaults]setObject:host forKey:@"host"];[[NSUserDefaults standardUserDefaults]setObject:@(port).stringValue forKey:@"port"];
    [self startRFBHost:host port:port password:pw h264:_h264Switch.isOn retry:_reconnectSwitch.isOn];
}

- (void)clearRemoteCanvas {
    [_canvas releaseTouch];
    _canvas.image = nil;
    _canvas.pixelW = _canvas.pixelH = 0;
}

- (void)finishRFBSession {
    _session = nil;
    _connected = NO;
    _reconnectPending = NO;
    _videoMode.enabled = YES;
    _h264Switch.enabled = YES;
    [self clearRemoteCanvas];
    UIButtonConfiguration *configuration = _connectButton.configuration;
    configuration.title = @"Kết nối";
    _connectButton.configuration = configuration;
}

- (void)startRFBHost:(NSString *)host port:(int)port password:(NSString *)password
               h264:(BOOL)h264 retry:(BOOL)retry {
    VNCSession *session = [VNCSession new];
    session.host = host;
    session.port = port;
    session.password = password;
    session.useH264 = h264;
    self.session = session;
    _reconnectPending = NO;
    _videoMode.enabled = NO;
    _h264Switch.enabled = NO;
    _connectionState.text = @"Đang kết nối…";
    [self addLog:[NSString stringWithFormat:@"Kết nối %@:%d", host, port]];
    __weak typeof(self) weak = self;
    __weak VNCSession *weakSession = session;
    session.log = ^(NSString *message) { [weak addLog:message]; };
    session.status = ^(NSString *message, BOOL ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MainController *me = weak;
            VNCSession *current = weakSession;
            if (!me || !current || me.session != current) return;
            me.connected = ok;
            me.connectionState.text = me.viewerState.text = message;
            [me addLog:message];
            if (ok) {
                me.selectedIndex = 1;
                return;
            }
            BOOL retryable = current->_didConnect && !atomic_load(&current->_cancel) &&
                ![current->_failurePhase hasSuffix:@"invalid"];
            if (!retry || !me.reconnectSwitch.isOn || !retryable ||
                UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
                [me finishRFBSession];
                return;
            }
            me.reconnectPending = YES;
            [me clearRemoteCanvas];
            me.connectionState.text = me.viewerState.text = @"Đang thử kết nối lại…";
            [me addLog:@"RFB thử kết nối lại một lần"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                if (me.session != current || !me.reconnectPending) return;
                if (!me.reconnectSwitch.isOn ||
                    UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
                    me.connectionState.text = me.viewerState.text = @"Mất kết nối";
                    [me finishRFBSession];
                    return;
                }
                [me startRFBHost:current.host port:current.port password:current.password
                           h264:current.useH264 retry:NO];
            });
        });
    };
    session.video = ^BOOL(CVPixelBufferRef pixel, int w, int h, BOOL reset) {
        MainController *me = weak;
        if (!me || me.session != weakSession) return NO;
        if (me.canvas.pixelW != w || me.canvas.pixelH != h) {
            [me.canvas releaseTouch];
            me.canvas.pixelW = w;
            me.canvas.pixelH = h;
        }
        if (![me.viewerState.text hasPrefix:@"H.264"] || reset)
            me.viewerState.text = [NSString stringWithFormat:@"H.264 · %d × %d", w, h];
        return [me.canvas showVideoPixel:pixel reset:reset];
    };
    session.frame = ^(UIImage *image, int w, int h) {
        MainController *me = weak;
        if (!me || me.session != weakSession) return;
        if (me.canvas.pixelW != w || me.canvas.pixelH != h) {
            [me.canvas releaseTouch];
            me.canvas.pixelW = w;
            me.canvas.pixelH = h;
        }
        me.canvas.image = image;
        me.viewerState.text = [NSString stringWithFormat:@"Đã kết nối · %d × %d", w, h];
    };
    UIButtonConfiguration *configuration = _connectButton.configuration;
    configuration.title = @"Ngắt kết nối";
    _connectButton.configuration = configuration;
    [session start];
}

- (void)disconnect {
    [_canvas releaseTouch];
    [_session stop];
    if (_reconnectPending) {
        [self finishRFBSession];
        _connectionState.text = _viewerState.text = @"Đã ngắt kết nối";
    } else {
        _connectionState.text = @"Đang ngắt…";
    }
    [self addLog:@"Yêu cầu ngắt kết nối"];
}
- (void)stopProbe{self.probeCancelled=YES;}
- (void)backgrounded {
    self.probeCancelled=YES;
    [_canvas releaseTouch];
    if (_reconnectPending) {
        [self finishRFBSession];
        _connectionState.text = _viewerState.text = @"Mất kết nối";
    }
}
- (void)toggleFull{
    _full=!_full;[_canvas releaseTouch];_viewerBar.hidden=_full;self.tabBar.hidden=_full;[_viewer.view viewWithTag:901].hidden=!_full;
    // Collapse arranged contents while retaining bottom constraint.
    for(UIView*v in _viewerBar.arrangedSubviews)v.hidden=_full;
    [self setNeedsStatusBarAppearanceUpdate];[self setNeedsUpdateOfHomeIndicatorAutoHidden];[self.view setNeedsLayout];
}
- (BOOL)prefersStatusBarHidden{return _full;}
- (BOOL)prefersHomeIndicatorAutoHidden{return _full;}
- (void)showKeyboard{
    if(!_connected||_canvas.viewOnly)return;
    UIAlertController*a=[UIAlertController alertControllerWithTitle:@"Gửi văn bản" message:@"Nhập văn bản rồi nhấn Gửi. Bản đầu tiên hỗ trợ ký tự qua RFB KeyEvent; bộ gõ Unicode còn cần thử nghiệm." preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField*t){t.placeholder=@"Văn bản";t.autocorrectionType=UITextAutocorrectionTypeNo;}];
    [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self)weak=self;
    [a addAction:[UIAlertAction actionWithTitle:@"Gửi" style:UIAlertActionStyleDefault handler:^(UIAlertAction*x){NSString*t=a.textFields.firstObject.text?:@"";NSUInteger n=MIN(t.length,100);for(NSUInteger i=0;i<n;i++){unichar u=[t characterAtIndex:i];if(u>=0xD800&&u<=0xDFFF)continue;uint32_t key=u==10?0xff0d:u<=255?u:(0x01000000|u);[weak.session key:key down:YES];[weak.session key:key down:NO];}[weak addLog:@"Đã gửi văn bản (không ghi nội dung)"];}]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)exportLog{
    NSString*name=[NSString stringWithFormat:@"TrollVNC-Receiver-%lld.txt",(long long)NSDate.date.timeIntervalSince1970];NSURL*u=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];NSError*e=nil;
    if(![[_entries componentsJoinedByString:@"\n"] writeToURL:u atomically:YES encoding:NSUTF8StringEncoding error:&e]){[self addLog:@"Không thể xuất nhật ký"];return;}
    UIActivityViewController*a=[[UIActivityViewController alloc]initWithActivityItems:@[u] applicationActivities:nil];[self presentViewController:a animated:YES completion:nil];
}
@end
@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation AppDelegate
- (BOOL)application:(UIApplication*)app didFinishLaunchingWithOptions:(NSDictionary*)opts{
    self.window=[[UIWindow alloc]initWithFrame:UIScreen.mainScreen.bounds];self.window.rootViewController=[MainController new];[self.window makeKeyAndVisible];return YES;
}
@end
int main(int argc,char*argv[]){@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(AppDelegate.class));}}

