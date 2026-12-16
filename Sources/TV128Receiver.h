// SPDX-License-Identifier: GPL-2.0-only
#pragma once
#import <AVFoundation/AVFoundation.h>
#import <rfb/rfbclient.h>
#import <fcntl.h>
#import "TVLAN.h"
#import "TV128Wire.h"
#import "TV128Crypto.h"
#import "TV128Queue.h"

// The RFB reader writes one offer. All decryption, playback and cleanup are
// off the video/input path. The UDP endpoint has the lifetime of this session.
@interface TV128Receiver : NSObject {
    dispatch_queue_t _audio;
    dispatch_source_t _reader, _watchdog;
    SecKeyRef _priv;
    uint8_t _token[16];
    struct in_addr _peer;
    TV128Sequence _rx;
    TV128Queue _queue;
    AVAudioEngine *_engine;
    AVAudioPlayerNode *_player;
    AVAudioFormat *_format;
    void (^_log)(NSString *);
    BOOL _stopped, _active;
    unsigned _packets, _peak, _resets;
    uint64_t _reportAt, _retryAt;
}
- (BOOL)registerClient:(rfbClient *)cl log:(void (^)(NSString *))log;
- (void)stop;
@end

@implementation TV128Receiver
- (void)dealloc {
    if (_priv) CFRelease(_priv);
}
- (BOOL)registerClient:(rfbClient *)cl log:(void (^)(NSString *))log {
    if (!cl || cl->authScheme!=rfbVncAuth || !cl->desktopName ||
        ![[NSString stringWithUTF8String:cl->desktopName] hasSuffix:@" [TVA1]"] ||
        !tvLANSocketOnWiFi(cl->sock)) return NO;
    struct sockaddr_storage local,remote;
    socklen_t n=sizeof(local), m=sizeof(remote);
    struct sockaddr_in a={.sin_len=sizeof(a),.sin_family=AF_INET};
    if (getsockname(cl->sock,(struct sockaddr *)&local,&n) ||
        getpeername(cl->sock,(struct sockaddr *)&remote,&m) ||
        !tvLANAddress((struct sockaddr *)&local,&a.sin_addr) ||
        !tvLANAddress((struct sockaddr *)&remote,&_peer)) return NO;
    NSData *pub=nil;
    _priv=tv128NewKey(&pub);
    if (!_priv || SecRandomCopyBytes(kSecRandomDefault,sizeof(_token),_token)!=errSecSuccess) return NO;
    int fd=socket(AF_INET,SOCK_DGRAM,0);
    if (fd<0) return NO;
    n=sizeof(a);
    if (fcntl(fd,F_SETFL,O_NONBLOCK)<0 || bind(fd,(struct sockaddr *)&a,sizeof(a)) ||
        getsockname(fd,(struct sockaddr *)&a,&n) || ntohs(a.sin_port)<1024) {
        close(fd);
        return NO;
    }
    uint8_t offer[TV128OfferSize];
    tv128Offer(offer,ntohs(a.sin_port),pub.bytes,_token);
    if (!WriteToRFBServer(cl,(const char *)offer,sizeof(offer))) {
        close(fd);
        return NO;
    }
    _log=[log copy];
    _audio=dispatch_queue_create("vn.phai.trollvnc.audio",DISPATCH_QUEUE_SERIAL);
    _reader=dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,fd,0,_audio);
    _watchdog=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,_audio);
    __weak typeof(self) weakSelf=self;
    dispatch_source_set_event_handler(_reader,^{ [weakSelf drain:fd]; });
    dispatch_source_set_cancel_handler(_reader,^{ close(fd); });
    dispatch_source_set_timer(_watchdog,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/2),
                              NSEC_PER_SEC/2,50*NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_watchdog,^{
        typeof(self) s=weakSelf;
        if (s && s->_queue.last && tvLANNow()-s->_queue.last>1000000) [s releaseOutput];
    });
    dispatch_resume(_reader);
    dispatch_resume(_watchdog);
    _log(@"v0.3.28 TVA1 phase=offer | Đã sẵn sàng nhận tiếng. Chọn loa trên A11.");
    return YES;
}
- (void)releaseOutput {
    tv128Clear(&_queue);
    [_player stop];
    [_engine stop];
    _player=nil;
    _engine=nil;
    _format=nil;
    if (_active) {
        [AVAudioSession.sharedInstance setActive:NO
            withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:NULL];
        _active=NO;
    }
}
- (BOOL)prepareOutput:(uint64_t)now {
    if (_engine.running) return YES;
    if (now<_retryAt) return NO;
    [self releaseOutput];
    NSError *error=nil;
    AVAudioSession *session=AVAudioSession.sharedInstance;
    if ([session setCategory:AVAudioSessionCategoryPlayback error:&error] &&
        [session setActive:YES error:&error]) {
        _active=YES;
        _format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:TV128Rate channels:1];
        _engine=[AVAudioEngine new];
        _player=[AVAudioPlayerNode new];
        [_engine attachNode:_player];
        if ([_engine.outputNode outputFormatForBus:0].channelCount>0) {
            [_engine connect:_player to:_engine.mainMixerNode format:_format];
            [_engine prepare];
            if ([_engine startAndReturnError:&error]) return YES;
        }
    }
    [self releaseOutput];
    _retryAt=now+2000000;
    _log([NSString stringWithFormat:@"v0.3.28 TVA1 phase=outputError | %@",error.localizedDescription?:@"Chưa có đầu ra âm thanh"]);
    return NO;
}
- (void)play:(NSData *)data {
    unsigned oldMode=_rx.mode;
    if (!tv128Read(data.bytes,data.length,_token,&_rx)) return;
    if (_rx.mode!=oldMode) {
        _log([NSString stringWithFormat:@"v0.3.28 TVA1 phase=mode mode=%u | %@",_rx.mode,
            _rx.mode==2?@"Cả hai":(_rx.mode==1?@"Chỉ A14":@"Dừng phát tiếng")]);
    }
    if (!_rx.mode) { [self releaseOutput]; return; }
    uint64_t now=tvLANNow();
    if (![self prepareOutput:now]) return;
    AVAudioPCMBuffer *buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:_format frameCapacity:TV128Frames];
    if (!buffer) return;
    buffer.frameLength=TV128Frames;
    const uint8_t *p=(const uint8_t *)data.bytes+TV128Header;
    float *out=buffer.floatChannelData[0];
    for (int i=0;i<TV128Frames;i++) {
        int16_t sample;
        memcpy(&sample,p+2*i,sizeof(sample));
        out[i]=sample/32768.f;
        unsigned level=abs((int)sample);
        if (level>_peak) _peak=level;
    }
    int action=tv128Enqueue(&_queue,now);
    if (action==TV128Reset) { [_player stop]; _resets++; }
    unsigned generation=_queue.generation;
    dispatch_queue_t audio=_audio;
    __weak typeof(self) weakSelf=self;
    [_player scheduleBuffer:buffer completionHandler:^{
        dispatch_async(audio,^{
            typeof(self) s=weakSelf;
            if (s) tv128Consumed(&s->_queue,generation);
        });
    }];
    if (action==TV128Start) [_player play];
    _packets++;
    if (!_reportAt) _reportAt=now+1000000;
    if (now>=_reportAt) {
        _log([NSString stringWithFormat:@"v0.3.28 TVA1 phase=play mode=%u packets=%u missing=%llu peak=%u resets=%u | %@",
            _rx.mode,_packets,(unsigned long long)_rx.missing,_peak,_resets,
            _peak?@"Có tín hiệu tiếng":@"Âm thanh nhận được đang im lặng"]);
        _peak=0;
        _reportAt=now+5000000;
    }
}
- (void)drain:(int)fd {
    for (unsigned i=0;i<10 && !_stopped;i++) {
        uint8_t buf[1201];
        struct sockaddr_in from={0};
        socklen_t len=sizeof(from);
        ssize_t n=recvfrom(fd,buf,sizeof(buf),0,(struct sockaddr *)&from,&len);
        if (n<0) return;
        if (n<=TV128PacketSize || n>1200 || from.sin_addr.s_addr!=_peer.s_addr) continue;
        @autoreleasepool {
            NSData *packet=tv128Open(_priv,[NSData dataWithBytes:buf length:n]);
            if (packet) [self play:packet];
        }
    }
}
- (void)stop {
    if (!_audio) return;
    dispatch_async(_audio,^{
        if (self->_stopped) return;
        self->_stopped=YES;
        dispatch_source_cancel(self->_reader);
        dispatch_source_cancel(self->_watchdog);
        [self releaseOutput];
        self->_log([NSString stringWithFormat:@"v0.3.28 TVA1 phase=stop packets=%u missing=%llu resets=%u",
            self->_packets,(unsigned long long)self->_rx.missing,self->_resets]);
    });
}
@end
