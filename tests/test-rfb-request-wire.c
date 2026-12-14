// SPDX-License-Identifier: GPL-2.0-or-later
#include "../Sources/TV120Body.h"
#include "../Sources/TV121Input.h"
#include "../Sources/TV122Marker.h"
#include "../Sources/TV124Push.h"
#include <pthread.h>
#include <arpa/inet.h>
#include <rfb/rfbclient.h>
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

// Exercise the exact patched LibVNCClient message loop on an in-memory peer.
// Only the iOS decoder is replaced by a one-byte fixture.
static int peer, advances, primes;
static bool sourceAck;
static bool primed, slowBody, decodeError;
static bool enabled = true;
static bool refresh, accepted;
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
    if (cl->tv124Tagged) {
        if (!tv124Accept(cl)) return FALSE;
        tv122Confirm(cl, true);
        assert(cl->tv122Confirmed && !cl->tv117NextSent);
        noRequest();
    } else if (cl->tv118Tagged) {
        TV118Timing t;
        accepted = tv118Accept(cl, &t);
        tv122Confirm(cl, accepted);
        assert(!cl->tv117SingleRect && !cl->tv117NextSent);
        if (accepted) assert(cl->tv118ServiceUs == 0x010203u);
        const bool expected = accepted && policy.ready && cl->tv118Sent == cl->tv118Ack;
        TV119Prime result = tv119Prime(cl, &policy, header[7], 1);
        assert(result == (expected ? TV119Primed : TV119Skipped));
        primed = result == TV119Primed;
        if (primed) {
            unsigned char type;
            ++primes;
            assert(recv(peer, &type, 1, MSG_DONTWAIT | MSG_PEEK) == 1);
            assert(type == rfbFramebufferUpdateRequest);
            assert(cl->tv118Sent - cl->tv118Ack == 1);
            assert(tv119Prime(cl, &policy, 0, 1) == TV119Skipped);
        } else noRequest();
    }
    assert(ReadFromRFBServer(cl, &body, 1) && body == 'x');
    if (slowBody) tv117ReadDone(&policy, 134);
    if (decodeError) {
        policy.ready = false;
        refresh = true;
    }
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

static void finished(rfbClient *cl) {
    if (!cl->tv118OwnNext) return;
    if (cl->tv124Tagged) {
        noRequest();
        assert(tv124Acknowledge(cl,refresh,0x010203u));
        assert(!tv124Acknowledge(cl,refresh,0x010203u));
        return;
    }
    if (!primed) noRequest();
    assert(tv118Complete(cl, &policy, refresh));
    assert(cl->tv118Sent - cl->tv118Ack <= 2);
}

static void readRequest(bool full) {
    uint8_t reply[10];
    const uint8_t want[] = {3, (uint8_t)!full, 0,0,0,0,0,1,0,1};
    assert(recv(peer, reply, sizeof(reply), MSG_DONTWAIT) == (ssize_t)sizeof(reply));
    assert(!memcmp(reply, want, sizeof(want)));
}

static void tagged(rfbClient *cl, uint32_t ack, unsigned count, bool match) {
    uint8_t input[] = {0,0,0,2, 0,0,0,0, 0,1,2,3, 0xd4,0x56,0x57,0x32,
                       0,0,0,0,0,1,0,1,0,0,0,50, 0,0,0,1,0,0,0,0,'x'};
    uint32_t id = htonl(ack);
    if (sourceAck) {
        uint32_t tag = htonl(0xd4535231u);
        memcpy(input + 12,&tag,4);
    }
    memcpy(input + 4, &id, 4);
    accepted = primed = false;
    assert(write(peer, input, sizeof(input)) == (ssize_t)sizeof(input));
    assert(HandleRFBServerMessage(cl));
    assert(accepted == match);
    for (unsigned i = 0; i < count; ++i) readRequest(refresh && !(primed && i == 0));
    noRequest();
}

