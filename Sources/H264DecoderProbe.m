// SPDX-License-Identifier: GPL-2.0-only
#import "H264DecoderProbe.h"
#import "TV101Offline.inc"
void TVRunH264DecoderProbe(void (^log)(NSString *), BOOL (^cancelled)(void), void (^completion)(BOOL,NSString *,UIImage *)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        @autoreleasepool {
            UIImage *preview=nil;NSString *summary=nil;
            BOOL pass=TV101RunFixture(@"A14",log,cancelled,&preview,&summary,nil,nil,nil);
            dispatch_async(dispatch_get_main_queue(),^{if(completion)completion(pass,summary,preview);});
        }
    });
}

#import "TV102SampleAuth.inc"
#import "TV103TLS.inc"
#import "TV103Finish.h"
#import "TV105Password.inc"

static int tv102ReceiverCancelled(void *context) {
    BOOL (^cancelled)(void)=(__bridge BOOL (^)(void))context;
    return cancelled&&cancelled();
}

void TVRunH264NetworkSample(NSString *host,uint16_t port,NSString *code,BOOL secure,BOOL runtime,BOOL live,void (^say)(NSString *),
                           BOOL (^cancelled)(void),void (^showFrame)(UIImage *,unsigned),
                           BOOL (^renderFrame)(CVPixelBufferRef,unsigned),
                           void (^completion)(BOOL,NSString *,UIImage *)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool {
            char token[TV102_ID_BYTES+1]={0};
            TV103TLS *tls=nil;
            TV102Socket wire={.runtime=runtime,.live=live,.fd=secure?-1:socket(AF_INET,SOCK_STREAM,0),.cancelled=tv102ReceiverCancelled,.context=(__bridge void *)cancelled};
            const char *error=NULL;
            NSData *key=live?tv105PasswordKey(code):secure?tv103Key(code):nil;
            NSString *inner=secure&&key?tv103InnerCode(key):code;
            if(runtime&&!secure)error="tls-required";
            else if(secure){
                if(!key)error="tls-password";
                else{
                    tls=tv103Connect(host,port,key,cancelled);
                    if(!tls||![tls ready:tv102Milliseconds()+5000])error="tls-handshake";
                    else{wire.io=tv103IO;wire.ioContext=(__bridge void *)tls;
                        error=tv102ClientHandshake(wire,token,tv102AuthResponse,(void *)inner.UTF8String);}
                }
            }else if(!tv102SampleCode(code.UTF8String))error="sample-code";
            else if(wire.fd<0||!tv102Nonblocking(wire.fd))error="socket";
            else if(!tv102Connect(wire,host.UTF8String,port))error="connect";
            else error=tv102ClientHandshake(wire,token,tv102AuthResponse,(void *)code.UTF8String);
            BOOL pass=NO;
            NSString *summary=nil;
            UIImage *preview=nil;
            NSString *sessionID=token[0]?@(token):@"unassigned";
            void (^log)(NSString *)=^(NSString *line){
                if(secure)line=[line stringByReplacingOccurrencesOfString:@"network=RFB3.8-TCP" withString:@"network=RFB3.8-TLS"];
                if(say)say([NSString stringWithFormat:@"%@ RFB50 caseID=%s sessionID=%@ role=A14 %@",live?@"V10.5":runtime?@"V10.4":@"V10.2",live?TV105_CASE:runtime?TV104Case:TV101_CASE_ID,sessionID,line]);
            };
            if(secure)log([NSString stringWithFormat:@"TLS_STATUS testCaseID=%s ready=%d version=%@ cipher=%@ auth=%@ detail=%@",live?TV105_CASE:runtime?TV104Case:"TVNC-TLS50-001",!error,!error?@"TLS1.2":@"unverified",!error?@"0x00a8":@"unverified",live?@"password-PSK":@"PSK256",tls.failure?:@"none"]);
            if(error) {
                BOOL stopped=cancelled&&cancelled();
                log([NSString stringWithFormat:@"SUMMARY result=%@ reason=%s",stopped?@"CANCELLED":@"FAIL",error]);
                if(stopped)summary=@"Đã dừng bài thử.";
                else if(live)summary=@"Chưa kết nối được. Kiểm tra mật khẩu anh đặt và màn hình Chia sẻ trực tiếp trên A11.";
                else if(!strcmp(error,"wrong-code"))summary=@"Mã thử chưa khớp. Xem mã 8 số đang hiện trên A11 và thử Kết nối lại.";
                else summary=[NSString stringWithFormat:@"Không kết nối được phiên mẫu (%s). Kiểm tra IPv4, cổng và màn hình Phát mẫu.",error];
            } else if(runtime) {
                log(live?@"NEGOTIATED requestedEncoding=50 input=disabled source=replaykit-app":@"NEGOTIATED requestedEncoding=50 input=disabled source=synthetic-runtime");
                int64_t deadline=tv102Milliseconds()+(live?60000:30000);
                pass=TV101RunSample(@"A14",log,cancelled,&preview,&summary,live?TV105FramesLimit:TV104Frames,
                    ^NSData *(NSData *unused,unsigned index){
                        uint8_t header[TV104HeaderBytes];
                        uint32_t length=0,flags=0;
                        if(!tv102RequestUpdate(wire,index,deadline)||
                            !tv102Read(wire,header,sizeof(header),deadline)||
                            !tv104ReadHeader(header,&length,&flags))return nil;
                        NSMutableData *packet=[NSMutableData dataWithLength:sizeof(header)+length];
                        memcpy(packet.mutableBytes,header,sizeof(header));
                        if(!tv102Read(wire,(uint8_t *)packet.mutableBytes+sizeof(header),length,deadline))return nil;
                        if(index==0)log(@"FIRST_UPDATE encoding=50");
                        return packet;
                    },nil,nil,renderFrame,
                    ^BOOL(unsigned count,uint64_t bytes,const uint8_t *digest){
                        return tv104Finish(wire,0,count,bytes,digest,tv102Milliseconds()+5000);
                    });
            } else {
                log(@"NEGOTIATED requestedEncoding=50 input=disabled");
                int64_t deadline=tv102Milliseconds()+20000;
                pass=TV101RunFixture(@"A14",log,cancelled,&preview,&summary,^NSData *(NSData *expected,unsigned index){
                    uint8_t header[24];
                    if(!tv102RequestUpdate(wire,index,deadline)||!tv102Read(wire,header,sizeof(header),deadline)||
                        memcmp(header,expected.bytes,sizeof(header)))return nil;
                    NSMutableData *packet=[NSMutableData dataWithLength:expected.length];
                    memcpy(packet.mutableBytes,header,sizeof(header));
                    if(!tv102Read(wire,(uint8_t *)packet.mutableBytes+sizeof(header),expected.length-sizeof(header),deadline))return nil;
                    if(index==0)log(@"FIRST_UPDATE encoding=50");
                    return packet;
                },^BOOL{
                    if(secure){
                    BOOL match=tv103FinishClient(wire,tv102Milliseconds()+5000);
                    log([NSString stringWithFormat:@"END verified=%d presented=unknown",match]);return match;
                }
                int64_t end=tv102Milliseconds()+2000;
                    while(tv102Wait(wire,POLLIN,end)) {
                        uint8_t byte;
                        ssize_t got=recv(wire.fd,&byte,1,0);
                        if(got>=0)return got==0;
                        if(errno!=EINTR&&errno!=EAGAIN&&errno!=EWOULDBLOCK)return NO;
                    }
                    return NO;
                },showFrame);
            }
            [tls close];
            if(secure)log([NSString stringWithFormat:@"TLS_RESULT pass=%d protection=TLS1.2-PSK",pass]);
            if(wire.fd>=0)close(wire.fd);
            dispatch_async(dispatch_get_main_queue(),^{if(completion)completion(pass,summary,preview);});
        }
    });
}
