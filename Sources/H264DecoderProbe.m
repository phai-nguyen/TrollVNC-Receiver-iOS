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

static int tv102ReceiverCancelled(void *context) {
    BOOL (^cancelled)(void)=(__bridge BOOL (^)(void))context;
    return cancelled&&cancelled();
}

void TVRunH264NetworkSample(NSString *host,uint16_t port,NSString *code,void (^say)(NSString *),
                           BOOL (^cancelled)(void),void (^showFrame)(UIImage *,unsigned),
                           void (^completion)(BOOL,NSString *,UIImage *)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool {
            char token[TV102_ID_BYTES+1]={0};
            TV102Socket wire={.fd=socket(AF_INET,SOCK_STREAM,0),.cancelled=tv102ReceiverCancelled,.context=(__bridge void *)cancelled};
            const char *error=NULL;
            if(!tv102SampleCode(code.UTF8String))error="sample-code";
            else if(wire.fd<0||!tv102Nonblocking(wire.fd))error="socket";
            else if(!tv102Connect(wire,host.UTF8String,port))error="connect";
            else error=tv102ClientHandshake(wire,token,tv102AuthResponse,(void *)code.UTF8String);
            BOOL pass=NO;
            NSString *summary=nil;
            UIImage *preview=nil;
            NSString *sessionID=token[0]?@(token):@"unassigned";
            void (^log)(NSString *)=^(NSString *line){
                if(say)say([NSString stringWithFormat:@"V10.2 RFB50 caseID=%s sessionID=%@ role=A14 %@",TV101_CASE_ID,sessionID,line]);
            };
            if(error) {
                BOOL stopped=cancelled&&cancelled();
                log([NSString stringWithFormat:@"SUMMARY result=%@ reason=%s",stopped?@"CANCELLED":@"FAIL",error]);
                if(stopped)summary=@"Đã dừng bài thử.";
                else if(!strcmp(error,"wrong-code"))summary=@"Mã thử chưa khớp. Xem mã 8 số đang hiện trên A11 và thử Kết nối lại.";
                else summary=[NSString stringWithFormat:@"Không kết nối được phiên mẫu (%s). Kiểm tra IPv4, cổng và màn hình Phát mẫu.",error];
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
            if(wire.fd>=0)close(wire.fd);
            dispatch_async(dispatch_get_main_queue(),^{if(completion)completion(pass,summary,preview);});
        }
    });
}
