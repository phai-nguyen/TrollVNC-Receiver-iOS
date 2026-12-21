// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AVFoundation/AVFoundation.h>
#import <rfb/rfbclient.h>
#import <dns_sd.h>
#import <stdatomic.h>
#import "TVLAN.h"
#import "TV130Ring.h"
#import "TV132Probe.h"

// The source block retains only this storage, never the engine or receiver.
// A route restart creates new storage so late callbacks cannot read new PCM.
@interface TV130Storage : NSObject {
@public
    TV130Ring ring;
    TV132Probe probe;
}
@end
@implementation TV130Storage
@end

// The Rust runtime owns the listener, network tasks, clock and ALAC worker.
// Only the ALAC worker blocks for output. No audio is carried inside RFB.
typedef int32_t (*TV129Callback)(uintptr_t,uint32_t,uint32_t,uint32_t,const uint8_t *,size_t);
extern int32_t tv129_run(uintptr_t,uint32_t,uint32_t,uint64_t,uint32_t,TV129Callback);

// Mirrors the four segment indices and the Rust bridge's per-session policy.
typedef NS_ENUM(uint32_t, TV134AudioMode) {
    TV134Sync=0, TV134Fast450=1, TV134Game250=2, TV135Game150=3
};
static inline NSString *tv134ModeName(TV134AudioMode mode) {
    if (mode==TV135Game150) return @"game150";
    return mode==TV134Game250 ? @"game250" : mode==TV134Fast450 ? @"fast450" : @"sync";
}