// Withhold the final 16 KiB until the actual LibVNCClient request arrives.
// The reader must not depend on decode completion or issue another refill.
static uint8_t body[65536];
static void *finishBody(void *arg) {
    (void)arg;
    uint8_t reply[10];
    const uint8_t want[] = {3,1,0,0,0,0,0,1,0,1};
    assert(recv(peer, reply, sizeof(reply), MSG_WAITALL) == (ssize_t)sizeof(reply));
    assert(!memcmp(reply, want, sizeof(reply)));
    assert(write(peer, body + 49152, 16384) == 16384);
    return NULL;
}

static void testTail(rfbClient *cl) {
    assert(!cl->buffered && !cl->requestedResize);
    cl->tv118OwnNext = TRUE;
    cl->tv118Ack = cl->tv118Sent;
    TV117Request local = {.ready = true, .cooldown = 4};
    atomic_bool stop = false;
    TV120Tail tail = {.client = cl, .policy = &local, .cancelled = &stop, .size = sizeof(body)};
    TV108ReadResult partial = {.bytes = 49151, .lastMs = 24};
    assert(tv119Prime(cl, &local, 0, tail.size) == TV119Skipped);
    assert(tv120Progress(&tail, &partial) && !tail.left);
    partial.bytes++;
    partial.maxPauseMs = 34;
    assert(tv120Progress(&tail, &partial) && !tail.left);
    partial.maxPauseMs = 10;
    partial.lastMs = 73;
    assert(tv120Progress(&tail, &partial) && !tail.left);
    partial.lastMs = 60;
    tail.flags = 1;
    assert(tv120Progress(&tail, &partial) && !tail.left);
    tail.flags = 0;
    atomic_store(&stop, true);
    assert(tv120Progress(&tail, &partial) && !tail.left);
    atomic_store(&stop, false);
    noRequest();
    static uint8_t received[sizeof(body)];
    for (unsigned i = 0; i < sizeof(body); ++i) body[i] = (uint8_t)(i * 13u);
    assert(write(peer, body, 49152) == 49152);
    pthread_t sender;
    assert(!pthread_create(&sender, NULL, finishBody, NULL));
    TV108ReadResult r = tv120ReadBody(&tail, true, received, 2000, 2500);
    assert(r.status == TV108ReadComplete && r.bytes == sizeof(body));
    assert(!pthread_join(sender, NULL));
    assert(tail.watched && tail.prime == TV119Primed && tail.left == 16384);
    assert(!memcmp(received, body, sizeof(body)));
    assert(tv120Progress(&tail, &partial));
    tv117ReadDone(&local, 70);
    assert(tv118Complete(cl, &local, false));
    assert(cl->tv118Sent - cl->tv118Ack == 1);
    noRequest();
    puts("TVW2 large frame PASS: blocked tail, slow-read guards, single request, byte exact");
}

// Delay even a small body until the same reader sends a complete pointer
// message via the real LibVNCClient writer. Preserve the request sequence.
static int inputSignal[2];
static bool sendWhileReading(void *opaque, bool reading) {
    assert(reading);
    tv121Drain(inputSignal);
    return SendPointerEvent(opaque,0,0,1);
}
static void *finishAfterInput(void *unused) {
    (void)unused;
    const uint8_t down[] = {5,1,0,0,0,0};
    uint8_t event[sizeof(down)];
    assert(recv(peer,event,sizeof(event),MSG_WAITALL) == (ssize_t)sizeof(event));
    assert(!memcmp(event,down,sizeof(event)));
    assert(write(peer,"34",2)==2);
    return NULL;
}
static void testInput(rfbClient *cl) {
    assert(tv121Open(inputSignal));
    const TV108Wake wake = {inputSignal[0],sendWhileReading,cl};
    atomic_bool stop=false;
    TV120Tail tail={.client=cl,.policy=&policy,.cancelled=&stop,.size=4,.wake=&wake};
    const uint32_t seq=cl->tv118Sent;
    char received[4];
    assert(!cl->buffered && write(peer,"12",2)==2);
    tv121Notify(inputSignal);
    pthread_t sender;
    assert(!pthread_create(&sender,NULL,finishAfterInput,NULL));
    TV108ReadResult r=tv120ReadBody(&tail,false,received,2000,2500);
    assert(r.status==TV108ReadComplete && !memcmp(received,"1234",4));
    assert(!pthread_join(sender,NULL));
    assert(!tail.watched && cl->tv118Sent==seq);
    assert(SendPointerEvent(cl,0,0,0));
    uint8_t event[6];
    const uint8_t up[]={5,0,0,0,0,0};
    assert(recv(peer,event,sizeof(event),MSG_WAITALL)==(ssize_t)sizeof(event));
    assert(!memcmp(event,up,sizeof(up)));
    noRequest();
    tv121Close(inputSignal);
    puts("RFB input PASS: pointer before frame tail, release, unchanged request sequence");
}

