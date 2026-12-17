// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AVFoundation/AVFoundation.h>
#import <rfb/rfbclient.h>
#import <dns_sd.h>
#import <stdatomic.h>
#import "TVLAN.h"
#import "TV129PCM.h"

// The Rust runtime owns the listener, network tasks, clock and ALAC worker.
// Only the ALAC worker blocks for output. No audio is carried inside RFB.
typedef int32_t (*TV129Callback)(uintptr_t,uint32_t,uint32_t,uint32_t,const uint8_t *,size_t);
extern int32_t tv129_run(uintptr_t,uint32_t,uint32_t,uint64_t,TV129Callback);

@interface TV129Receiver : NSObject {
    atomic_bool _ended;
    atomic_uint_fast64_t _played;
    unsigned _interface;
    DNSServiceRef _service; // main queue
    void (^_log)(NSString *);
    void (^_state)(NSString *);
    dispatch_queue_t _audio;
    dispatch_semaphore_t _slots;
    AVAudioEngine *_engine;
    AVAudioPlayerNode *_player;
    AVAudioFormat *_format;
    BOOL _active, _stream, _waiting;
    float _gain;
    uint64_t _pcm, _last, _nextReport, _nextRetry;
    unsigned _peak, _timeouts;
}
- (BOOL)start:(rfbClient *)client log:(void (^)(NSString *))log state:(void (^)(NSString *))state;
- (void)stop;
- (void)published:(DNSServiceErrorType)error;
- (void)advertise:(NSString *)records port:(uint16_t)port;
- (void)event:(unsigned)kind value:(unsigned)a aux:(unsigned)b;
- (void)writePCM:(const int16_t *)samples frames:(unsigned)n;
@end

static void DNSSD_API tv129Published(DNSServiceRef ref, DNSServiceFlags flags, DNSServiceErrorType error,
    const char *name, const char *type, const char *domain, void *ctx) {
    [(__bridge TV129Receiver *)ctx published:error];
}