@interface TV129Receiver : NSObject {
    atomic_bool _ended;
    uint64_t _rendered, _missing, _underruns, _priming, _discarded;
    uint64_t _reportAt, _renderAt, _setupAt;
    unsigned _backlogMs, _packetDrops, _lost, _decodeErrors, _flushes;
    uint64_t _releaseAt;
    unsigned _replies, _late, _lostAtNetwork;
    unsigned _gapFilled, _gapRetries, _trimSilenceFrames;
    unsigned _interface;
    DNSServiceRef _service; // main queue
    void (^_log)(NSString *);
    void (^_state)(NSString *);
    dispatch_queue_t _audio;
    TV130Storage *_storage;
    AVAudioEngine *_engine;
    AVAudioSourceNode *_source;
    AVAudioFormat *_format;
    BOOL _active, _stream, _waiting;
    float _gain;
    uint64_t _pcm, _last, _nextReport, _nextRetry;
    unsigned _peak, _timeouts;
}
@property(nonatomic) TV134AudioMode audioPolicy;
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
    atomic_init(&_ended,false);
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
        int err=tv129_run((uintptr_t)(__bridge void *)self,ntohl(own.s_addr),ntohl(peer.s_addr),device,self.audioPolicy,tv129Event);
        if (err && !atomic_load(&self->_ended)) {
            self->_log([NSString stringWithFormat:@"v0.3.37 RAOP phase=listenerError code=%d",err]);
            self->_state(@"Không mở được loa AirPlay · Xem nhật ký");
        }
        [self stop];
    });
    return YES;
}
- (void)published:(DNSServiceErrorType)error {
    if (atomic_load(&_ended)) return;
    if (error) {
        _log([NSString stringWithFormat:@"v0.3.37 RAOP phase=bonjourError code=%d",error]);
        _state(@"Lỗi tìm loa · Kiểm tra quyền Mạng cục bộ");
        [self stop];
    } else {
        _log(@"v0.3.37 RAOP phase=published | Loa TrollVNC A14 đã sẵn sàng");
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
    [_engine stop];
    if (_storage) {
        TV130Ring *q=&_storage->ring;
        _rendered+=atomic_load(&q->rendered);
        _underruns+=atomic_load(&q->underruns);
        _missing+=atomic_load(&q->missing);
        _priming+=atomic_load(&q->priming);
        _discarded+=tv130Queued(q);
    }
    _source=nil; _engine=nil; _format=nil; _storage=nil;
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
        _engine=[AVAudioEngine new];
        if (_format && [_engine.outputNode outputFormatForBus:0].channelCount) {
            TV130Storage *storage=[TV130Storage new];
            if (self.audioPolicy==TV135Game150) tv135InitAdaptive(&storage->ring);
            else tv134InitRing(&storage->ring,self.audioPolicy==TV134Game250);
            tv132Init(&storage->probe);
            tv132Arm(&storage->probe,_releaseAt);
            _storage=storage;
            _source=[[AVAudioSourceNode alloc] initWithFormat:_format
                renderBlock:^OSStatus(BOOL *silent, const AudioTimeStamp *time,
                                      AVAudioFrameCount frames, AudioBufferList *data) {
                (void)time;
                if (!frames) return 0;
                if (!data || data->mNumberBuffers!=2) return -50;
                AudioBuffer *ch=data->mBuffers;
                for (int i=0;i<2;i++) {
                    if (!ch[i].mData || ch[i].mNumberChannels!=1 ||
                        ch[i].mDataByteSize<frames*sizeof(float)) return -50;
                }
                TV132Tokens t=tv132Read(&storage->probe);
                unsigned copied=tv130Pull(&storage->ring,ch[0].mData,ch[1].mData,frames);
                if (copied && ((t.pull|t.signal)&TV132_PENDING))
                    tv132Observe(&storage->probe,t,ch[0].mData,ch[1].mData,copied,tvLANNow());
                if (silent) *silent=(copied==0);
                return 0;
            }];
            [_engine attachNode:_source];
            [_engine connect:_source to:_engine.mainMixerNode format:_format];
            _engine.mainMixerNode.outputVolume=_gain;
            [_engine prepare];
            if ([_engine startAndReturnError:&error]) {
                _nextRetry=0;
                _reportAt=tvLANNow(); _renderAt=_rendered;
                _log([NSString stringWithFormat:@"v0.3.37 RAOP phase=output mode=pull route=%@ latencyMs=%.1f ioMs=%.1f hwHz=%.0f setupMs=%.1f pcmLimitMs=%.0f",
                    session.currentRoute.outputs.firstObject.portType,session.outputLatency*1000,
                    session.IOBufferDuration*1000,session.sampleRate,(_reportAt-_setupAt)/1000.,storage->ring.limit/44.1]);
                return YES;
            }
        }
    }
    [self releaseOutput];
    _nextRetry=now+2000000;
    _log([NSString stringWithFormat:@"v0.3.37 RAOP phase=outputError code=%ld",(long)error.code]);
    _state(@"Đã nhận tiếng · Chưa mở được loa");
    return NO;
}
- (void)report:(NSString *)phase {
    TV130Ring *q=_storage?&_storage->ring:NULL;
    uint64_t now=tvLANNow(), rendered=_rendered+(q?atomic_load(&q->rendered):0);
    uint64_t underruns=_underruns+(q?atomic_load(&q->underruns):0);
    uint64_t missing=_missing+(q?atomic_load(&q->missing):0);
    uint64_t priming=_priming+(q?atomic_load(&q->priming):0);
    TV132Tokens observed=_storage ? tv132Read(&_storage->probe) : (TV132Tokens){0};
    double pcmMs=q?tv130Queued(q)/44.1:0.;
    NSString *adaptation=@"";
    if (q && q->adaptive) {
        unsigned level=atomic_load(&q->level);
        TV136Recovery *c=&q->recovery;
        unsigned estimate=(uint32_t)atomic_load(&c->snapshot);
        adaptation=[NSString stringWithFormat:@" adaptiveLevel=%u boosts=%u rePrimeMs=%.0f pcmLimitMs=%.0f controlQueueMs=%u catchupPct=%u recoveryStarts=%u recoveredMs=%.1f gapFilled=%u gapRetries=%u trimSilenceMs=%.1f",
            level,atomic_load(&q->boosts),(1+level)*TV130Prime/44.1,(q->limit+level*TV130Prime)/44.1,
            estimate,atomic_load(&c->speed),atomic_load(&c->starts),atomic_load(&c->saved)/44.1,
            _gapFilled,_gapRetries,_trimSilenceFrames/44.1];
    }
    double rate=_reportAt && now>_reportAt ? (rendered-_renderAt)*1000000./(now-_reportAt) : 0;
    _log([NSString stringWithFormat:@"v0.3.37 RAOP phase=%@ pcmFrames=%llu renderedFrames=%llu renderRate=%.0f pcmQueueMs=%.1f alacQueueMs=%u underruns=%llu missingFrames=%llu primingFrames=%llu discardedPCM=%llu packetDrops=%u lostPackets=%u decodeErrors=%u flushes=%u peak=%u gain=%.3f stalls=%u resendReplies=%u latePackets=%u releaseToPullMs=%.1f releaseToSignalMs=%.1f bufferedEstimateMs=%.1f%@",
          phase,_pcm,rendered,rate,pcmMs,_backlogMs,underruns,missing,priming,
          _discarded,_packetDrops,_lost,_decodeErrors,_flushes,_peak,_gain,_timeouts,_replies,_late,
          tv132Since(observed.pull,_releaseAt),tv132Since(observed.signal,_releaseAt),pcmMs+_backlogMs,adaptation]);
    _reportAt=now; _renderAt=rendered;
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
                    else if (_storage && atomic_load(&_storage->ring.rendered)) _state(@"AirPlay · Đang phát trên A14");
                }
                _peak=0; _nextReport=now+2000000;
            }
            if (_last && now-_last>1500000 && !_waiting) {
                _waiting=YES; _state(@"AirPlay · Đang chờ âm thanh");
            }
            break;
        case 2:
            _stream=YES; _waiting=YES; _last=0; _nextReport=now+1000000;
            if (_storage) [self releaseOutput];
            _setupAt=now; _releaseAt=0; _replies=_late=_lostAtNetwork=0;
            _rendered=_underruns=_missing=_priming=_discarded=_reportAt=_renderAt=0;
            _backlogMs=_packetDrops=_lost=_decodeErrors=_flushes=0;
            _gapFilled=_gapRetries=_trimSilenceFrames=0;
            _pcm=0; _peak=0; _timeouts=0;
            _log([NSString stringWithFormat:@"v0.3.37 RAOP phase=setup codec=ALAC rate=%u channels=%u mode=%@",a,b,tv134ModeName(self.audioPolicy)]);
            _state(@"AirPlay · Đã kết nối, chờ tiếng");
            // SETUP is delivered on the serial output queue. Warm only an
            // active game stream, never the listener or a VNC-only session.
            // No samples are consumed until the ring has primed after release.
            if (self.audioPolicy==TV134Game250 || self.audioPolicy==TV135Game150) {
                _nextRetry=0;
                if (![self prepare]) _nextRetry=0; // one immediate retry on first PCM
            }
            break;
        case 3:
            _gain=a/65535.f; _engine.mainMixerNode.outputVolume=_gain;
            break;
        case 5:
            if (_storage) {
                _discarded+=tv130Queued(&_storage->ring);
                tv130Flush(&_storage->ring);
            }
            _flushes++;
            _backlogMs=0;
            _last=0; _peak=0; _waiting=YES;
            _state(@"AirPlay · Chờ phát tiếp");
            [self report:@"flush"];
            _releaseAt=0;
            if (_storage) tv132Arm(&_storage->probe,0);
            break;
        case 10:
            // The decoder sends cumulative diagnostics (7,8) then network (10)
            // in order on this queue. Ignore resets and pre-release reports.
            if (_storage && _releaseAt && self.audioPolicy==TV135Game150) {
                tv135Network(&_storage->ring,a>=_replies?a-_replies:0,
                             b>=_late?b-_late:0,_lost>=_lostAtNetwork?_lost-_lostAtNetwork:0);
                tv136Backlog(&_storage->ring,_backlogMs);
            }
            _replies=a; _late=b; _lostAtNetwork=_lost;
            break;
        case 11: _gapFilled=a; _gapRetries=b; break;
        case 12: _trimSilenceFrames=a; break;
        case 7: _backlogMs=a; _packetDrops=b; break;
        case 8: _lost=a; _decodeErrors=b; break;
        case 6:
            [self report:@"end"]; _stream=NO; _gain=1;
            [self releaseOutput];
            _state(@"AirPlay · Chờ A11 chọn lại loa"); break;
    }
}
- (void)writePCM:(const int16_t *)samples frames:(unsigned)n {
    // Only the dedicated ALAC thread may wait. Keep the control queue
    // responsive and never wait for a speaker-completion callback.
    __block TV130Storage *storage=nil;
    __block BOOL done=NO;
    dispatch_sync(_audio,^{
        if (atomic_load(&self->_ended) || !self->_stream) return;
        self->_pcm+=n;
        if (![self prepare]) { self->_discarded+=n; return; }
        storage=self->_storage;
        done=tv130Push(&storage->ring,samples,n,&self->_peak);
        if (done) { self->_last=tvLANNow(); self->_waiting=NO; }
    });
    if (!storage || done) return;
    uint64_t deadline=tvLANNow()+250000;
    do {
        struct timespec delay={0,3000000};
        nanosleep(&delay,NULL);
        if (atomic_load(&_ended)) return;
        if (tv130Queued(&storage->ring)+n>tv135Limit(&storage->ring) && tvLANNow()<deadline) continue;
        dispatch_sync(_audio,^{
            if (self->_storage!=storage || atomic_load(&self->_ended)) { done=YES; return; }
            if (tv130Push(&storage->ring,samples,n,&self->_peak)) {
                self->_last=tvLANNow(); self->_waiting=NO; done=YES;
            } else if (tvLANNow()>=deadline) {
                self->_timeouts++; self->_discarded+=n;
                [self report:@"outputStall"]; [self releaseOutput]; done=YES;
            }
        });
    } while (!done);
}
- (int32_t)handle:(uint32_t)kind a:(uint32_t)a b:(uint32_t)b data:(const uint8_t *)data size:(size_t)len {
    if (atomic_load(&_ended)) return 0;
    if (kind==1) {
        NSString *records=[[NSString alloc] initWithBytes:data length:len encoding:NSUTF8StringEncoding];
        dispatch_async(dispatch_get_main_queue(),^{[self advertise:records port:(uint16_t)a];});
    } else if (kind==9 && data && len && len<1024) {
        // Copy the worker-owned string before returning to Rust. This block
        // precedes its first synchronous writePCM on the same serial queue.
        uint64_t released=tvLANNow();
        NSString *note=[[NSString alloc] initWithBytes:data length:len encoding:NSUTF8StringEncoding];
        dispatch_async(_audio,^{
            if (atomic_load(&self->_ended) || !self->_stream) return;
            self->_releaseAt=released;
            if (self->_storage) tv132Arm(&self->_storage->probe,released);
            self->_log([NSString stringWithFormat:@"v0.3.37 RAOP phase=start %@ flushes=%u",note,self->_flushes]);
        });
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