static void testWindow(rfbClient *cl) {
    cl->FinishedFrameBufferUpdate = finished;
    cl->appData.encodingsString = "openh264 tvw2 tvsr1 raw";
    assert(SetFormatAndEncodings(cl));
    uint8_t header[sz_rfbSetPixelFormatMsg + sz_rfbSetEncodingsMsg];
    assert(recv(peer, header, sizeof(header), MSG_WAITALL) == (ssize_t)sizeof(header));
    unsigned n = header[sizeof(header) - 1];
    uint32_t encs[256];
    assert(n >= 3 && n < 256 && cl->tv118Offered);
    assert(recv(peer, encs, n * 4, MSG_WAITALL) == (ssize_t)(n * 4));
    assert(ntohl(encs[0]) == 50 && ntohl(encs[1]) == 0xd4565732u);
    assert(n >= 4 && ntohl(encs[2]) == 0xd4535231u && cl->tv122Offered);
    assert(!cl->tv122Confirmed && tv122SendMarker(cl,3));
    noRequest();

    // No confirmation on an old server: the single-request path still works.
    update(cl, 1, false, false, 1);
    uint32_t id = cl->tv118Sent;
    tagged(cl, id++, 2, true);
    assert(!cl->tv122Confirmed && tv122SendMarker(cl,3));
    noRequest();
    sourceAck = true;
    tagged(cl, id++, 1, true);
    assert(cl->tv122Confirmed);
    uint32_t before = cl->tv118Sent, ack = cl->tv118Ack;
    const uint8_t markers[] = {214,'S','1',1,0,0,0,1,214,'S','1',0,0,0,0,1};
    uint8_t actual[sizeof(markers)];
    assert(tv122SendMarker(cl,3) && tv122SendMarker(cl,2));
    assert(recv(peer,actual,sizeof(actual),MSG_WAITALL)==(ssize_t)sizeof(actual));
    assert(!memcmp(actual,markers,sizeof(markers)));
    assert(cl->tv118Sent == before && cl->tv118Ack == ack);
    noRequest();
    puts("TVSR1 PASS: legacy silence, matching ack, ordered markers, unchanged request counts");
    for (int i = 1; i < 120; ++i) tagged(cl, id++, 1, true);
    tv117ReadDone(&policy, 50);
    tagged(cl, id++, 0, true); // one remaining, no immediate refill
    for (int i = 0; i < 3; ++i) {
        tv117ReadDone(&policy, 4);
        tagged(cl, id++, 1, true);
    }
    tv117ReadDone(&policy, 4);
    tagged(cl, id++, 2, true);
    // First prime + three single-target updates + the return to two.
    assert(primes == 5);
    policy.ready = false;
    refresh = true;
    tagged(cl, id++, 1, true); // recovery replaces the usual incremental
    refresh = false;
    policy.ready = true;
    tagged(cl, cl->tv118Sent, 2, true); // refresh superseded the outstanding frame
    assert(primes == 6);
    slowBody = true;
    tagged(cl, cl->tv118Sent - 1, 0, true); // two to one immediately
    tagged(cl, cl->tv118Sent, 1, true); // early, no duplicate after slow read
    assert(primes == 7 && policy.cooldown == 4);
    slowBody = false;
    decodeError = true;
    tagged(cl, cl->tv118Sent, 2, true); // one prime, one full recovery request
    assert(primes == 8 && !policy.ready);
    refresh = decodeError = false;
    policy.ready = true;
    policy.cooldown = 0;
    testTail(cl);
    testInput(cl);
    tagged(cl, cl->tv118Sent - 3, 1, false); // unmatched, use standard fallback
    update(cl, 1, false, true, 0);
    // No extension offered: never accept an unsolicited private rectangle.
    cl->tv118Offered = FALSE;
    const uint8_t bad[] = {0,0,0,2,0,0,0,1,0,0,0,0,0xd4,0x56,0x57,0x32};
    assert(write(peer, bad, sizeof(bad)) == (ssize_t)sizeof(bad));
    assert(!HandleRFBServerMessage(cl));
    noRequest();
    puts("TVW2 wire PASS: opt-in, legacy, 120 updates, header prime, slow reads, refresh, Raw, opt-out");
}

