// SPDX-License-Identifier: GPL-2.0-or-later
#include <rfb/rfbclient.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#include <assert.h>
#include <errno.h>
#include <stdint.h>
#include <string.h>
#include <stdio.h>

static unsigned completed,bells;
static void bell(rfbClient *cl) { (void)cl; ++bells; }
static void frame(rfbClient *cl) { (void)cl; ++completed; }
static void readAll(int fd,uint8_t *p,size_t n) {
    while (n) {
        ssize_t bytes=read(fd,p,n);
        assert(bytes>0);
        n-=(size_t)bytes;p+=bytes;
    }
}
static void offer(rfbClient *r,int peer,const char *formats,int expected) {
    r->appData.encodingsString=formats;
    assert(SetFormatAndEncodings(r));
    uint8_t prefix[24], enc[4096];
    readAll(peer,prefix,sizeof(prefix));
    assert(prefix[0]==rfbSetPixelFormat && prefix[20]==rfbSetEncodings);
    size_t size=4u*(((unsigned)prefix[22]<<8)|prefix[23]);
    assert(size<=sizeof(enc) && size>=16);
    readAll(peer,enc,size);
    assert(!!r->tv140Offered==expected && r->tv124Offered);
    const uint8_t token[]={0xd4,0x49,0x44,0x31};
    assert((size>=20 && !memcmp(&enc[16],token,4))==expected);
}
int main(void) {
    int pair[2];
    assert(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    struct timeval limit={1,0};
    assert(!setsockopt(pair[1],SOL_SOCKET,SO_RCVTIMEO,&limit,sizeof(limit)));
    rfbClient *r=rfbGetClient(8,3,4);
    assert(r);
    r->sock=pair[0];r->width=320;r->height=480;r->canHandleNewFBSize=TRUE;
    r->FinishedFrameBufferUpdate=frame;
    memset(&r->supportedMessages,0xff,sizeof(r->supportedMessages));
    offer(r,pair[1],"openh264 tvw2 tvsr1 tvp1 tvi1 raw",1);
    r->tv124Active=TRUE;r->tv124Last=38;r->tv118Sent=91;
    uint8_t data[161];
    memset(data,217,160); data[160]=rfbBell;
    r->Bell=bell;
    assert(write(pair[1],data,sizeof(data))==(ssize_t)sizeof(data));
    for(unsigned i=1;i<=160;++i) {
        assert(HandleRFBServerMessage(r));
        assert(r->tv140Seen==i && r->tv124Active && r->tv124Last==38 && r->tv118Sent==91);
    }
    assert(HandleRFBServerMessage(r) && r->tv140Seen==160 && bells==1 && !completed);
    assert(recv(pair[1],data,1,MSG_DONTWAIT)<0 && (errno==EAGAIN || errno==EWOULDBLOCK));
    offer(r,pair[1],"openh264 tvw2 tvsr1 tvp1 raw",0);
    assert(write(pair[1],data,1)==1 && !HandleRFBServerMessage(r));
    close(pair[1]);
    rfbClientCleanup(r);
    puts("PASS negotiated TVI1, 160 consecutive bytes, TVP1 unchanged, no update/reply, opt-out");
}
