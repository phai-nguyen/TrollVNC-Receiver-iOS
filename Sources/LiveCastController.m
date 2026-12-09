// SPDX-License-Identifier: GPL-2.0-only
#import "LiveCastController.h"
#import <MultipeerConnectivity/MultipeerConnectivity.h>
#import <AVFoundation/AVFoundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <string.h>
#include <stdint.h>
#include <time.h>

static NSString *const Service=@"tvnc-v9-live2";
static uint64_t nowNs(void){return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);}
static BOOL get32(NSData *d,NSUInteger *p,uint32_t *n){
    if(*p>d.length||d.length-*p<4)return NO;
    const uint8_t *b=(const uint8_t *)d.bytes+*p;
    *n=((uint32_t)b[0]<<24)|((uint32_t)b[1]<<16)|((uint32_t)b[2]<<8)|b[3];*p+=4;return YES;
}
static NSData *field(NSData *d,NSUInteger *p,uint32_t cap){
    uint32_t n=0;if(!get32(d,p,&n)||!n||n>cap||n>d.length-*p)return nil;
    NSData *x=[d subdataWithRange:NSMakeRange(*p,n)];*p+=n;return x;
}
static BOOL validAU(NSData *d,BOOL *idr){
    NSUInteger p=0;BOOL vcl=NO;*idr=NO;
    while(p<d.length){
        uint32_t n=0;if(!get32(d,&p,&n)||!n||n>d.length-p)return NO;
        unsigned t=((const uint8_t*)d.bytes)[p]&31;
        if(t!=1&&t!=5&&t!=6)return NO;
        if(t==1||t==5)vcl=YES;if(t==5)*idr=YES;p+=n;
    }
    return vcl;
}
static NSData *ack(uint32_t seq){
    uint8_t b[8]={'T','V','9','A',(uint8_t)(seq>>24),(uint8_t)(seq>>16),(uint8_t)(seq>>8),(uint8_t)seq};
    return [NSData dataWithBytes:b length:8];
}
typedef struct {
    CVPixelBufferRef image;
    OSStatus status;
    unsigned callbacks,images;
    uint64_t endNs;
} Decoded;
static void output(void *ref,void *frame,OSStatus status,VTDecodeInfoFlags flags,CVImageBufferRef image,CMTime pts,CMTime duration){
    Decoded *o=ref;o->status=status;o->callbacks++;o->endNs=nowNs();
    if(status!=noErr||!image||(flags&kVTDecodeInfo_FrameDropped))return;
    o->images++;
    if(o->image)CVPixelBufferRelease(o->image);
    o->image=CVPixelBufferRetain(image);
}
@interface LiveCastPreview:UIView
@end
@implementation LiveCastPreview
+ (Class)layerClass{return AVSampleBufferDisplayLayer.class;}
@end
@interface LiveCastController ()<MCSessionDelegate,MCNearbyServiceAdvertiserDelegate>
@property(nonatomic,strong) MCSession *session;
@property(nonatomic,strong) MCNearbyServiceAdvertiser *advertiser;
@property(nonatomic,strong) MCPeerID *target;
@property(nonatomic,copy) void (^pendingInvitation)(BOOL,MCSession *);
@property(nonatomic,weak) UIAlertController *invitationAlert;
@property(nonatomic,strong) UILabel *stateLabel;
@property(nonatomic,strong) UITextView *logView;
@property(nonatomic,strong) UIButton *listenButton;
@property(nonatomic,strong) LiveCastPreview *preview;
@property(nonatomic,strong) UILabel *fpsLabel;
@property(nonatomic,strong) UIButton *fullscreenButton;
@property(nonatomic,strong) NSArray<UIView *> *compactOnly;
@property(nonatomic,strong) NSLayoutConstraint *normalHeight,*largeHeight;
@property(nonatomic) BOOL large,partialLogged;
@property(nonatomic) int targetFPS;
@property(nonatomic,strong) UIStackView *normalStack;
@property(nonatomic,strong) UIView *fullOverlay;
@property(nonatomic,strong) UILabel *fullStatus;
@property(nonatomic,strong) NSArray<NSLayoutConstraint *> *fullConstraints;
@property(nonatomic) double ackSendSum,ackSendMax;
@property(nonatomic) unsigned ackSendCount;
@property(nonatomic) NSTimeInterval firstFrameAt,lastFPSAt;
@property(nonatomic) unsigned lastFPSCount;
@property(nonatomic) double renderSum,renderMax;
@property(nonatomic) BOOL listening,complete,closing;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) uint32_t expected;
@property(nonatomic) unsigned decodedCount,displayed,droppedPreview;
@property(nonatomic) NSUInteger appBytes;
@property(nonatomic) double sumMs,maxMs;
@property(nonatomic) NSTimeInterval startTime;
@end

