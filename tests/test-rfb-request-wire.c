// SPDX-License-Identifier: GPL-2.0-or-later
#include "../Sources/TV117Request.h"
#include <rfb/rfbclient.h>
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

// Exercise the exact patched LibVNCClient message loop on an in-memory peer.
// Only the iOS decoder is replaced by a one-byte fixture.
static int peer, advances;
static bool enabled = true;
static TV117Request policy = {.ready = true};

static void noRequest(void) {
    unsigned char byte;
    assert(recv(peer, &byte, 1, MSG_DONTWAIT | MSG_PEEK) < 0);
    assert(errno == EAGAIN || errno == EWOULDBLOCK);
}

static rfbBool rectangle(rfbClient *cl, rfbFramebufferUpdateRectHeader *rect) {
    assert(rect->encoding == 50);
    char header[8], body;
    assert(ReadFromRFBServer(cl, header, sizeof(header)) && header[3] == 1);
    noRequest();
    if (tv117MayAdvance(&policy, enabled, cl->tv117SingleRect, cl->tv117NextSent,
                        cl->requestedResize, header[7], 1)) {
        assert(SendIncrementalFramebufferUpdateRequest(cl));
        cl->tv117NextSent = TRUE;
        ++advances;
        unsigned char type;
        assert(recv(peer, &type, 1, MSG_DONTWAIT | MSG_PEEK) == 1);
        assert(type == rfbFramebufferUpdateRequest);
    }
    assert(ReadFromRFBServer(cl, &body, 1) && body == 'x');
    return TRUE;
}

static void update(rfbClient *cl, int count, bool reset, bool raw, int expectedEarly) {
    unsigned char start[] = {0, 0, 0, (unsigned char)count};
    unsigned char h264[] = {0,0,0,0,0,1,0,1,0,0,0,50, 0,0,0,1,0,0,0,(unsigned char)reset,'x'};
    unsigned char image[] = {0,0,0,0,0,1,0,1,0,0,0,0, 1,2,3,4};
    assert(write(peer, start, sizeof(start)) == (ssize_t)sizeof(start));
    for (int i = 0; i < count; ++i) {
        const size_t n = raw ? sizeof(image) : sizeof(h264);
        assert(write(peer, raw ? image : h264, n) == (ssize_t)n);
    }
    advances = 0;
    assert(HandleRFBServerMessage(cl) && advances == expectedEarly);
    unsigned char reply[10];
    const unsigned char wanted[] = {3,1,0,0,0,0,0,1,0,1};
    assert(recv(peer, reply, sizeof(reply), MSG_DONTWAIT) == (ssize_t)sizeof(reply));
    assert(!memcmp(reply, wanted, sizeof(wanted)));
    noRequest();
}

int main(void) {
    int pair[2];
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    peer = pair[1];
    rfbClient *cl = rfbGetClient(8, 3, 4);
    assert(cl);
    cl->sock = pair[0];
    cl->width = cl->height = cl->updateRect.w = cl->updateRect.h = 1;
    cl->updateRect.x = cl->updateRect.y = 0;
    uint32_t pixel = 0;
    cl->frameBuffer = (uint8_t *)&pixel;
    memset(cl->supportedMessages.client2server, 0xff, sizeof(cl->supportedMessages.client2server));
    static rfbClientProtocolExtension ext = {.handleEncoding = rectangle};
    rfbClientRegisterExtension(&ext);
    update(cl, 1, false, false, 1);
    update(cl, 1, false, true, 0); // Raw following early H.264.
    update(cl, 1, true, false, 0);
    update(cl, 2, false, false, 0);
    enabled = false;
    update(cl, 1, false, false, 0);
    enabled = true;
    update(cl, 1, false, false, 1);
    rfbClientCleanup(cl);
    close(peer);
    puts("RFB wire PASS: one request per update, early, raw, reset, multiple, disabled");
}