static rfbBool resizeBuffer(rfbClient *cl) {
    return cl->width >= 1 && cl->width <= 2 && cl->height == 1;
}

static void testPush(rfbClient *cl) {
    cl->appData.encodingsString = "openh264 tvw2 tvsr1 tvp1 raw";
    cl->canHandleNewFBSize = TRUE;
    cl->MallocFrameBuffer = resizeBuffer;
    assert(SetFormatAndEncodings(cl));
    uint8_t header[sz_rfbSetPixelFormatMsg + sz_rfbSetEncodingsMsg];
    assert(recv(peer, header, sizeof(header), MSG_WAITALL) == (ssize_t)sizeof(header));
    unsigned n = header[sizeof(header)-1];
    uint32_t encs[256];
    assert(n >= 5 && cl->tv124Offered);
    assert(recv(peer, encs, n * 4, MSG_WAITALL) == (ssize_t)(n * 4));
    assert(ntohl(encs[3]) == 0xd4505331u);
    bool simpleSize = false;
    for (unsigned i = 0; i < n; ++i) {
        if (ntohl(encs[i]) == (uint32_t)rfbEncodingNewFBSize) simpleSize = true;
        assert(ntohl(encs[i]) != (uint32_t)rfbEncodingExtDesktopSize);
    }
    assert(simpleSize);
    noRequest();
    decodeError = refresh = slowBody = false;
    const uint32_t start = cl->tv118Sent;
    uint8_t input[] = {0,0,0,2, 0,0,0,0, 0,1,2,3, 0xd4,0x50,0x53,0x31,
                       0,0,0,0,0,1,0,1,0,0,0,50, 0,0,0,1,0,0,0,0,'x'};
    for (unsigned i = 1; i <= 8; ++i) {
        input[7] = (uint8_t)i;
        refresh = i == 3;
        assert(write(peer,input,sizeof(input)) == (ssize_t)sizeof(input));
        assert(HandleRFBServerMessage(cl) && cl->tv124Active && cl->tv118Sent == start);
        uint8_t ack[12], expected[] = {215,'P','1',(uint8_t)refresh,0,0,0,(uint8_t)i,0,1,2,3};
        assert(recv(peer,ack,sizeof(ack),MSG_WAITALL) == (ssize_t)sizeof(ack));
        assert(!memcmp(ack,expected,sizeof(ack)));
        noRequest();
    }
    uint8_t size[] = {0,0,0,1, 0,0,0,0,0,2,0,1, 0xff,0xff,0xff,0x21};
    for (int width = 2; width >= 1; --width) {
        size[9] = (uint8_t)width;
        assert(write(peer,size,sizeof(size)) == (ssize_t)sizeof(size));
        assert(HandleRFBServerMessage(cl) && !cl->tv124Active);
        assert(cl->width == width && cl->updateRect.w == width);
        uint8_t request[10], expected[] = {3,0,0,0,0,0,0,(uint8_t)width,0,1};
        assert(recv(peer,request,sizeof(request),MSG_WAITALL) == (ssize_t)sizeof(request));
        assert(!memcmp(request,expected,sizeof(request)));
        noRequest();
    }
    update(cl,1,false,true,0);
    cl->tv124Offered = FALSE;
    assert(write(peer,input,16) == 16);
    assert(!HandleRFBServerMessage(cl));
    noRequest();
    puts("TVP1 RFB PASS: opt-in, delivery ACK, IDR request, one refresh per resize, Raw, opt-out");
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
    testWindow(cl);
    testPush(cl);
    rfbClientCleanup(cl);
    close(peer);
    puts("RFB legacy wire PASS: one request per update, early, raw, reset, multiple, disabled");
}