@implementation LiveCastController {
    CMVideoFormatDescriptionRef _format;
    CMVideoFormatDescriptionRef _renderFormat;
    VTDecompressionSessionRef _decoder;
    Decoded _out;
    NSUInteger _pendingMessages;
}
- (UIButton*)button:(NSString*)title action:(SEL)action{
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *c=[UIButtonConfiguration filledButtonConfiguration];c.title=title;b.configuration=c;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [b.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;return b;
}
- (void)viewDidLoad{
    [super viewDidLoad];self.view.backgroundColor=UIColor.systemBackgroundColor;
    UILabel *title=[UILabel new];title.text=@"V9-L.2 · Nhận Live Cast";title.font=[UIFont boldSystemFontOfSize:26];title.numberOfLines=0;
    UILabel *note=[UILabel new];note.text=@"Chỉ nhận hình ảnh ứng dụng V9-L.2 khi người gửi tự cho phép chia sẻ ReplayKit. Bật chờ ghép nối, xác nhận đúng máy gửi. Giữ cả hai ứng dụng ở tiền cảnh.";note.numberOfLines=0;
    _stateLabel=[UILabel new];_stateLabel.numberOfLines=0;_stateLabel.text=@"Chưa ghép nối";
    _listenButton=[self button:@"Chờ ghép nối V9-L.2" action:@selector(listen)];
    UIButton *stop=[self button:@"Dừng và ngắt kết nối" action:@selector(stop)];
    UIButton *close=[self button:@"Đóng" action:@selector(close)];
    _preview=[LiveCastPreview new];_preview.backgroundColor=UIColor.blackColor;
    AVSampleBufferDisplayLayer *layer=(AVSampleBufferDisplayLayer*)_preview.layer;layer.videoGravity=AVLayerVideoGravityResizeAspect;
    _normalHeight=[_preview.heightAnchor constraintEqualToConstant:260];_normalHeight.active=YES;
    _fpsLabel=[UILabel new];_fpsLabel.text=@"FPS nhận: —";_fpsLabel.numberOfLines=0;_fpsLabel.font=[UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightMedium];
    _fullscreenButton=[self button:@"Toàn màn hình" action:@selector(toggleLarge)];
    _logView=[UITextView new];_logView.editable=NO;_logView.font=[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    _logView.backgroundColor=UIColor.secondarySystemBackgroundColor;[_logView.heightAnchor constraintEqualToConstant:180].active=YES;
    _compactOnly=@[title,note,_listenButton,_logView];
    UIStackView *stack=[[UIStackView alloc]initWithArrangedSubviews:@[title,note,_stateLabel,_fpsLabel,_listenButton,_fullscreenButton,_preview,stop,close,_logView]];
    stack.axis=UILayoutConstraintAxisVertical;stack.spacing=12;stack.translatesAutoresizingMaskIntoConstraints=NO;
    UIScrollView *scroll=[UIScrollView new];scroll.translatesAutoresizingMaskIntoConstraints=NO;[self.view addSubview:scroll];[scroll addSubview:stack];
    UILayoutGuide *g=self.view.safeAreaLayoutGuide;
    _normalStack=stack;
    [NSLayoutConstraint activateConstraints:@[[scroll.topAnchor constraintEqualToAnchor:g.topAnchor],[scroll.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],[scroll.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],[scroll.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],[stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16],[stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-16],[stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16],[stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16],[stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32]]];
    [[NSNotificationCenter defaultCenter]addObserver:self selector:@selector(background:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [self line:@"BEGIN foreground-app-only encryption=required"];
}
- (void)toggleLarge{
    if(_large){
        [NSLayoutConstraint deactivateConstraints:_fullConstraints];_fullConstraints=nil;
        [_preview removeFromSuperview];[_normalStack insertArrangedSubview:_preview atIndex:6];_normalHeight.active=YES;
        [_fullOverlay removeFromSuperview];_fullOverlay=nil;_fullStatus=nil;_large=NO;
        return;
    }
    _large=YES;_normalHeight.active=NO;
    [_normalStack removeArrangedSubview:_preview];[_preview removeFromSuperview];
    UIView *overlay=[UIView new];overlay.backgroundColor=UIColor.blackColor;overlay.translatesAutoresizingMaskIntoConstraints=NO;
    _fullOverlay=overlay;[self.view addSubview:overlay];
    UIButton *exit=[self button:@"Thu nhỏ" action:@selector(toggleLarge)];
    UIButton *stop=[self button:@"Dừng chia sẻ" action:@selector(stop)];
    _fullStatus=[UILabel new];_fullStatus.textColor=UIColor.whiteColor;_fullStatus.font=[UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium];_fullStatus.numberOfLines=2;_fullStatus.text=_fpsLabel.text;
    UIStackView *bar=[[UIStackView alloc]initWithArrangedSubviews:@[_fullStatus,exit,stop]];
    bar.axis=UILayoutConstraintAxisHorizontal;bar.spacing=8;bar.alignment=UIStackViewAlignmentCenter;bar.translatesAutoresizingMaskIntoConstraints=NO;
    _preview.translatesAutoresizingMaskIntoConstraints=NO;[overlay addSubview:_preview];[overlay addSubview:bar];
    UILayoutGuide *g=overlay.safeAreaLayoutGuide;
    _fullConstraints=@[[overlay.topAnchor constraintEqualToAnchor:self.view.topAnchor],[overlay.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],[overlay.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],[overlay.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    [_preview.topAnchor constraintEqualToAnchor:g.topAnchor],[_preview.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],[_preview.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],[_preview.bottomAnchor constraintEqualToAnchor:bar.topAnchor constant:-4],
    [bar.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:8],[bar.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-8],[bar.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-4],[bar.heightAnchor constraintGreaterThanOrEqualToConstant:44]];
    [NSLayoutConstraint activateConstraints:_fullConstraints];
}
- (void)line:(NSString*)s{
    NSString *line=[@"V0.2.2 V9L2 " stringByAppendingString:s];
    NSString *all=[(_logView.text?:@"") stringByAppendingFormat:@"%@\n",line];
    _logView.text=all.length>18000?[all substringFromIndex:all.length-18000]:all;
    if(_log) _log(line);
}
- (void)releaseDecoder{
    if(_decoder){VTDecompressionSessionInvalidate(_decoder);CFRelease(_decoder);_decoder=NULL;}
    if(_format){CFRelease(_format);_format=NULL;}
    if(_renderFormat){CFRelease(_renderFormat);_renderFormat=NULL;}
    if(_out.image){CVPixelBufferRelease(_out.image);_out.image=NULL;}
}
- (void)reset:(NSString*)reason{
    _generation++;_listening=NO;_listenButton.enabled=YES;
    [_advertiser stopAdvertisingPeer];_advertiser.delegate=nil;_advertiser=nil;
    void (^handler)(BOOL,MCSession*)=_pendingInvitation;_pendingInvitation=nil;
    if(handler)handler(NO,nil);
    if(_invitationAlert.presentingViewController)[_invitationAlert dismissViewControllerAnimated:NO completion:nil];
    _invitationAlert=nil;
    MCSession *old=_session;_session=nil;_target=nil;old.delegate=nil;[old disconnect];
    [self releaseDecoder];
    if(!_complete){
        if(_decodedCount>0&&!_partialLogged){_partialLogged=YES;[self line:[NSString stringWithFormat:@"PARTIAL reason=%@ decoded=%u previewEnqueued=%u previewSkipped=%u avgDecodeMs=%.2f maxDecodeMs=%.2f",reason,_decodedCount,_displayed,_droppedPreview,_sumMs/_decodedCount,_maxMs]];}
        [(AVSampleBufferDisplayLayer*)_preview.layer flushAndRemoveImage];
        _stateLabel.text=[@"Đã dừng · " stringByAppendingString:reason];
    }
    if(!_complete)_fullStatus.text=_stateLabel.text;
    [self line:[@"stop " stringByAppendingString:reason]];
}
- (void)stop{[self reset:@"user"];}
- (void)close{_closing=YES;[self reset:@"close"];[self dismissViewControllerAnimated:YES completion:nil];}
- (void)background:(NSNotification*)n{[self reset:@"background"];}
- (void)dealloc{[[NSNotificationCenter defaultCenter]removeObserver:self];[_advertiser stopAdvertisingPeer];_advertiser.delegate=nil;_session.delegate=nil;[_session disconnect];if(_pendingInvitation)_pendingInvitation(NO,nil);[self releaseDecoder];}
- (void)listen{
    if(_closing||UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)return;
    [self reset:@"new-listen"];_complete=NO;_expected=0;_decodedCount=0;_displayed=0;_droppedPreview=0;_appBytes=0;_sumMs=0;_maxMs=0;_renderSum=0;_renderMax=0;_partialLogged=NO;_firstFrameAt=0;_lastFPSAt=0;_lastFPSCount=0;_targetFPS=30;_ackSendSum=0;_ackSendMax=0;_ackSendCount=0;_fpsLabel.text=@"FPS nhận: —";
    _out=(Decoded){0};
    [(AVSampleBufferDisplayLayer*)_preview.layer flushAndRemoveImage];
    MCPeerID *peer=[[MCPeerID alloc]initWithDisplayName:[@"V9-L.2-Receiver-" stringByAppendingString:[NSUUID.UUID.UUIDString substringToIndex:6]]];
    _session=[[MCSession alloc]initWithPeer:peer securityIdentity:nil encryptionPreference:MCEncryptionRequired];
    _session.delegate=self;
    _advertiser=[[MCNearbyServiceAdvertiser alloc]initWithPeer:peer discoveryInfo:nil serviceType:Service];
    _advertiser.delegate=self;_listening=YES;_listenButton.enabled=NO;_stateLabel.text=@"Đang chờ lời mời V9-L.2…";
    [_advertiser startAdvertisingPeer];[self line:@"advertising user-started"];
    NSUInteger gen=_generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,60*NSEC_PER_SEC),dispatch_get_main_queue(),^{if(self.generation==gen&&self.listening)[self reset:@"pair-timeout"];});
}
- (void)advertiser:(MCNearbyServiceAdvertiser*)a didNotStartAdvertisingPeer:(NSError*)error{
    dispatch_async(dispatch_get_main_queue(),^{if(a==self.advertiser){[self line:[NSString stringWithFormat:@"advertise error=%@",error.localizedDescription]];[self reset:@"advertise-failed"];}});
}
- (void)advertiser:(MCNearbyServiceAdvertiser*)a didReceiveInvitationFromPeer:(MCPeerID*)peer withContext:(NSData*)context invitationHandler:(void (^)(BOOL,MCSession*))handler{
    dispatch_async(dispatch_get_main_queue(),^{
        if(a!=self.advertiser||!self.listening||self.target||self.pendingInvitation||self.presentedViewController||UIApplication.sharedApplication.applicationState!=UIApplicationStateActive){handler(NO,nil);return;}
        self.pendingInvitation=handler;
        NSUInteger gen=self.generation;
        UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Xác nhận ghép nối V9-L.2" message:[NSString stringWithFormat:@"%@ muốn chia sẻ hình ảnh ứng dụng. Chỉ chấp nhận máy của anh.",peer.displayName] preferredStyle:UIAlertControllerStyleAlert];
        self.invitationAlert=alert;
        __weak typeof(self) weak=self;
        [alert addAction:[UIAlertAction actionWithTitle:@"Từ chối" style:UIAlertActionStyleCancel handler:^(UIAlertAction *act){
            LiveCastController *me=weak;if(!me||me.generation!=gen)return;
            void (^cb)(BOOL,MCSession*)=me.pendingInvitation;me.pendingInvitation=nil;if(cb)cb(NO,nil);
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Chấp nhận" style:UIAlertActionStyleDefault handler:^(UIAlertAction *act){
            LiveCastController *me=weak;if(!me||me.generation!=gen)return;
            void (^cb)(BOOL,MCSession*)=me.pendingInvitation;me.pendingInvitation=nil;
            if(!cb||UIApplication.sharedApplication.applicationState!=UIApplicationStateActive){if(cb)cb(NO,nil);[me reset:@"not-active"];return;}
            me.target=peer;me.listening=NO;[me.advertiser stopAdvertisingPeer];me.stateLabel.text=@"Đang ghép nối…";
            [me line:@"pair approved locally"];cb(YES,me.session);[me armTimeout:45];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}
- (void)armTimeout:(double)seconds{
    NSUInteger gen=_generation;uint32_t seq=_expected;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(seconds*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        if(self.generation==gen&&!self.complete&&self.target&&self.expected==seq)[self reset:@"receive-timeout"];
    });
}
- (BOOL)configure:(NSData*)msg{
    NSUInteger p=4;uint32_t seq,w,h,fps,count;
    if(!get32(msg,&p,&seq)||seq||!get32(msg,&p,&w)||w!=628||!get32(msg,&p,&h)||h!=1116||!get32(msg,&p,&fps)||(fps!=15&&fps!=30)||!get32(msg,&p,&count)||count!=600)return NO;
    NSData *s=field(msg,&p,65536),*q=field(msg,&p,65536);
    if(!s||!q||p!=msg.length||(((const uint8_t*)s.bytes)[0]&31)!=7||(((const uint8_t*)q.bytes)[0]&31)!=8)return NO;
    const uint8_t *sets[]={s.bytes,q.bytes};size_t lens[]={s.length,q.length};
    OSStatus st=CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault,2,sets,lens,4,&_format);
    if(st!=noErr||!_format){[self line:[NSString stringWithFormat:@"format error=%d",(int)st]];return NO;}
    CMVideoDimensions size=CMVideoFormatDescriptionGetDimensions(_format);
    if(size.width!=628||size.height!=1116)return NO;
    NSDictionary *attrs=@{(__bridge NSString*)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),(__bridge NSString*)kCVPixelBufferIOSurfacePropertiesKey:@{}};
    VTDecompressionOutputCallbackRecord cb={output,&_out};
    st=VTDecompressionSessionCreate(kCFAllocatorDefault,_format,NULL,(__bridge CFDictionaryRef)attrs,&cb,&_decoder);
    [self line:[NSString stringWithFormat:@"config create=%d hardwareSupported=%d hardwareActive=unknown",(int)st,VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)]];
    if(st!=noErr||!_decoder)return NO;
    VTSessionSetProperty(_decoder,kVTDecompressionPropertyKey_RealTime,kCFBooleanTrue);
    _targetFPS=(int)fps;
    [self line:[NSString stringWithFormat:@"targetFPS=%d",_targetFPS]];
    _startTime=NSProcessInfo.processInfo.systemUptime;
    return YES;
}
- (BOOL)decode:(NSData*)au sequence:(uint32_t)seq{
    BOOL idr=NO;if(!validAU(au,&idr)||(seq==1&&!idr))return NO;
    CMBlockBufferRef block=NULL;CMSampleBufferRef sample=NULL;
    OSStatus st=CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault,NULL,au.length,kCFAllocatorDefault,NULL,0,au.length,0,&block);
    if(st==noErr)st=CMBlockBufferReplaceDataBytes(au.bytes,block,0,au.length);
    if(st==noErr){
        CMSampleTimingInfo t={CMTimeMake(1,_targetFPS),CMTimeMake(seq-1,_targetFPS),CMTimeMake(seq-1,_targetFPS)};size_t n=au.length;
        st=CMSampleBufferCreateReady(kCFAllocatorDefault,block,_format,1,1,&t,1,&n,&sample);
    }
    if(block)CFRelease(block);
    if(st!=noErr||!sample){if(sample)CFRelease(sample);return NO;}
    if(!idr){CFArrayRef a=CMSampleBufferGetSampleAttachmentsArray(sample,true);if(a&&CFArrayGetCount(a))CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(a,0),kCMSampleAttachmentKey_NotSync,kCFBooleanTrue);}
    unsigned before=_out.images;_out.status=noErr;_out.endNs=0;
    VTDecodeInfoFlags flags=0;uint64_t begin=nowNs();
    st=VTDecompressionSessionDecodeFrame(_decoder,sample,0,NULL,&flags);
    OSStatus drain=VTDecompressionSessionWaitForAsynchronousFrames(_decoder);CFRelease(sample);
    if(st!=noErr||drain!=noErr||_out.status!=noErr||_out.images!=before+1||!_out.image){
        [self line:[NSString stringWithFormat:@"decode error seq=%u submit=%d drain=%d callback=%d",seq,(int)st,(int)drain,(int)_out.status]];return NO;
    }
    if(CVPixelBufferGetWidth(_out.image)!=628||CVPixelBufferGetHeight(_out.image)!=1116)return NO;
    double ms=_out.endNs>=begin?(_out.endNs-begin)/1e6:0;_sumMs+=ms;_maxMs=MAX(_maxMs,ms);_decodedCount++;
    uint64_t renderStart=nowNs();[self render:seq];double renderMs=(nowNs()-renderStart)/1e6;
    _renderSum+=renderMs;_renderMax=MAX(_renderMax,renderMs);
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if(seq==1){_firstFrameAt=now;_lastFPSAt=now;_lastFPSCount=1;}
    else if(now-_lastFPSAt>=1.0){
        double fps=(_decodedCount-_lastFPSCount)/MAX(now-_lastFPSAt,.001);
        _fpsLabel.text=[NSString stringWithFormat:@"FPS nhận: %.1f/%d · Decode %.2f ms",fps,_targetFPS,_sumMs/_decodedCount];_fullStatus.text=_fpsLabel.text;
        _lastFPSAt=now;_lastFPSCount=_decodedCount;
    }
    if(seq==1||seq%30==0)[self line:[NSString stringWithFormat:@"frame=%u decodeMs=%.2f renderEnqueueMs=%.2f previewEnqueued=%u previewSkipped=%u",seq,ms,renderMs,_displayed,_droppedPreview]];
    return YES;
}
- (void)render:(uint32_t)seq{
    AVSampleBufferDisplayLayer *layer=(AVSampleBufferDisplayLayer*)_preview.layer;
    if(layer.status==AVQueuedSampleBufferRenderingStatusFailed){[self line:[NSString stringWithFormat:@"preview error=%@",layer.error.localizedDescription?:@"unknown"]];[layer flush];}
    if(!layer.readyForMoreMediaData){_droppedPreview++;return;}
    CMSampleBufferRef b=NULL;
    OSStatus st=noErr;
    if(!_renderFormat||!CMVideoFormatDescriptionMatchesImageBuffer(_renderFormat,_out.image)){
        if(_renderFormat){CFRelease(_renderFormat);_renderFormat=NULL;}
        st=CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault,_out.image,&_renderFormat);
    }
    if(st==noErr){
        CMSampleTimingInfo t={CMTimeMake(1,_targetFPS),CMTimeMake(seq-1,_targetFPS),kCMTimeInvalid};
        st=CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault,_out.image,_renderFormat,&t,&b);
    }
    if(st==noErr&&b){
        CFArrayRef a=CMSampleBufferGetSampleAttachmentsArray(b,true);
        if(a&&CFArrayGetCount(a))CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(a,0),kCMSampleAttachmentKey_DisplayImmediately,kCFBooleanTrue);
        [layer enqueueSampleBuffer:b];_displayed++;
    }else _droppedPreview++;
    if(b)CFRelease(b);
}
- (void)accept:(NSData*)d peer:(MCPeerID*)peer session:(MCSession*)session{
    if(session!=_session||![_target isEqual:peer]||_complete||UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)return;
    if(d.length<8){[self reset:@"short-message"];return;}
    uint32_t seq=_expected;BOOL ok=NO;
    if(seq==0&&d.length<=131104&&!memcmp(d.bytes,"TV9C",4))ok=[self configure:d];
    else if(seq>=1&&seq<=600&&d.length<=2*1024*1024+12&&!memcmp(d.bytes,"TV9F",4)){
        NSUInteger p=4;uint32_t wire=0;
        if(get32(d,&p,&wire)&&wire==seq){NSData *au=field(d,&p,2*1024*1024);if(au&&p==d.length)ok=[self decode:au sequence:seq];}
    }
    if(!ok){[self line:[NSString stringWithFormat:@"FAIL invalid-or-decode seq=%u",seq]];[self reset:@"invalid-or-decode"];return;}
    _appBytes+=d.length;
    NSError *error=nil;
    uint64_t ackBegin=nowNs();
    if(![session sendData:ack(seq) toPeers:@[peer] withMode:MCSessionSendDataReliable error:&error]){
        [self line:[NSString stringWithFormat:@"ack error=%@",error.localizedDescription?:@"unknown"]];[self reset:@"ack-failed"];return;
    }
    if(seq>0){double ms=(nowNs()-ackBegin)/1e6;_ackSendSum+=ms;_ackSendMax=MAX(_ackSendMax,ms);_ackSendCount++;}
    _expected++;
    if(seq==600){
        _complete=YES;double elapsed=NSProcessInfo.processInfo.systemUptime-_startTime;
        [self line:[NSString stringWithFormat:@"SUMMARY result=PASS decoded=%u acked=600 previewEnqueued=%u previewSkipped=%u elapsed=%.3fs fps=%.2f steadyFPS=%.2f avgDecodeMs=%.2f maxDecodeMs=%.2f avgRenderEnqueueMs=%.2f maxRenderEnqueueMs=%.2f appBytes=%lu hardwareActive=unknown",_decodedCount,_displayed,_droppedPreview,elapsed,600/MAX(elapsed,.001),599/MAX(NSProcessInfo.processInfo.systemUptime-_firstFrameAt,.001),_sumMs/600,_maxMs,_renderSum/600,_renderMax,(unsigned long)_appBytes]];
        _stateLabel.text=[NSString stringWithFormat:@"PASS · %u/600 khung · %.2f ms/khung",_decodedCount,_sumMs/600];
        [self line:[NSString stringWithFormat:@"PROFILE targetFPS=%d ackSendCount=%u avgAckSendCallMs=%.2f maxAckSendCallMs=%.2f",_targetFPS,_ackSendCount,_ackSendCount?_ackSendSum/_ackSendCount:0,_ackSendMax]];
        _fullStatus.text=_stateLabel.text;
        [self releaseDecoder];
        // Sender disconnects on final ACK; retain the last displayed image.
        NSUInteger gen=_generation;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC),dispatch_get_main_queue(),^{if(self.generation==gen&&self.complete)[self reset:@"complete"];});
    }else{_stateLabel.text=[NSString stringWithFormat:@"Đang nhận · %u/600",_decodedCount];[self armTimeout:8];}
}
- (void)session:(MCSession*)session peer:(MCPeerID*)peer didChangeState:(MCSessionState)state{
    dispatch_async(dispatch_get_main_queue(),^{
        if(session!=self.session)return;
        if(session.connectedPeers.count>1){[self reset:@"extra-peer"];return;}
        if(![peer isEqual:self.target]){if(state==MCSessionStateConnected)[self reset:@"unapproved-peer"];return;}
        [self line:[NSString stringWithFormat:@"peer state=%ld",(long)state]];
        if(state==MCSessionStateConnected){self.stateLabel.text=@"Đã ghép nối · chờ Bắt đầu trên máy gửi";[self armTimeout:45];}
        if(state==MCSessionStateNotConnected)[self reset:self.complete?@"complete":@"peer-disconnected"];
    });
}
- (void)session:(MCSession*)session didReceiveData:(NSData*)data fromPeer:(MCPeerID*)peer{
    if(data.length>2*1024*1024+12)return;
    @synchronized(self){if(_pendingMessages>=2)return;_pendingMessages++;}
    dispatch_async(dispatch_get_main_queue(),^{
        @synchronized(self){self->_pendingMessages--;}
        [self accept:data peer:peer session:session];
    });
}
- (void)session:(MCSession*)s didReceiveStream:(NSInputStream*)stream withName:(NSString*)name fromPeer:(MCPeerID*)peer{[stream close];}
- (void)session:(MCSession*)s didStartReceivingResourceWithName:(NSString*)name fromPeer:(MCPeerID*)peer withProgress:(NSProgress*)progress{[progress cancel];}
- (void)session:(MCSession*)s didFinishReceivingResourceWithName:(NSString*)name fromPeer:(MCPeerID*)peer atURL:(NSURL*)url withError:(NSError*)error{}
@end