static int32_t tv129Event(uintptr_t ctx,uint32_t kind,uint32_t a,uint32_t b,const uint8_t *data,size_t len);
@implementation TV129Receiver
- (BOOL)start:(rfbClient *)cl log:(void (^)(NSString *))log state:(void (^)(NSString *))state {
    if (!cl || cl->authScheme!=rfbVncAuth || !tvLANSocketOnWiFi(cl->sock) || !cl->desktopName ||
        ![[NSString stringWithUTF8String:cl->desktopName] hasSuffix:@" [TVA2]"]) return NO;
    struct sockaddr_storage local,remote;
    socklen_t n=sizeof(local), m=sizeof(remote);
    struct in_addr own,peer;
    if (getsockname(cl->sock,(struct sockaddr *)&local,&n) ||
        getpeername(cl->sock,(struct sockaddr *)&remote,&m) ||
        !tvLANAddress((struct sockaddr *)&local,&own) || !tvLANAddress((struct sockaddr *)&remote,&peer)) return NO;
    struct ifaddrs *all=NULL;
    if (getifaddrs(&all)) return NO;
    for (struct ifaddrs *it=all;it;it=it->ifa_next) {
        if (it->ifa_addr && it->ifa_addr->sa_family==AF_INET && tvLANInterface(it->ifa_name) &&
            ((struct sockaddr_in *)it->ifa_addr)->sin_addr.s_addr==own.s_addr) {
            _interface=if_nametoindex(it->ifa_name); break;
        }
    }
    freeifaddrs(all);
    if (!_interface) return NO;
    _log=[log copy]; _state=[state copy]; _gain=1;
    _audio=dispatch_queue_create("vn.phai.trollvnc.airplay.output",DISPATCH_QUEUE_SERIAL);
    atomic_init(&_ended,false); atomic_init(&_played,0);
    // Random installation ID, never the phone's physical MAC address.
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    uint64_t device=[[defaults objectForKey:@"airplayDeviceID"] unsignedLongLongValue];
    if (!device) {
        arc4random_buf(&device,sizeof(device));
        device=(device & 0xFCFFFFFFFFFFULL)|0x020000000000ULL;
        [defaults setObject:@(device) forKey:@"airplayDeviceID"];
    }
    _state(@"Đang mở loa AirPlay…");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        // This block retains self until every Rust callback has finished.
        int err=tv129_run((uintptr_t)(__bridge void *)self,ntohl(own.s_addr),ntohl(peer.s_addr),device,tv129Event);
        if (err && !atomic_load(&self->_ended)) {
            self->_log([NSString stringWithFormat:@"v0.3.29 RAOP phase=listenerError code=%d",err]);
            self->_state(@"Không mở được loa AirPlay · Xem nhật ký");
        }
        [self stop];
    });
    return YES;
}
- (void)published:(DNSServiceErrorType)error {
    if (atomic_load(&_ended)) return;
    if (error) {
        _log([NSString stringWithFormat:@"v0.3.29 RAOP phase=bonjourError code=%d",error]);
        _state(@"Lỗi tìm loa · Kiểm tra quyền Mạng cục bộ");
        [self stop];
    } else {
        _log(@"v0.3.29 RAOP phase=published | Loa TrollVNC A14 đã sẵn sàng");
        _state(@"Chọn TrollVNC A14 trong ô phát nhạc trên A11");
    }
}
- (void)advertise:(NSString *)records port:(uint16_t)port {
    if (atomic_load(&_ended)) return;
    NSArray<NSString *> *fields=[records componentsSeparatedByString:@"\n"];
    if (fields.count<2) { [self published:kDNSServiceErr_BadParam]; return; }
    NSMutableData *txt=[NSMutableData data];
    for (NSUInteger i=1;i<fields.count;i++) {
        NSData *v=[fields[i] dataUsingEncoding:NSUTF8StringEncoding];
        if (v.length>255) { [self published:kDNSServiceErr_BadParam]; return; }
        uint8_t size=(uint8_t)v.length; [txt appendBytes:&size length:1]; [txt appendData:v];
    }
    DNSServiceErrorType err=DNSServiceRegister(&_service,kDNSServiceFlagsNoAutoRename,_interface,
        fields.firstObject.UTF8String,"_raop._tcp","local.",NULL,htons(port),(uint16_t)txt.length,txt.bytes,
        tv129Published,(__bridge void *)self);
    if (!err) err=DNSServiceSetDispatchQueue(_service,dispatch_get_main_queue());
    if (err) [self published:err];
}
- (void)stop {
    if (atomic_exchange(&_ended,true)) return;
    dispatch_async(dispatch_get_main_queue(),^{
        if (self->_service) { DNSServiceRefDeallocate(self->_service); self->_service=NULL; }
    });
    dispatch_async(_audio,^{
        [self report:@"stop"];
        [self releaseOutput];
    });
}
- (void)releaseOutput {
    _slots=nil;
    [_player stop]; [_engine stop];
    _player=nil; _engine=nil; _format=nil;
    if (_active) {
        [AVAudioSession.sharedInstance setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:NULL];
        _active=NO;
    }
}
- (BOOL)prepare {
    if (_engine.running) return YES;
    uint64_t now=tvLANNow();
    if (now<_nextRetry) return NO;
    [self releaseOutput];
    NSError *error=nil;
    AVAudioSession *session=AVAudioSession.sharedInstance;
    if ([session setCategory:AVAudioSessionCategoryPlayback error:&error] && [session setActive:YES error:&error]) {
        _active=YES;
        _format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2];
        _engine=[AVAudioEngine new]; _player=[AVAudioPlayerNode new];
        [_engine attachNode:_player];
        if (_format && [_engine.outputNode outputFormatForBus:0].channelCount) {
            [_engine connect:_player to:_engine.mainMixerNode format:_format];
            [_engine prepare];
            if ([_engine startAndReturnError:&error]) {
                _slots=dispatch_semaphore_create(5);
                _player.volume=_gain;
                _nextRetry=0;
                _log([NSString stringWithFormat:@"v0.3.29 RAOP phase=output route=%@ latencyMs=%.1f",
                    session.currentRoute.outputs.firstObject.portType,session.outputLatency*1000]);
                return YES;
            }
        }
    }
    [self releaseOutput];
    _nextRetry=now+2000000;
    _log([NSString stringWithFormat:@"v0.3.29 RAOP phase=outputError code=%ld",(long)error.code]);
    _state(@"Đã nhận tiếng · Chưa mở được loa");
    return NO;
}
- (void)report:(NSString *)phase {
    uint64_t played=atomic_load(&_played);
    _log([NSString stringWithFormat:@"v0.3.29 RAOP phase=%@ pcmFrames=%llu playedFrames=%llu peak=%u gain=%.3f stalls=%u",
          phase,_pcm,played,_peak,_gain,_timeouts]);
}
- (void)event:(unsigned)kind value:(unsigned)a aux:(unsigned)b {
    if (atomic_load(&_ended)) return;
    uint64_t now=tvLANNow();
    switch(kind) {
        case 0:
            if (!_stream) return;
            if (now>=_nextReport) {
                [self report:@"stats"];
                if (_last && now-_last<1000000 && _engine.running) {
                    if (_gain==0) _state(@"AirPlay · A11 đang tắt tiếng");
                    else if (!_peak) _state(@"AirPlay · Mẫu tiếng đang im lặng");
                    else if (atomic_load(&_played)) _state(@"AirPlay · Đang phát trên A14");
                }
                _peak=0; _nextReport=now+2000000;
            }
            if (_last && now-_last>1500000 && !_waiting) {
                _waiting=YES; _state(@"AirPlay · Đang chờ âm thanh");
            }
            break;
        case 2:
            _stream=YES; _waiting=YES; _last=0; _nextReport=now+1000000;
            _pcm=0; atomic_store(&_played,0); _peak=0; _timeouts=0;
            _log([NSString stringWithFormat:@"v0.3.29 RAOP phase=setup codec=ALAC rate=%u channels=%u",a,b]);
            _state(@"AirPlay · Đã kết nối, chờ tiếng");
            break;
        case 3:
            _gain=a/65535.f; _player.volume=_gain;
            break;
        case 5:
            _slots=dispatch_semaphore_create(5);
            [_player stop];
            _last=0; _peak=0; _waiting=YES;
            _state(@"AirPlay · Chờ phát tiếp");
            [self report:@"flush"]; break;
        case 6:
            [self report:@"end"]; _stream=NO; _gain=1;
            [self releaseOutput];
            _state(@"AirPlay · Chờ A11 chọn lại loa"); break;
    }
}
- (void)writePCM:(const int16_t *)samples frames:(unsigned)n {
    __block dispatch_semaphore_t gate=nil;
    dispatch_sync(_audio,^{
        if (atomic_load(&self->_ended)) return;
        self->_pcm+=n;
        if ([self prepare]) gate=self->_slots;
    });
    if (!gate) return;
    // Wait only on the dedicated sink thread. Release even on interruption.
    BOOL stalled=dispatch_semaphore_wait(gate,dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC))!=0;
    dispatch_sync(_audio,^{
        if (atomic_load(&self->_ended) || self->_slots!=gate) return;
        if (stalled) { self->_timeouts++; [self releaseOutput]; return; }
        AVAudioPCMBuffer *buf=[[AVAudioPCMBuffer alloc] initWithPCMFormat:self->_format frameCapacity:n];
        if (!buf) {dispatch_semaphore_signal(gate);return;}
        buf.frameLength=n;
        unsigned peak=tv129Split(samples,n,buf.floatChannelData[0],buf.floatChannelData[1]);
        if (peak>self->_peak) self->_peak=peak;
        self->_last=tvLANNow(); self->_waiting=NO;
        __weak typeof(self) weak=self;
        [self->_player scheduleBuffer:buf completionCallbackType:AVAudioPlayerNodeCompletionDataPlayedBack
            completionHandler:^(AVAudioPlayerNodeCompletionCallbackType type) {
                typeof(self) s=weak;
                if (s) dispatch_async(s->_audio,^{
                    if (gate==s->_slots && !atomic_load(&s->_ended) && type==AVAudioPlayerNodeCompletionDataPlayedBack)
                        atomic_fetch_add(&s->_played,n);
                });
                dispatch_semaphore_signal(gate);
            }];
        if (!self->_player.playing) [self->_player play];
    });
}
- (int32_t)handle:(uint32_t)kind a:(uint32_t)a b:(uint32_t)b data:(const uint8_t *)data size:(size_t)len {
    if (atomic_load(&_ended)) return 0;
    if (kind==1) {
        NSString *records=[[NSString alloc] initWithBytes:data length:len encoding:NSUTF8StringEncoding];
        dispatch_async(dispatch_get_main_queue(),^{[self advertise:records port:(uint16_t)a];});
    } else if (kind==4) {
        if (data && tv129Valid(len)) [self writePCM:(const int16_t *)data frames:(unsigned)(len/4)];
    } else {
        dispatch_async(_audio,^{[self event:kind value:a aux:b];});
    }
    return !atomic_load(&_ended);
}
@end
static int32_t tv129Event(uintptr_t ctx,uint32_t kind,uint32_t a,uint32_t b,const uint8_t *data,size_t len) {
    @autoreleasepool {
        TV129Receiver *s=(__bridge TV129Receiver *)(void *)ctx;
        return [s handle:kind a:a b:b data:data size:len];
    }
}
