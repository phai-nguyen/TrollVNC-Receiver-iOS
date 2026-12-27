#include <stddef.h>
#include <stdint.h>
#include <errno.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
// SPDX-License-Identifier: GPL-2.0-or-later
#import <UIKit/UIKit.h>
#import <rfb/rfbclient.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>
#import <AVFoundation/AVFoundation.h>
#import "TV106Decoder.h"
#import "TV101OpenH264.h"
#import "TV108RFBRead.h"
#import "TV116LatestFrame.h"
#import "TV118Client.h"
#import "TV120Body.h"
#import "TV121Input.h"
#import "TV139Quality.h"
#import "TV138Viewport.h"
#import "TV122Marker.h"
#import "TV124Push.h"
#import "TV125Flow.h"
#import "TVLAN.h"
#import "TV129Receiver.h"

@class VNCSession;
static char sessionTag;
enum { TVGapOverflowMs = 251 };
@interface VNCSession : NSObject {
@public
    uint8_t *_pixels;
    atomic_bool _cancel;
    BOOL _framePending; // Raw RFB only
    TV116LatestFrame _latest;
    unsigned _replaced, _discarded, _gapsOver33, _readsOver16;
    uint64_t _sampleReceived, _slowReadFrame;
    uint32_t _slowReadBytes;
    double _maxPendingAgeMs;
    CFTimeInterval _lastFrame;
    BOOL _videoRect, _rawRect, _displayingH264;
    NSData *_pendingH264;
    uint32_t _pendingH264Flags;
    TV126Trace _pendingTrace;
    unsigned _requestBeforeDecode, _inlineDecodes;
    TV117Request _requests;
    BOOL _advanceEnabled, _refreshWriteFailed, _pushEnabled;
    CFTimeInterval _pushHeaderAt;
    uint64_t _pushFrames;
    TV125Flow _flow;
    unsigned _resizeCount;
    unsigned _earlyRequests, _refreshRequests, _slowReadChunks;
    unsigned _taggedTotal, _twoPendingTotal, _singleTargetTotal, _unmatchedTotal, _primedTotal, _tailEligibleTotal, _tailPrimedTotal;
    BOOL _videoClassTried, _videoClassSet;
    int _oldService;
    double _maxOutsideMs, _maxRequestWriteMs;
    uint64_t _outsideFrame;
    uint32_t _outsideRequest;
    int64_t _slowReadPauseMs;
    double _longestHeaderGap, _longestEarlyWrite;
    unsigned _videoFrames, _decodeDrops, _pointerEvents, _keyEvents;
    TV121Input _input;
    TV139Reader _reader139;
    double _lastIdle140, _firstDownWrite140;
    uint32_t _seenAtDown140;
    uint64_t _ageAtDown140;
    TV139Quality _quality139;
    uint32_t _sourceToken, _previousSourceToken;
    bool _heldRemote, _sampleHeld;
    TV122Total _sourceTotals[3];
    unsigned _excludedSamples;
    TV123Reads _sampleReads;
    TV123Snapshot _exportSnapshot; // main queue only
    double _downAt, _downWriteAt; // reader only
    int _inputSignal[2];
    int _lanSocket; // Registered under @synchronized(self) until cleanup.
    unsigned _downs, _midReadPointers, _samplePointers, _slowPointers;
    double _maxInputWaitMs, _maxDownWaitMs, _maxPointerWriteMs;
    unsigned _submitted, _presentationDrops, _sampleDecoded, _sampleSubmitted, _sampleDrops;
    unsigned _submitFailures;
    double _maxPrepareMs, _maxVTDecodeMs, _maxUIQueueMs;
    CFTimeInterval _sampleStarted, _previousDecode;
    CFTimeInterval _lastH264Read;
    double _longestDecodeGap;
    double _longestReceiveGap, _longestPostRead, _longestDecodeWork;
    int64_t _longestReadMs;
    CFTimeInterval _previousSubmit;
    unsigned _submitGaps[TVGapOverflowMs + 1], _submitGapCount;
    CFTimeInterval _connectedAt;
    NSString *_failurePhase;
    NSString *_h264FailureReason;
    int _h264FailureError;
    uint64_t _h264FramesReceived;
}
@property(nonatomic,copy) NSString *host,*password;
@property(nonatomic) int port;
@property(nonatomic) BOOL useH264;
@property(nonatomic) BOOL receiveAudio;
@property(nonatomic) TV134AudioMode audioPolicy;
@property(nonatomic,copy) void (^audioState)(NSString *);
@property(atomic,strong) TV129Receiver *audioReceiver;
@property(nonatomic,strong) TV106Decoder *decoder;
@property(nonatomic,copy) BOOL (^video)(CVPixelBufferRef, int, int, BOOL);
@property(nonatomic,copy) void (^frame)(UIImage *, int, int);
@property(nonatomic,copy) void (^status)(NSString *, BOOL);
@property(nonatomic,copy) void (^log)(NSString *);
- (void)start;
- (void)stop;
@property(atomic) BOOL multi;
- (void)submitHand:(TVMTFrame)hand;
- (void)key:(uint32_t)key down:(BOOL)down;
@end
static VNCSession *owner(rfbClient *cl) { return (__bridge VNCSession *)rfbClientGetClientData(cl, &sessionTag); }

static TVOrigin tv122Origin(VNCSession *s) {
    bool remote = s->_heldRemote || s->_sampleHeld || s->_pointerEvents != s->_samplePointers;
    return tvSourceOf(s->_previousSourceToken,s->_sourceToken,remote);
}

static bool tv122SetDirect(VNCSession *s, rfbClient *cl, bool direct, const char *reason, double at) {
    uint32_t token = tv122Next(s->_sourceToken,direct);
    if (token == s->_sourceToken) return true;
    const double waitMs = (CACurrentMediaTime()-at)*1000;
    if (!tv122SendMarker(cl,token)) {
        s->_failurePhase = @"source-write";
        return false;
    }
    s->_sourceToken = token;
    s.log([NSString stringWithFormat:@"v0.3.41 %@ phase=source frame=%llu request=%u run=%u source=%s evidence=manual event=%s reason=%s peerMarker=%d waitMs=%.2f | %@",
        s.useH264 ? @"RFB50" : @"RFB", (unsigned long long)s->_h264FramesReceived,
        cl->tv118Sent, token >> 1, direct ? "A11_DIRECT" : "UNMARKED", direct ? "begin" : "end",
        reason, (int)(cl->tv122Offered && cl->tv122Confirmed), waitMs,
        direct ? @"Bắt đầu đo A11 trực tiếp" : @"Kết thúc đo A11"]);
    return true;
}

static NSString *tv123Summary(TVOrigin origin, TV122Total t, uint64_t frame, BOOL live) {
    NSString *title = [NSString stringWithUTF8String:tvSourceTitle(origin)];
    const char *scope = live ? "running" : "final";
    if (!t.samples) {
        return [NSString stringWithFormat:@"v0.3.41 RFB50 phase=sourceSummary source=%s samples=0 scope=%s throughFrame=%llu | %@ · Chưa đủ mẫu",
            tvSourceName(origin), scope, (unsigned long long)frame, title];
    }
    return [NSString stringWithFormat:@"v0.3.41 RFB50 phase=sourceSummary source=%s samples=%u seconds=%.3f receiveFPS=%.1f decodeFPS=%.1f submitFPS=%.1f submitGapsOver33Ms=%llu submitGapSamples=%llu maxReadMs=%.1f maxVTDecodeMs=%.2f maxDownWaitMs=%.2f scope=%s throughFrame=%llu submitted=%llu largeFrames=%llu readGe100=%llu readGe200=%llu largeReadGe200=%llu | %@ · %.1f FPS đưa lên lớp hiển thị",
        tvSourceName(origin), t.samples, t.seconds, t.received/t.seconds, t.decoded/t.seconds,
        t.submitted/t.seconds, (unsigned long long)t.slowGaps, (unsigned long long)t.gaps,
        t.maxReadMs, t.maxVTMs, t.maxDownWaitMs, scope, (unsigned long long)frame,
        (unsigned long long)t.submitted, (unsigned long long)t.reads.large,
        (unsigned long long)t.reads.over100, (unsigned long long)t.reads.over200,
        (unsigned long long)t.reads.largeOver200, title, t.submitted/t.seconds];
}

// Sole network writer is the existing RFB reader. The main thread signals
// a local pipe. Flush outside the lock, in order, including during a stalled
// H.264 read. No coordinates or key values are retained in the diagnostics.
static bool tv121Flush(void *context, bool reading) {
    rfbClient *cl = context;
    VNCSession *s = owner(cl);
    if (!s) return false;
    TV121Event batch[TV121Capacity];
    unsigned count;
    @synchronized (s) {
        if (!s->_input.count && !atomic_load(&s->_cancel)) return true;
        tv121Drain(s->_inputSignal);
        count = tv121Take(&s->_input,batch);
    }
    for (unsigned i=0; i<count && !atomic_load(&s->_cancel); ++i) {
        const TV121Event e = batch[i];
        if (e.kind == TV122Mark) {
            if (!tv122SetDirect(s,cl,e.pressed,"button",e.at)) return false;
            continue;
        }
        if (tv122EndsDirect(e) && (s->_sourceToken & 1u) &&
            !tv122SetDirect(s,cl,false,"remote",e.at)) return false;
        if (e.kind == TV121Key) {
            if (!SendKeyEvent(cl,e.key,e.pressed)) {
                s->_failurePhase = @"key-write";
                return false;
            }
            ++s->_keyEvents;
            continue;
        }
        int x=MAX(0,MIN(cl->width-1,e.x)), y=MAX(0,MIN(cl->height-1,e.y));
        const double start = CACurrentMediaTime();
        rfbBool written=FALSE;
        if (e.contacts.width) {
            uint8_t packet[TVMTSize];
            tvmtPack(&e.contacts,packet);
            written=WriteToRFBServer(cl,(const char *)packet,sizeof(packet));
        } else {
            written=SendPointerEvent(cl,x,y,e.pressed ? 1 : 0);
        }
        if (!written) {
            s->_failurePhase = @"pointer-write";
            return false;
        }
        const double waitMs = (start-e.at)*1000.0;
        const double ended139=CACurrentMediaTime();
        if (e.kind==TV121Down) {
            if (!s->_firstDownWrite140) s->_firstDownWrite140=start;
            s->_seenAtDown140=cl->tv140Seen;
            const double t=s->_lastIdle140;
            s->_ageAtDown140=t>0 && t<=e.at ? tv139Us(e.at-t) : UINT32_MAX;
        }
        const double writeMs = (ended139-start)*1000.0;
        if (e.contacts.width && s.useH264 &&
            tv139Sent(&s->_reader139,&e.contacts,e.at,e.firstMotionAt,start,ended139,s->_lastH264Read)) {
            const TV139Flight v=s->_reader139.flight;
            s.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=move139 down=%llu move=%llu size=%ux%u idleUs=%llu downMoveUs=%llu queueUs=%llu writeUs=%llu seen140=%u age140Us=%llu gesture140=%u txDownUs=%llu",
                (unsigned long long)v.down,(unsigned long long)v.move,(unsigned)v.w,(unsigned)v.h,
                (unsigned long long)v.pre,(unsigned long long)v.fromDown,
                (unsigned long long)v.queued,(unsigned long long)v.write,
                (unsigned)s->_seenAtDown140,(unsigned long long)s->_ageAtDown140,s->_downs,
                (unsigned long long)tv139Us(s->_downWriteAt-s->_firstDownWrite140)]);
        }
        s->_maxPointerWriteMs = MAX(s->_maxPointerWriteMs,writeMs);
        s->_maxInputWaitMs = MAX(s->_maxInputWaitMs,waitMs);
        ++s->_pointerEvents;
        if (reading) ++s->_midReadPointers;
        if (waitMs > 16.67) ++s->_slowPointers;
        if (e.kind == TV121Down) {
            ++s->_downs;
            s->_downAt = e.at;
            s->_downWriteAt = start;
            s->_maxDownWaitMs = MAX(s->_maxDownWaitMs,waitMs);
        }
        if (s->_heldRemote != e.pressed) {
            s.log([NSString stringWithFormat:@"v0.3.41 %@ phase=gesture source=A14_REMOTE event=%s gesture=%u frame=%llu waitMs=%.2f writeMs=%.2f inputSpanMs=%.3f sendSpanMs=%.3f | A14 điều khiển",
                s.useH264 ? @"RFB50" : @"RFB", e.pressed ? "down" : "up", s->_downs,
                (unsigned long long)s->_h264FramesReceived, waitMs, writeMs,
                e.pressed ? 0.0 : (e.at - s->_downAt) * 1000.0,
                e.pressed ? 0.0 : (start - s->_downWriteAt) * 1000.0]);
        }
        s->_heldRemote = e.pressed;
    }
    return true;
}

static void tv121ReportInput(VNCSession *s) {
    const TVOrigin origin = tv122Origin(s);
    unsigned merged, overflows;
    @synchronized (s) {
        merged = s->_input.merged;
        overflows = s->_input.overflows;
    }
    s.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=input frame=%llu wake=%d pointerTotal=%u downTotal=%u pointerSample=%u waitOver16Total=%u midReadTotal=%u mergedTotal=%u overflowTotal=%u maxWaitMs=%.2f maxDownWaitMs=%.2f maxWriteMs=%.2f source=%s run=%u | %@",
        (unsigned long long)s->_h264FramesReceived, (int)(s->_inputSignal[0] >= 0),
        s->_pointerEvents, s->_downs, s->_pointerEvents - s->_samplePointers, s->_slowPointers,
        s->_midReadPointers, merged, overflows, s->_maxInputWaitMs, s->_maxDownWaitMs, s->_maxPointerWriteMs,
        tvSourceName(origin),s->_sourceToken>>1,[NSString stringWithUTF8String:tvSourceTitle(origin)]]);
    s->_previousSourceToken = s->_sourceToken;
    s->_sampleHeld = s->_heldRemote;
    s->_samplePointers = s->_pointerEvents;
    s->_maxInputWaitMs = s->_maxDownWaitMs = s->_maxPointerWriteMs = 0;
}
static char *passwordFor(rfbClient *cl) { return strdup(owner(cl).password.UTF8String ?: ""); }
// Discard detached images outside the session lock. A stale dispatch block
// cannot take a new frame across a change of framebuffer, mode or session.
static void clearLatest(VNCSession *s) {
    CVPixelBufferRef stale;
    @synchronized (s) {
        stale = tv116Clear(&s->_latest);
        if (stale) {
            s->_discarded++;
            s->_presentationDrops++;
        }
    }
    if (stale) CVPixelBufferRelease(stale);
}

static void tv125Report(VNCSession *s, const char *reason) {
    TV125Flow f = s->_flow;
    if (!f.frames) return;
    s.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=flowSummary reason=%s size=%ux%u seq=%u frames=%llu seconds=%.3f gap120to199=%llu gapGe200=%llu gapGe300=%llu maxGapMs=%.2f",
        reason,f.w,f.h,f.lastSeq,(unsigned long long)f.frames,(f.last-f.first)/1000000.0,
        (unsigned long long)f.shortGaps,(unsigned long long)f.longGaps,
        (unsigned long long)f.severeGaps,f.maxGap/1000.0]);
}

static void tv125End(VNCSession *s, const char *reason) {
    tv125Report(s,reason);
    s->_flow=(TV125Flow){0};
}

static rfbBool allocFB(rfbClient *cl) {
    VNCSession *s=owner(cl);
    if (!s || cl->width<1 || cl->height<1 || cl->width>4096 || cl->height>4096) return FALSE;
    size_t count=(size_t)cl->width*cl->height*4;
    uint8_t *p=calloc(1,count); if(!p) return FALSE;
    if (s->_pixels && s.useH264) {
        tv125End(s,"resize");
        ++s->_resizeCount;
        s.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=resize count=%u frame=%llu size=%dx%d",
            s->_resizeCount, (unsigned long long)s->_h264FramesReceived, cl->width, cl->height]);
    }
    free(s->_pixels); s->_pixels=p; cl->frameBuffer=p;
    s->_pendingH264 = nil;
    s->_requests = (TV117Request){0};
    s->_lastH264Read = 0;
    clearLatest(s);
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
        session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=%@ reason=%@ frame=%llu expected=%zu received=%zu firstMs=%lld lastMs=%lld elapsedMs=%lld errno=%d",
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
        session->_sampleReceived = session->_h264FramesReceived;
        session->_sampleDecoded = session->_videoFrames;
        session.log([NSString stringWithFormat:@"v0.3.41 RFB50 encoding=50 submitGapOverflowMs=251 hardwareActive=%ld earlyEnabled=%d",
            (long)session.decoder.hardwareActive, (int)session->_advanceEnabled]);
    } else if (now - session->_sampleStarted >= 2.0) {
        unsigned submitted, dropped, replaced, discarded, failed, gapsOver33, submitGapSamples, submitGapP95 = 0;
        double maxUIQueueMs, maxPendingAgeMs;
        @synchronized (session) {
            submitGapSamples = session->_submitGapCount;
            unsigned rank = submitGapSamples - submitGapSamples / 20;
            for (unsigned i = 0; rank > 0 && i <= TVGapOverflowMs; i++) {
                if (session->_submitGaps[i] >= rank) {
                    submitGapP95 = i;
                    break;
                }
                rank -= session->_submitGaps[i];
            }
            memset(session->_submitGaps, 0, sizeof(session->_submitGaps));
            session->_submitGapCount = 0;
            submitted = session->_submitted;
            dropped = session->_presentationDrops;
            replaced = session->_replaced;
            discarded = session->_discarded;
            gapsOver33 = session->_gapsOver33;
            session->_gapsOver33 = 0;
            maxPendingAgeMs = session->_maxPendingAgeMs;
            session->_maxPendingAgeMs = 0;
            failed = session->_submitFailures;
            maxUIQueueMs = session->_maxUIQueueMs;
            session->_maxUIQueueMs = 0;
        }
        double elapsed = now - session->_sampleStarted;
        const TVOrigin origin = tv122Origin(session);
        TV122Total interval = {
            .seconds = elapsed, .received = session->_h264FramesReceived - session->_sampleReceived,
            .decoded = session->_videoFrames - session->_sampleDecoded,
            .submitted = submitted - session->_sampleSubmitted,
            .gaps = submitGapSamples, .slowGaps = gapsOver33,
            .maxReadMs = session->_longestReadMs, .maxVTMs = session->_maxVTDecodeMs,
            .maxDownWaitMs = session->_maxDownWaitMs, .reads = session->_sampleReads
        };
        if (!tv122Accumulate(session->_sourceTotals,origin,interval)) ++session->_excludedSamples;
        tv121ReportInput(session);
        tv125Report(session,"running");
        session.log([NSString stringWithFormat:@"v0.3.41 RFB50 frame=%llu decodeFPS=%.1f submitFPS=%.1f renderDrops=%u longestDecodeGapMs=%.0f longestReadMs=%lld longestReceiveGapMs=%.0f maxPostReadMs=%.1f maxDecodeWorkMs=%.1f submitGapP95Ms=%u submitGapSamples=%u receiveFPS=%.1f submitGapsOver33Ms=%u source=%s run=%u seconds=%.3f",
            (unsigned long long)session->_h264FramesReceived,
            (session->_videoFrames - session->_sampleDecoded) / elapsed,
            (submitted - session->_sampleSubmitted) / elapsed, dropped - session->_sampleDrops,
            session->_longestDecodeGap * 1000.0, (long long)session->_longestReadMs,
            session->_longestReceiveGap * 1000.0, session->_longestPostRead * 1000.0,
            session->_longestDecodeWork * 1000.0, submitGapP95, submitGapSamples,
            (session->_h264FramesReceived - session->_sampleReceived) / elapsed, gapsOver33,
            tvSourceName(origin), session->_sourceToken >> 1, elapsed]);
        session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=timing frame=%llu maxPrepareMs=%.2f maxVTDecodeMs=%.2f maxUIQueueMs=%.2f maxPendingAgeMs=%.2f replacedTotal=%u discardedTotal=%u submitFailuresTotal=%u readsOver16Ms=%u slowReadFrame=%llu slowReadBytes=%u",
            (unsigned long long)session->_h264FramesReceived, session->_maxPrepareMs,
            session->_maxVTDecodeMs, maxUIQueueMs, maxPendingAgeMs, replaced, discarded, failed,
            session->_readsOver16, (unsigned long long)session->_slowReadFrame, session->_slowReadBytes]);
        session->_sampleReceived = session->_h264FramesReceived;
        session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=request frame=%llu earlyTotal=%u refreshTotal=%u maxEarlyWriteMs=%.2f maxBodyToHeaderMs=%.2f slowReadFrame=%llu slowReadChunks=%u slowReadPauseMs=%lld",
            (unsigned long long)session->_h264FramesReceived, session->_earlyRequests, session->_refreshRequests,
            session->_longestEarlyWrite * 1000.0, session->_longestHeaderGap * 1000.0,
            (unsigned long long)session->_slowReadFrame, session->_slowReadChunks, (long long)session->_slowReadPauseMs]);
        session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=windowStats frame=%llu windowTotal=%u twoPendingTotal=%u singleTargetTotal=%u unmatchedTotal=%u maxRequestWriteMs=%.2f maxOutsideMs=%.2f outsideFrame=%llu outsideRequest=%u primedTotal=%u tailEligibleTotal=%u tailPrimedTotal=%u",
            (unsigned long long)session->_h264FramesReceived, session->_taggedTotal, session->_twoPendingTotal,
            session->_singleTargetTotal, session->_unmatchedTotal, session->_maxRequestWriteMs,
            session->_maxOutsideMs, (unsigned long long)session->_outsideFrame, session->_outsideRequest, session->_primedTotal, session->_tailEligibleTotal, session->_tailPrimedTotal]);
        const TV123Snapshot snapshot = tv123Snapshot(session->_sourceTotals, session->_sampleReceived, session->_excludedSamples);
        dispatch_async(dispatch_get_main_queue(), ^{ session->_exportSnapshot = snapshot; });
        session->_sampleReads = (TV123Reads){0};
        session->_maxOutsideMs = session->_maxRequestWriteMs = 0;
        session->_outsideFrame = session->_outsideRequest = 0;
        session->_longestHeaderGap = session->_longestEarlyWrite = 0;
        session->_slowReadChunks = session->_slowReadPauseMs = 0;
        session->_slowReadFrame = 0;
        session->_slowReadBytes = session->_readsOver16 = 0;
        session->_maxPrepareMs = session->_maxVTDecodeMs = 0;
        session->_sampleStarted = now;
        session->_sampleDecoded = session->_videoFrames;
        session->_sampleSubmitted = submitted;
        session->_sampleDrops = dropped;
        session->_longestDecodeGap = 0;
        session->_longestReadMs = 0;
        session->_longestReceiveGap = 0;
        session->_longestPostRead = 0;
        session->_longestDecodeWork = 0;
    }
}

// Keep TVP1 ordered on the reader thread. Release a successfully decoded
// picture before reporting statistics, acquiring the UI lock or presenting it.
// Failures still use the original, rate-limited IDR request in finishFrame.
static bool tv125Feedback(VNCSession *s, rfbClient *cl, bool refresh) {
    const CFTimeInterval start = CACurrentMediaTime();
    const double us = (start - s->_pushHeaderAt)*1000000.0;
    const uint32_t hold = us >= UINT32_MAX ? UINT32_MAX : (us > 0 ? (uint32_t)us : 0);
    if (!tv124Acknowledge(cl,refresh,hold)) {
        s->_failurePhase = @"push-ack-write";
        s->_refreshWriteFailed = YES;
        return false;
    }
    const CFTimeInterval done = CACurrentMediaTime();
    const double ackMs = (done-start)*1000.0;
    TV125Age a = tv125Observe(&s->_flow,cl->tv124Last,cl->width,cl->height,
        (uint64_t)(s->_pushHeaderAt*1000000.0),(uint64_t)(s->_lastH264Read*1000000.0),
        (uint64_t)(done*1000000.0));
    if (s->_flow.frames==1 || cl->tv124Last%120==0 || ackMs>16 || hold>33000 || refresh || a.gap>=120000) {
        s.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=pushAck seq=%u holdUs=%u writeMs=%.2f refresh=%d bodyToAckMs=%.2f gapMs=%.2f",
            cl->tv124Last,hold,ackMs,(int)refresh,(start-s->_lastH264Read)*1000.0,a.gap/1000.0]);
    }
    if (s->_flow.frames==1 || cl->tv124Last%120==0 || a.gap>=120000 || ackMs>16) {
        int queued=-1, rtt=-1, noDelay=-1;
        long long retransmitted=-1;
#if defined(TCP_CONNECTION_INFO)
        struct tcp_connection_info info = {0};
        socklen_t len=sizeof(info);
        if (getsockopt(cl->sock,IPPROTO_TCP,TCP_CONNECTION_INFO,&info,&len)==0 &&
            len >= offsetof(struct tcp_connection_info,tcpi_txretransmitbytes)+sizeof(info.tcpi_txretransmitbytes)) {
            queued=(int)info.tcpi_snd_sbbytes;
            rtt=(int)info.tcpi_rttcur;
            retransmitted=(long long)info.tcpi_txretransmitbytes;
        }
#endif
        socklen_t n=sizeof(noDelay);
        if (getsockopt(cl->sock,IPPROTO_TCP,TCP_NODELAY,&noDelay,&n)!=0) noDelay=-1;
        s.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=returnPath seq=%u prev1Us=%lld prev2Us=%lld prev3Us=%lld prev4Us=%lld afterAckQueueBytes=%d rttMs=%d retransmitBytesTotal=%lld noDelay=%d",
            cl->tv124Last,(long long)a.previous[0],(long long)a.previous[1],
            (long long)a.previous[2],(long long)a.previous[3],queued,rtt,retransmitted,noDelay]);
    }
    return true;
}

static void decodePendingH264(VNCSession *session, int width, int height, rfbClient *feedback) {
    NSData *payload = session->_pendingH264;
    uint32_t flags = session->_pendingH264Flags;
    session->_pendingH264 = nil;
    CFTimeInterval started = CACurrentMediaTime();
    session->_longestPostRead = MAX(session->_longestPostRead, started - session->_lastH264Read);
    TV126Trace trace = session->_pendingTrace;
    const bool needConfig = (flags&3) || !session->_requests.ready;
    TV106DecodeTiming timing = {0};
    CVPixelBufferRef pixel = [session.decoder copyFrame:payload flags:flags width:width height:height timing:&timing];
    trace.prepareMs = timing.prepareMs;
    trace.decodeMs = timing.decodeMs;
    trace.postReadMs = (started-trace.completeAt)*1000.0;
    session->_maxPrepareMs = MAX(session->_maxPrepareMs, timing.prepareMs);
    session->_maxVTDecodeMs = MAX(session->_maxVTDecodeMs, timing.decodeMs);
    session->_longestDecodeWork = MAX(session->_longestDecodeWork, CACurrentMediaTime() - started);
    session->_requests.ready = pixel != NULL;
    if (!pixel) {
        if (flags & 3) clearLatest(session);
        if (++session->_decodeDrops == 1 || session->_decodeDrops % 60 == 0)
            session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=decodeRecovery frame=%llu seq=%u reset=%d bytes=%u prepareMs=%.2f decodeMs=%.2f | Đang chờ khung khóa",
                (unsigned long long)trace.frame,trace.seq,(int)(flags&3),trace.bytes,trace.prepareMs,trace.decodeMs]);
        [session.decoder reset];
        return;
    }
    if (feedback && (atomic_load(&session->_cancel) || !tv125Feedback(session,feedback,false))) {
        CVPixelBufferRelease(pixel);
        return;
    }
    // Do not postpone the ACK to parse quality. Only inspect a bounded prefix.
    const double header139=trace.completeAt-trace.bodyMs/1000.0;
    const bool sampled139=feedback && trace.seq &&
        tv139Snapshot(&session->_reader139,width,height,header139,&trace.flight);
    if (needConfig) memset(&session->_quality139,0,sizeof(session->_quality139));
    if (sampled139 || needConfig)
        trace.qp139=tv139ReadQP(&session->_quality139,payload.bytes,payload.length);
    if (sampled139) trace.headerUs139=tv139Us(header139)-trace.flight.sendAt;
    // Diagnostics follow the ACK. Read only leading parameter sets,
    // never save the video, and do not assume a particular H.264 profile.
    if (needConfig) {
        size_t offset = 0, length = 0;
        const uint8_t *nal = NULL;
        for (int i=0;i<8 && tv101ReadNAL(payload.bytes,payload.length,&offset,&nal,&length)==1;++i) {
            if ((nal[0]&31)==7 && length>=4) {
                session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=decoderConfig frame=%llu seq=%u size=%dx%d profileIDC=%u constraints=%u levelIDC=%u hardwareActive=%ld",
                    (unsigned long long)trace.frame,trace.seq,width,height,(unsigned)nal[1],
                    (unsigned)nal[2],(unsigned)nal[3],(long)session.decoder.hardwareActive]);
                break;
            }
        }
    }
    if (trace.decodeMs>=16 || trace.receiveGapMs>=120 || trace.postReadMs>=16 || trace.prepareMs>=16)
        session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=decodePath frame=%llu seq=%u bytes=%u receiveGapMs=%.2f headerGapMs=%.2f bodyMs=%.2f postReadMs=%.2f prepareMs=%.2f decodeMs=%.2f",
            (unsigned long long)trace.frame,trace.seq,trace.bytes,trace.receiveGapMs,trace.headerGapMs,
            trace.bodyMs,trace.postReadMs,trace.prepareMs,trace.decodeMs]);
    session->_displayingH264 = YES;
    session->_videoFrames++;
    reportVideoRate(session);
    // Decoder output is retained. Only coalesce finished pixel buffers, never
    // compressed access units. The first offer schedules one main-queue drain.
    const CFTimeInterval enqueued = CACurrentMediaTime();
    CVPixelBufferRef old = NULL;
    uint64_t ticket = 0;
    @synchronized (session) {
        if (atomic_load(&session->_cancel)) {
            session->_presentationDrops++;
            session->_discarded++;
            old = pixel;
        } else {
            old = tv116Offer(&session->_latest,
                (TV116Frame){pixel, width, height, (flags & 3) != 0, enqueued, trace});
            ticket = session->_latest.ticket;
            if (old) {
                session->_presentationDrops++;
                session->_replaced++;
            }
        }
    }
    if (old) {
        CVPixelBufferRelease(old);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        TV116Frame frame;
        @synchronized (session) {
            frame = tv116Take(&session->_latest, ticket);
        }
        if (!frame.pixel) return;
        CFTimeInterval startedUI = CACurrentMediaTime();
        BOOL active = !atomic_load(&session->_cancel);
        BOOL submitted = active && session.video(frame.pixel, frame.width, frame.height, frame.reset);
        const CFTimeInterval finishedUI = CACurrentMediaTime();
        CVPixelBufferRelease(frame.pixel);
        const double pendingMs = (startedUI - frame.readyAt) * 1000.0;
        double submitGapMs = 0;
        @synchronized (session) {
            session->_maxUIQueueMs = MAX(session->_maxUIQueueMs, (startedUI - enqueued) * 1000.0);
            session->_maxPendingAgeMs = MAX(session->_maxPendingAgeMs, (startedUI - frame.readyAt) * 1000.0);
            if (submitted) {
                CFTimeInterval now = finishedUI;
                if (session->_previousSubmit > 0) {
                    submitGapMs = (now - session->_previousSubmit) * 1000.0;
                    double gapMs = ceil(submitGapMs);
                    unsigned bucket = (unsigned)MIN(gapMs, TVGapOverflowMs);
                    session->_submitGaps[bucket]++;
                    session->_submitGapCount++;
                    if (gapMs > 33) session->_gapsOver33++;
                }
                session->_previousSubmit = now;
                session->_submitted++;
            } else {
                session->_presentationDrops++;
                if (active) session->_submitFailures++;
                else session->_discarded++;
            }
        }
        // Enqueue is observable, physical display time is not.
        TV126Trace t = frame.trace;
        const double submitMs = (finishedUI-startedUI)*1000.0;
        if (active && t.flight.move && tv139Us(finishedUI)>=t.flight.sendAt) {
            session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=show139 down=%llu move=%llu size=%ux%u frame=%llu seq=%u bytes=%u headerUs=%llu showUs=%llu bodyUs=%llu decodeUs=%llu gapUs=%llu qp=%d submitted=%d",
                (unsigned long long)t.flight.down,(unsigned long long)t.flight.move,
                (unsigned)t.flight.w,(unsigned)t.flight.h,(unsigned long long)t.frame,t.seq,t.bytes,
                (unsigned long long)t.headerUs139,(unsigned long long)(tv139Us(finishedUI)-t.flight.sendAt),
                (unsigned long long)(t.bodyMs*1000.0),(unsigned long long)(t.decodeMs*1000.0),
                (unsigned long long)(submitGapMs*1000.0),t.qp139,(int)submitted]);
        }
        if (active && (frame.reset || submitMs>=16 || tv126Sample(t,submitGapMs,pendingMs,submitted))) {
            session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=framePath frame=%llu seq=%u bytes=%u reset=%d submitted=%d receiveGapMs=%.2f headerGapMs=%.2f bodyMs=%.2f postReadMs=%.2f prepareMs=%.2f decodeMs=%.2f pendingMs=%.2f submitMs=%.2f readToSubmitMs=%.2f submitGapMs=%.2f thermal=%ld",
                (unsigned long long)t.frame,t.seq,t.bytes,(int)frame.reset,(int)submitted,t.receiveGapMs,
                t.headerGapMs,t.bodyMs,t.postReadMs,t.prepareMs,t.decodeMs,pendingMs,submitMs,
                (finishedUI-t.completeAt)*1000.0,submitGapMs,(long)[NSProcessInfo processInfo].thermalState]);
        }
    });
}

// H.264 only. Keep the existing TCP stream, authentication and RFB encoding
// choices if iOS declines the network service hint. Restore on Raw fallback.
static void tv119VideoClass(VNCSession *s, rfbClient *cl, BOOL video) {
#if defined(SO_NET_SERVICE_TYPE) && defined(NET_SERVICE_TYPE_VI)
    if (video && !s->_videoClassTried && !s->_videoClassSet) {
        s->_videoClassTried = YES;
        const int type = NET_SERVICE_TYPE_VI;
        socklen_t length = sizeof(s->_oldService);
        s->_videoClassSet = getsockopt(cl->sock, SOL_SOCKET, SO_NET_SERVICE_TYPE, &s->_oldService, &length) == 0 &&
            length == sizeof(int) && setsockopt(cl->sock, SOL_SOCKET, SO_NET_SERVICE_TYPE, &type, sizeof(type)) == 0;
        s.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=transport videoClass=%d", (int)s->_videoClassSet]);
    } else if (!video) {
        s->_videoClassTried = NO;
        if (s->_videoClassSet && setsockopt(cl->sock, SOL_SOCKET, SO_NET_SERVICE_TYPE, &s->_oldService, sizeof(int)) == 0)
            s->_videoClassSet = NO;
    }
#endif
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

    // Preserve decode order if an update contains more than one H.264 rectangle.
    if (session->_pendingH264) {
        session->_inlineDecodes++;
        decodePendingH264(session, cl->width, cl->height, NULL);
    }
    uint8_t header[8];
    const int idleTimeoutMs = 8000, frameDeadlineMs = 15000;
    const TV108Wake signal = {session->_inputSignal[0],tv121Flush,cl};
    const TV108Wake *wake = signal.fd >= 0 ? &signal : NULL;
    TV108ReadResult headerRead = tv108ReadResponsive(cl->sock, &cl->bufoutptr, &cl->buffered,
        header, sizeof(header), idleTimeoutMs, frameDeadlineMs, &session->_cancel,NULL,NULL,wake);
    if (session->_failurePhase) return FALSE;
    if (headerRead.status != TV108ReadComplete)
        return h264ReadFailure(session, @"rectangle-header-read", h264ReadReason(headerRead.status),
                               sizeof(header), headerRead);
    uint32_t size = tv101BE32(header), flags = tv101BE32(header + 4);
    if (size > TV101_MAX_AU)
        return h264ReadFailure(session, @"payload-length-invalid", @"size-limit", size,
                               (TV108ReadResult){.firstMs = -1, .lastMs = -1});
    if (!tv121Flush(cl,false)) return FALSE;
    session->_videoRect = YES;
    if (!size) {
        if (cl->tv124Tagged) return FALSE;
        if (flags & 3) {
            clearLatest(session);
            session->_requests.ready = false;
            [session.decoder reset];
        }
        return TRUE;
    }
    NSMutableData *payload = [NSMutableData dataWithLength:size];
    if (!payload)
        return h264ReadFailure(session, @"payload-read", @"allocation-failed", size,
                               (TV108ReadResult){.error = ENOMEM, .firstMs = -1, .lastMs = -1});
    const CFTimeInterval headerAt = CACurrentMediaTime();
    const double headerGapMs = session->_lastH264Read > 0 ? (headerAt - session->_lastH264Read) * 1000.0 : 0;
    if (session->_lastH264Read > 0)
        session->_longestHeaderGap = MAX(session->_longestHeaderGap, headerAt - session->_lastH264Read);
    tv119VideoClass(session, cl, YES);
    // Match and snapshot before a write can reuse the acknowledgement slot.
    TV118Timing timing = {0};
    const BOOL tagged = cl->tv118Tagged && session->_advanceEnabled;
    const unsigned remaining = cl->tv118Sent - cl->tv118Ack;
    const BOOL push = cl->tv124Tagged;
    if (push) {
        if (!tagged || !session->_pushEnabled || !tv124Accept(cl)) {
            session->_failurePhase = @"push-sequence";
            return FALSE;
        }
        session->_pushHeaderAt = headerAt;
    }
    const BOOL matched = !push && tagged && tv118Accept(cl, &timing);
    if (!atomic_load(&session->_cancel) && tv122Confirm(cl,matched || push)) {
        // A tap may have arrived after authentication but before the first tag.
        if ((session->_sourceToken & 1u) && !tv122SendMarker(cl,session->_sourceToken)) {
            session->_failurePhase = @"source-write";
            return FALSE;
        }
        session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=sourceSync peerMarker=1 active=%u run=%u | Server hỗ trợ mốc đo A11",
            session->_sourceToken & 1u,session->_sourceToken >> 1]);
    }
    TV119Prime prime = TV119Skipped;
    if (matched && !atomic_load(&session->_cancel)) {
        prime = tv119Prime(cl, &session->_requests, flags, size);
        if (prime == TV119Failed) {
            session->_failurePhase = @"window-header-write";
            return FALSE;
        }
        if (prime == TV119Primed) {
            session->_primedTotal++;
            session->_longestEarlyWrite = MAX(session->_longestEarlyWrite, CACurrentMediaTime() - headerAt);
        }
    } else if (!tagged && tv117MayAdvance(&session->_requests, session->_advanceEnabled, cl->tv117SingleRect,
                        cl->tv117NextSent, cl->requestedResize, flags, size) &&
        !atomic_load(&session->_cancel)) {
        if (!SendIncrementalFramebufferUpdateRequest(cl)) {
            session->_failurePhase = @"early-request-write";
            return FALSE;
        }
        cl->tv117NextSent = TRUE;
        session->_earlyRequests++;
        session->_longestEarlyWrite = MAX(session->_longestEarlyWrite, CACurrentMediaTime() - headerAt);
    }
    TV120Tail tail = {.client = cl, .policy = &session->_requests,
                      .cancelled = &session->_cancel, .flags = flags, .size = size, .wake = wake};
    TV108ReadResult read = tv120ReadBody(&tail, matched && prime == TV119Skipped,
        payload.mutableBytes, idleTimeoutMs, frameDeadlineMs);
    if (session->_failurePhase) return FALSE;
    if (tail.prime == TV119Failed) {
        session->_failurePhase = @"window-tail-write";
        return FALSE;
    }
    if (read.status != TV108ReadComplete)
        return h264ReadFailure(session, @"payload-read", h264ReadReason(read.status), size, read);
    CFTimeInterval now = CACurrentMediaTime();
    if (session->_lastH264Read > 0)
        session->_longestReceiveGap = MAX(session->_longestReceiveGap, now - session->_lastH264Read);
    // headerGap includes waiting since the previous complete body. The
    // body interval starts after the header, so it does not count it twice.
    session->_pendingTrace = (TV126Trace){
        .frame=session->_h264FramesReceived+1, .seq=push ? cl->tv124Last : 0, .bytes=size,
        .headerGapMs=headerGapMs, .bodyMs=(now-headerAt)*1000.0,
        .receiveGapMs=session->_lastH264Read>0 ? (now-session->_lastH264Read)*1000.0 : 0,
        .completeAt=now
    };
    session->_lastH264Read = now;
    if (tail.watched) ++session->_tailEligibleTotal;
    if (tail.prime == TV119Primed) ++session->_tailPrimedTotal;
    uint64_t frame = ++session->_h264FramesReceived;
    int64_t readMs = headerRead.elapsedMs + read.elapsedMs;
    tv117ReadDone(&session->_requests, readMs);
    if (session->_sampleStarted > 0) tv123Read(&session->_sampleReads, size, readMs);
    if (readMs > 16) session->_readsOver16++;
    if (readMs > session->_longestReadMs) {
        session->_slowReadFrame = frame;
        session->_slowReadBytes = size;
        session->_slowReadChunks = read.chunks;
        session->_slowReadPauseMs = read.maxPauseMs;
        session->_longestReadMs = readMs;
    }
    if (frame == 1 || frame % 120 == 0 || size >= 65536 || (flags & 3)) {
        session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=received frame=%llu received=%zu reset=%d headerMs=%lld firstMs=%lld lastMs=%lld",
            (unsigned long long)frame, read.bytes, (flags & 3) != 0, (long long)headerRead.elapsedMs,
            (long long)read.firstMs, (long long)read.lastMs]);
    }
    if (push) {
        ++session->_pushFrames;
        if (session->_pushFrames == 1 || cl->tv124Last % 120 == 0 || headerGapMs >= 80 ||
            readMs > 33 || (flags & 3))
            session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=push frame=%llu seq=%u serverMs=%.2f headerGapMs=%.2f readMs=%lld pauseMs=%lld payload=%u reset=%d",
                (unsigned long long)frame, cl->tv124Last, cl->tv118ServiceUs / 1000.0,
                headerGapMs, (long long)readMs, (long long)read.maxPauseMs, size, (int)(flags & 3)]);
    } else if (tagged) {
        if (matched) {
            ++session->_taggedTotal;
            if (session->_requests.cooldown) ++session->_singleTargetTotal;
            session->_maxRequestWriteMs = MAX(session->_maxRequestWriteMs, timing.sendMs);
            if (timing.outsideMs > session->_maxOutsideMs) {
                session->_maxOutsideMs = timing.outsideMs;
                session->_outsideFrame = frame;
                session->_outsideRequest = cl->tv118Ack;
            }
            if (session->_taggedTotal == 1 || frame % 120 == 0 || headerGapMs >= 80 || readMs > 33 || tail.left) {
                session.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=window frame=%llu request=%u remaining=%u primed=%d payload=%u requestWriteMs=%.2f requestToHeaderMs=%.2f serverMs=%.2f outsideMs=%.2f headerGapMs=%.2f readMs=%lld tailBytes=%u tailAtMs=%lld tailWriteUs=%llu pauseMs=%lld",
                    (unsigned long long)frame, cl->tv118Ack, remaining, (int)(prime == TV119Primed), size,
                    timing.sendMs, timing.toHeaderMs, timing.serverMs, timing.outsideMs, headerGapMs, (long long)readMs, tail.left, (long long)tail.atMs,
                    (unsigned long long)tail.writeUs, (long long)read.maxPauseMs]);
            }
        } else {
            ++session->_unmatchedTotal;
        }
    }
    // A buffered body may complete without entering poll. Send pending
    // input before synchronous decode, even when early requests are off.
    if (!tv121Flush(cl,false)) return FALSE;
    session->_pendingH264 = payload;
    session->_pendingH264Flags = flags;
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
        if (s->_pendingH264) {
            // A second request already in flight overlaps the current decode.
            const BOOL window = cl->tv118OwnNext;
            if (!cl->tv124Tagged && (!window || cl->tv118Sent != cl->tv118Ack)) s->_requestBeforeDecode++;
            decodePendingH264(s, cl->width, cl->height, cl->tv124Tagged ? cl : NULL);
            if (atomic_load(&s->_cancel) || s->_refreshWriteFailed) return;
            const bool refresh = !cl->requestedResize && tv117RefreshDue(&s->_requests, CACurrentMediaTime());
            if (cl->tv124Tagged) {
                if (cl->tv118OwnNext && !tv125Feedback(s,cl,refresh)) return;
            } else if (window) {
                if (!tv118Complete(cl, &s->_requests, refresh)) {
                    s->_failurePhase = @"window-request-write";
                    s->_refreshWriteFailed = YES;
                    return;
                }
                if (cl->tv118Sent - cl->tv118Ack == 2u) ++s->_twoPendingTotal;
            } else if (refresh && !SendFramebufferUpdateRequest(cl, 0, 0, cl->width, cl->height, FALSE)) {
                s->_failurePhase = @"refresh-write";
                s->_refreshWriteFailed = YES;
                return;
            }
            if (refresh) {
                s->_refreshRequests++;
                s.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=refresh frame=%llu total=%u",
                    (unsigned long long)s->_h264FramesReceived, s->_refreshRequests]);
            }
        }
        BOOL pixels = s->_rawRect && !s->_videoRect;
        s->_videoRect = s->_rawRect = NO;
        if (!pixels) return;
        tv125End(s,"raw");
        tv119VideoClass(s, cl, NO);
        s->_requests = (TV117Request){0};
        s->_lastH264Read = 0;
        if (s->_displayingH264) {
            s.log(@"v0.3.41 RFB50 fallback=image-rfb");
            clearLatest(s);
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
- (instancetype)init {
    if ((self=[super init])) {
        atomic_init(&_cancel,false);
        _lanSocket = -1;
        tv121Open(_inputSignal);
    }
    return self;
}
- (void)dealloc { tv121Close(_inputSignal); }
- (void)stop {
    atomic_store(&_cancel,true);
    [self.audioReceiver stop];
    @synchronized(self) {
        if (_lanSocket >= 0) shutdown(_lanSocket, SHUT_RDWR);
    }
    tv121Notify(_inputSignal);
    clearLatest(self);
}
- (void)submitHand:(TVMTFrame)hand {
    const double at=CACurrentMediaTime();
    @synchronized(self) {
        if (atomic_load(&_cancel)) return;
        const bool empty=!_input.count;
        if (self.multi) tvmtEnqueue(&_input,hand,at);
        else tv121Pointer(&_input,hand.x[0],hand.y[0],hand.mask&1,at);
        if (empty && _useH264) tv121Notify(_inputSignal);
    }
}
- (void)key:(uint32_t)key down:(BOOL)down {
    @synchronized(self) {
        if (atomic_load(&_cancel)) return;
        const bool empty = !_input.count;
        tv121Key(&_input,key,down,CACurrentMediaTime());
        if (empty && _useH264) tv121Notify(_inputSignal);
    }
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
            cl->appData.encodingsString = self.useH264
                ? (self->_pushEnabled ? "openh264 tvw2 tvsr1 tvp1 tvi1 tight zrle hextile raw" :
                   self->_advanceEnabled ? "openh264 tvw2 tvsr1 tight zrle hextile raw" : "openh264 tight zrle hextile raw")
                : "tight zrle hextile copyrect raw";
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
            self.multi=tvmtSupports(cl->desktopName);
            self.log(self.multi ? @"v0.3.41 RFB phase=multitouch enabled=1 slots=5" :
                                  @"v0.3.41 RFB phase=multitouch enabled=0 slots=1");
            if (self.receiveAudio && !atomic_load(&self->_cancel)) {
                TV129Receiver *audio = [TV129Receiver new];
                audio.audioPolicy = self.audioPolicy;
                if ([audio start:cl log:self.log state:self.audioState]) {
                    self.audioReceiver = audio;
                    if (atomic_load(&self->_cancel)) [audio stop];
                } else {
                    self.log(@"v0.3.41 RAOP phase=unavailable | Cần Server V10.29 và kết nối Wi-Fi nội bộ.");
                    self.audioState(@"Chỉ có hình · Kiểm tra Wi-Fi và Server V10.29");
                }
            }
            self->_connectedAt = CACurrentMediaTime();
            self.status(@"Đã kết nối",YES);
            BOOL ok=YES;
            while(!atomic_load(&self->_cancel)&&ok){
                @autoreleasepool {
                    if (!tv121Flush(cl,false)) { ok=NO; break; }
                    if (atomic_load(&self->_cancel)) break;
                    errno = 0;
                    int n;
                    if (self.useH264 && cl->buffered) n = 1;
                    else if (self.useH264 && self->_inputSignal[0] >= 0 && !cl->tlsSession && cl->serverPort != -1) {
                        const TV108Wake wake = {self->_inputSignal[0],tv121Flush,cl};
                        n = tv108WaitReadable(cl->sock,12,&wake,false);
                        if (n < 0 && errno == EINTR) continue;
                    } else n = WaitForMessage(cl,12000);
                    if (atomic_load(&self->_cancel)) break;
                    if (n < 0) {
                        if (!self->_failurePhase) self->_failurePhase = @"socket-wait";
                        ok = NO;
                    } else if (n > 0) {
                        errno = 0;
                        const uint32_t prior140=cl->tv140Seen;
                        if (!HandleRFBServerMessage(cl) || self->_refreshWriteFailed) {
                            if (!self->_failurePhase) self->_failurePhase = @"rfb-message-read";
                            ok = NO;
                        } else if (prior140!=cl->tv140Seen) {
                            self->_lastIdle140=CACurrentMediaTime();
                        }
                    }
                }
            }
            int terminalError = self->_h264FailureReason ? self->_h264FailureError : errno;
            [self.audioReceiver stop];
            self.audioReceiver = nil;
            if (ok && self.multi) {
                TVMTFrame cancel={.width=1,.height=1,.cancel=true};
                uint8_t packet[TVMTSize];
                tvmtPack(&cancel,packet);
                WriteToRFBServer(cl,(const char *)packet,sizeof(packet));
            } else if (ok) SendPointerEvent(cl,0,0,0);
            clearLatest(self);
            if (self->_sourceToken & 1u) {
                self.log([NSString stringWithFormat:@"v0.3.41 RFB phase=source event=end source=UNMARKED run=%u frame=%llu reason=disconnect | Kết thúc đo A11",self->_sourceToken>>1,(unsigned long long)self->_h264FramesReceived]);
            }
            if (self.useH264) {
                tv121ReportInput(self);
                tv125End(self,"close");
                self.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=closed140 offered=%d seen=%u",
                    (int)(cl->tv140Offered != 0),(unsigned)cl->tv140Seen]);
                self.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=pushSummary offered=%d pushed=%llu total=%llu resizes=%u",
                    (int)self->_pushEnabled, (unsigned long long)self->_pushFrames,
                    (unsigned long long)self->_h264FramesReceived, self->_resizeCount]);
                dispatch_async(dispatch_get_main_queue(), ^{ self->_exportSnapshot = (TV123Snapshot){0}; });
                self.log(tv123Summary(TVDirect,self->_sourceTotals[TVDirect],self->_sampleReceived,NO));
                self.log(tv123Summary(TVRemote,self->_sourceTotals[TVRemote],self->_sampleReceived,NO));
                self.log([NSString stringWithFormat:@"v0.3.41 RFB50 phase=sourceExcluded samples=%u | Bỏ qua khoảng đổi lượt, xen kẽ hoặc chưa rõ nguồn",self->_excludedSamples]);
            }
            @synchronized (self) { self->_input.count = 0; }
            // Wait for any already-running UI submission by ordering the final
            // counters after it on the main queue, without blocking the reader.
            BOOL userStop = atomic_load(&self->_cancel);
            dispatch_async(dispatch_get_main_queue(), ^{
                self.log([NSString stringWithFormat:@"v0.3.41 RFB ended mode=%@ phase=%@ reason=%@ errno=%d received=%llu decoded=%u submitted=%u decodeDrops=%u renderDrops=%u pointer=%u key=%u requestBeforeDecode=%u inlineDecodes=%u replacedTotal=%u discardedTotal=%u submitFailuresTotal=%u earlyTotal=%u refreshTotal=%u windowTotal=%u twoPendingTotal=%u unmatchedTotal=%u primedTotal=%u tailEligibleTotal=%u tailPrimedTotal=%u",
                    self.useH264 ? @"H264" : @"RFB", userStop ? @"user-stop" : (self->_failurePhase ?: @"unknown"),
                    self->_h264FailureReason ?: @"-", ok ? 0 : terminalError, (unsigned long long)self->_h264FramesReceived,
                    self->_videoFrames, self->_submitted, self->_decodeDrops, self->_presentationDrops,
                    self->_pointerEvents, self->_keyEvents, self->_requestBeforeDecode, self->_inlineDecodes,
                    self->_replaced, self->_discarded, self->_submitFailures, self->_earlyRequests, self->_refreshRequests,
                    self->_taggedTotal, self->_twoPendingTotal, self->_unmatchedTotal, self->_primedTotal, self->_tailEligibleTotal, self->_tailPrimedTotal]);
            });
            self->_pendingH264 = nil;
            [self.decoder reset];
            rfbClientCleanup(cl);free(self->_pixels);self->_pixels=NULL;
            self.status(atomic_load(&self->_cancel)?@"Đã ngắt kết nối":@"Mất kết nối",NO);
        }
    });
}
@end

// The probe has its own short-lived session. A normal viewer never sends a
// TVL1 request, and a probe never registers a decoder or requests a frame.
static bool tvLANStopped(void *context) {
    VNCSession *s = (__bridge VNCSession *)context;
    return atomic_load(&s->_cancel);
}
static void tvLANProgress(void *context, unsigned phase, const TVLANResult *r) {
    VNCSession *s = (__bridge VNCSession *)context;
    NSString *line = phase == 1 ?
        [NSString stringWithFormat:@"Độ trễ khứ hồi %.1f ms\nĐang đo A11 → A14… (1/2)", r->medianUs / 1000.] :
        [NSString stringWithFormat:@"A11 → A14 đạt %.1f Mbps\nĐang đo A14 → A11… (2/2)", tvLANMbps(r->down)];
    s.status(line, YES);
}
static NSString *tvLANReportLine(VNCSession *s, NSString *direction, TVLANRate r) {
    double mbps = tvLANMbps(r);
    s.log([NSString stringWithFormat:@"v0.3.41 TVL1 direction=%@ blockBytes=32768 Mbps=%.2f MBps=%.2f bytes=%u elapsedUs=%u windows=%u lowKbps=%u maxGapUs=%u",
        direction, mbps, mbps/8., r.bytes, r.elapsedUs, r.windows, r.lowKbps, r.maxGapUs]);
    NSString *low = r.windows ? [NSString stringWithFormat:@"Thấp nhất trong 1 giây %.1f Mbps · ", r.lowKbps / 1000.] : @"";
    return [NSString stringWithFormat:@"%@   %.1f Mbps (%.2f MB/s)\n%@Khoảng cách nhận hai khối lớn nhất %.1f ms",
        direction, mbps, mbps/8., low, r.maxGapUs/1000.];
}
static NSString *tvLANTest(VNCSession *s, rfbClient *cl) {
    struct in_addr peer;
    if (inet_pton(AF_INET, s.host.UTF8String, &peer) != 1 || !tvLANWiFi(peer, NULL))
        return @"Kiểm tra IPv4 của A11. Hai máy cần cùng mạng Wi-Fi hoặc dùng điểm truy cập A14.";
    if (!cl) return @"Không tạo được phiên đo.";
    cl->GetPassword = passwordFor;
    cl->appData.shareDesktop = TRUE;
    cl->connectTimeout = 4;
    cl->readTimeout = 4;
    cl->serverPort = s.port;
    free(cl->serverHost);
    cl->serverHost = strdup(s.host.UTF8String);
    if (!cl->serverHost) return @"Không đủ bộ nhớ.";
    rfbClientSetClientData(cl, &sessionTag, (__bridge void *)s);
    const uint32_t schemes[] = {rfbVncAuth};
    SetClientAuthSchemes(cl, schemes, 1);
    if (atomic_load(&s->_cancel) || !ConnectToRFBServer(cl, cl->serverHost, cl->serverPort))
        return @"Không kết nối được. Kiểm tra Server, IP, cổng và quyền Mạng cục bộ.";
    if (!tvLANSocketOnWiFi(cl->sock)) return @"Đường truyền không đi qua Wi-Fi nội bộ.";
    int one = 1;
    if (setsockopt(cl->sock, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one)))
        return @"Không thiết lập được kết nối đo.";
    @synchronized(s) { s->_lanSocket = cl->sock; }
    if (atomic_load(&s->_cancel) || !InitialiseRFBConnection(cl) || cl->authScheme != rfbVncAuth)
        return @"Không xác thực được. Kiểm tra mật khẩu VNC.";
    if (cl->buffered || cl->tlsSession) return @"Phiên VNC không tương thích với phép đo.";
    TVLANLink link = {cl->sock, (__bridge void *)s, tvLANStopped, tvLANProgress, 0, false};
    TVLANResult result;
    if (!tvLANRun(&link, false, &result)) {
        const int error = errno;
        s.log([NSString stringWithFormat:@"v0.3.41 TVL1 phase=stopped confirmed=%d errno=%d",link.confirmed,error]);
        if (!link.confirmed) return @"Server chưa xác nhận phép đo. Cần Server V10.25 hỗ trợ đo Wi-Fi. Hãy ngắt các phiên xem khác.";
        if (error == ETIMEDOUT) return @"Đo quá thời gian. Hãy kiểm tra Wi-Fi rồi đo lại.";
        return @"Phép đo bị gián đoạn. Chưa có đủ dữ liệu cho cả hai chiều.";
    }
    if (atomic_load(&s->_cancel)) return @"Đã hủy đo.";
    NSString *down = tvLANReportLine(s, @"A11 → A14", result.down);
    NSString *up = tvLANReportLine(s, @"A14 → A11", result.up);
    s.log([NSString stringWithFormat:@"v0.3.41 TVL1 phase=done run=%08x rttMedianMs=%.2f downMbps=%.2f upMbps=%.2f",
        result.run, result.medianUs/1000., tvLANMbps(result.down), tvLANMbps(result.up)]);
    return [NSString stringWithFormat:@"%@\n\n%@\n\nĐộ trễ khứ hồi khi rảnh %.1f ms (trung vị 9 lần)", down, up, result.medianUs/1000.];
}

@interface RemoteCanvas : UIView {
    UITouch *__strong _fingers[TVMTCount];
    TVMTFrame _hand;
    CGSize _layoutSize;
}
@property(nonatomic,strong) UIImage *image;
@property(nonatomic,strong) AVSampleBufferDisplayLayer *videoLayer;
- (BOOL)showVideoPixel:(CVPixelBufferRef)pixel reset:(BOOL)reset;
@property(nonatomic) int pixelW,pixelH;
@property(nonatomic,copy) void (^submitHand)(TVMTFrame);
@property(nonatomic) BOOL viewOnly,multi;
- (void)releaseTouch;
@end
static BOOL tv104ShowPixel(AVSampleBufferDisplayLayer *layer, CVPixelBufferRef pixel);

@implementation RemoteCanvas
- (CGRect)imageRect {
    TV131Rect r=tv131Fit(self.bounds.size.width,self.bounds.size.height,_pixelW,_pixelH);
    return CGRectMake(r.x,r.y,r.width,r.height);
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
    if (!CGSizeEqualToSize(_layoutSize,self.bounds.size)) {
        [self releaseTouch];
        _layoutSize=self.bounds.size;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _videoLayer.frame = [self imageRect];
    [CATransaction commit];
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect { [[UIColor blackColor]setFill];UIRectFill(rect);[_image drawInRect:[self imageRect]]; }
- (void)updateContacts:(NSSet<UITouch *> *)changed phase:(UITouchPhase)phase {
    if (_viewOnly || !_submitHand || (!_image && (!_videoLayer || _videoLayer.hidden))) return;
    CGRect rect=[self imageRect];
    if (CGRectIsEmpty(rect) || _pixelW>UINT16_MAX || _pixelH>UINT16_MAX) return;
    if (!_hand.mask) _hand=(TVMTFrame){.width=(uint16_t)_pixelW,.height=(uint16_t)_pixelH};
    BOOL dirty=NO;
    for (UITouch *touch in changed) {
        CGPoint p=[touch locationInView:self];
        int slot=0;
        if (phase==UITouchPhaseBegan) {
            if (!CGRectContainsPoint(rect,p)) continue;
            int limit=_multi ? TVMTCount : 1;
            while (slot<limit && _fingers[slot]) ++slot;
            if (slot==limit) continue;
            _fingers[slot]=touch;
            _hand.mask|=1u<<slot;
        } else {
            while (slot<TVMTCount && _fingers[slot]!=touch) ++slot;
            if (slot==TVMTCount) continue;
        }
        _hand.x[slot]=tv131Pixel(p.x,rect.origin.x,rect.size.width,_pixelW);
        _hand.y[slot]=tv131Pixel(p.y,rect.origin.y,rect.size.height,_pixelH);
        if (phase==UITouchPhaseEnded) {
            _hand.mask&=~(1u<<slot);
            _fingers[slot]=nil;
        }
        dirty=YES;
    }
    if (dirty) _submitHand(_hand);
}
- (void)touchesBegan:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { [self updateContacts:t phase:UITouchPhaseBegan]; }
- (void)touchesMoved:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { [self updateContacts:t phase:UITouchPhaseMoved]; }
- (void)touchesEnded:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { [self updateContacts:t phase:UITouchPhaseEnded]; }
- (void)touchesCancelled:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { [self releaseTouch]; }
- (void)releaseTouch {
    if (_hand.mask && _submitHand) {
        TVMTFrame cancel=_hand; cancel.mask=0; cancel.cancel=true;
        _submitHand(cancel);
    }
    for (int i=0;i<TVMTCount;i++) _fingers[i]=nil;
    _hand=(TVMTFrame){0};
}
- (void)willMoveToWindow:(UIWindow *)window {
    if (!window) [self releaseTouch];
    [super willMoveToWindow:window];
}
@end

static UIColor *accent(void){return [UIColor colorWithRed:.27 green:.83 blue:.78 alpha:1];}
static UILabel *label(NSString *s,CGFloat size,BOOL bold){UILabel*l=[UILabel new];l.text=s;l.font=bold?[UIFont boldSystemFontOfSize:size]:[UIFont systemFontOfSize:size];l.textColor=UIColor.labelColor;l.numberOfLines=0;return l;}
static UIStackView *stack(NSArray *v,CGFloat space){UIStackView*s=[[UIStackView alloc]initWithArrangedSubviews:v];s.axis=UILayoutConstraintAxisVertical;s.spacing=space;s.translatesAutoresizingMaskIntoConstraints=NO;return s;}
static UIButton *button(NSString *title,id target,SEL sel) {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *c=[UIButtonConfiguration filledButtonConfiguration];
    c.title=title;
    c.baseBackgroundColor=accent();
    c.baseForegroundColor=UIColor.blackColor;
    c.cornerStyle=UIButtonConfigurationCornerStyleLarge;
    b.configuration=c;
    NSLayoutConstraint *height=[b.heightAnchor constraintGreaterThanOrEqualToConstant:46];
    // Let UIStackView collapse hidden actions when disconnected.
    height.priority=UILayoutPriorityRequired-1;
    height.active=YES;
    [b addTarget:target action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}
static UITextField *field(NSString *placeholder,NSString *value,BOOL secret){UITextField*t=[UITextField new];t.borderStyle=UITextBorderStyleRoundedRect;t.placeholder=placeholder;t.text=value;t.secureTextEntry=secret;t.autocapitalizationType=UITextAutocapitalizationTypeNone;t.autocorrectionType=UITextAutocorrectionTypeNo;t.clearButtonMode=UITextFieldViewModeWhileEditing;[t.heightAnchor constraintGreaterThanOrEqualToConstant:48].active=YES;return t;}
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
@interface TV131ViewerController : UIViewController
@property(nonatomic) BOOL immersive;
@property(nonatomic) TV138Axis axis;
@property(nonatomic,strong) UIView *stage;
@property(nonatomic,strong) RemoteCanvas *canvas;
@property(nonatomic,strong) UIButton *fullButton;
@property(nonatomic,strong) UILabel *placeholder;
@end
@implementation TV131ViewerController
- (BOOL)prefersHomeIndicatorAutoHidden { return _immersive; }
- (BOOL)prefersStatusBarHidden { return _immersive; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    if (_axis == TV138Portrait) return UIInterfaceOrientationMaskPortrait;
    if (_axis == TV138Landscape) return UIInterfaceOrientationMaskLandscape;
    return UIInterfaceOrientationMaskAllButUpsideDown;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect area = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    if (!_immersive) {
        // The picture occupies everything between the status bar and the tabs.
        area.origin.y += safe.top;
        area.size.height = MAX(0, area.size.height - safe.top - safe.bottom);
        safe.top = safe.bottom = 0;
    }
    BOOL left = self.view.window.windowScene.interfaceOrientation == UIInterfaceOrientationLandscapeLeft;
    TV138Layout r = tv138Layout(_axis, area.size.width, area.size.height,
        safe.top, safe.bottom, safe.left, safe.right, left);
    CGAffineTransform rotation = CGAffineTransformMakeRotation(r.turn * M_PI_2);
    CGRect bounds = CGRectMake(0, 0, r.width, r.height);
    if (!CGAffineTransformEqualToTransform(_stage.transform, rotation) ||
        !CGRectEqualToRect(_stage.bounds, bounds)) [_canvas releaseTouch];
    // Transform a common parent so locationInView: on the canvas remains exact.
    // Never set the frame of a transformed view.
    [UIView performWithoutAnimation:^{
        self.stage.bounds = bounds;
        self.stage.center = CGPointMake(CGRectGetMidX(area), CGRectGetMidY(area));
        self.stage.transform = rotation;
        self.canvas.frame = bounds;
        self.placeholder.frame = bounds;
        TV131Rect button = tv139Button(r, self.immersive, self.canvas.pixelW, self.canvas.pixelH);
        self.fullButton.frame = CGRectMake(button.x, button.y, button.width, button.height);
    }];
}
@end

@interface MainController : UITabBarController <UITextFieldDelegate, UITabBarControllerDelegate>
@property(nonatomic,strong) UITextField *hostField,*portField,*passwordField;
@property(nonatomic,strong) UILabel *connectionState;
@property(nonatomic,strong) RemoteCanvas *canvas;
@property(nonatomic,strong) UITextView *logs;
@property(nonatomic,strong) NSDateFormatter *logClock;
@property(nonatomic) BOOL logRefreshPending;
@property(nonatomic,strong) VNCSession *session;
@property(nonatomic,strong) UIViewController *connection,*logVC,*settingsVC;
@property(nonatomic,strong) TV131ViewerController *viewer;
@property(nonatomic) UIInterfaceOrientation previousOrientation;
@property(nonatomic,strong) NSMutableArray<NSString*> *entries;
@property(nonatomic) BOOL connected,full;
@property(nonatomic,strong) UIButton *connectButton, *lanButton;
@property(nonatomic,strong) UILabel *lanResult;
@property(nonatomic,strong) VNCSession *lanSession;
@property(nonatomic,strong) UIButton *keyboardButton;
@property(nonatomic,strong) UISwitch *h264Switch;
@property(nonatomic,strong) UISwitch *reconnectSwitch;
@property(nonatomic,strong) UISwitch *advanceSwitch;
@property(nonatomic,strong) UISwitch *pushSwitch;
@property(nonatomic,strong) UISwitch *audioSwitch;
@property(nonatomic,strong) UISegmentedControl *audioMode;
@property(nonatomic,strong) UILabel *audioStatus;
@property(nonatomic) BOOL reconnectPending;
@end
@implementation MainController
- (void)viewDidLoad{
    [super viewDidLoad];self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;self.view.tintColor=accent();self.tabBar.tintColor=accent();_entries=[NSMutableArray array];
    [self makeConnection];[self makeViewer];[self makeLogs];[self makeSettings];
    self.viewControllers=@[_connection,_viewer,_logVC,_settingsVC];
    self.delegate = self;
    [[NSNotificationCenter defaultCenter]addObserver:self selector:@selector(backgrounded) name:UIApplicationWillResignActiveNotification object:nil];
    [self addLog:@"Receiver v0.3.41 · RFB native · LAN"];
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
    _keyboardButton=button(@"Bàn phím",self,@selector(showKeyboard));
    _keyboardButton.hidden=YES;
    _audioStatus=label(@"",13,NO);
    _audioStatus.textColor=accent();
    _audioStatus.hidden=YES;
    _lanButton = button(@"Đo Wi-Fi nội bộ",self,@selector(measureLAN));
    _lanButton.accessibilityHint = @"Đo hai chiều giữa A11 và A14 khi chưa kết nối điều khiển.";
    _lanResult = label(@"Đo trước khi điều khiển. Hai máy cùng mạng Wi-Fi hoặc A11 kết nối điểm truy cập A14. Mỗi lượt khoảng 12 giây.",14,NO);
    _lanResult.accessibilityTraits |= UIAccessibilityTraitUpdatesFrequently;
    _lanResult.textColor = UIColor.secondaryLabelColor;
    _h264Switch = [UISwitch new];
    _h264Switch.on = YES;
    _reconnectSwitch = [UISwitch new];
    _reconnectSwitch.on = YES;
    UIStackView *reconnect = [[UIStackView alloc] initWithArrangedSubviews:
        @[label(@"Tự kết nối lại RFB", 15, YES), _reconnectSwitch]];
    reconnect.alignment = UIStackViewAlignmentCenter;
    reconnect.distribution = UIStackViewDistributionEqualSpacing;
    _reconnectSwitch.accessibilityLabel = @"Tự kết nối lại RFB";
    UIStackView *h264Row = [[UIStackView alloc] initWithArrangedSubviews:@[label(@"H.264 (thử nghiệm RFB)", 15, YES), _h264Switch]];
    h264Row.alignment = UIStackViewAlignmentCenter;
    h264Row.distribution = UIStackViewDistributionEqualSpacing;
    _h264Switch.accessibilityLabel = @"H.264 qua RFB";
    UILabel *note=label(@"Chỉ dùng trên Wi-Fi nội bộ tin cậy. RFB cổ điển không mã hóa luồng hình ảnh. Mật khẩu không được lưu.",13,NO);note.textColor=UIColor.secondaryLabelColor;
    [self scroll:stack(@[label(@"TrollVNC Receiver",30,YES),h264Row,reconnect,_connectionState,_audioStatus,_keyboardButton,label(@"Địa chỉ IP",14,YES),_hostField,label(@"Cổng TCP",14,YES),_portField,label(@"Mật khẩu",14,YES),_passwordField,_connectButton,_lanButton,_lanResult,note,label(@"v0.3.41 · Native RFB",12,NO)],13) in:_connection];
}
- (void)makeViewer{
    _viewer=[TV131ViewerController new];
    _viewer.title=@"Điều khiển";
    _viewer.tabBarItem=[[UITabBarItem alloc] initWithTitle:_viewer.title image:[UIImage systemImageNamed:@"display"] selectedImage:nil];
    _viewer.view.backgroundColor=UIColor.blackColor;
    _canvas=[RemoteCanvas new];
    _canvas.backgroundColor=UIColor.blackColor;
    _viewer.stage = [UIView new];
    [_viewer.view addSubview:_viewer.stage];
    _viewer.canvas = _canvas;
    [_viewer.stage addSubview:_canvas];
    _canvas.contentMode=UIViewContentModeRedraw;
    _canvas.multipleTouchEnabled=YES;
    __weak typeof(self) weak = self;
    _canvas.submitHand = ^(TVMTFrame hand) { [weak.session submitHand:hand]; };
    UILabel *placeholder = label(@"Chưa kết nối",15,NO);
    placeholder.textAlignment = NSTextAlignmentCenter;
    placeholder.textColor = UIColor.secondaryLabelColor;
    _viewer.placeholder = placeholder;
    [_viewer.stage addSubview:placeholder];

    UIButton *full = [UIButton buttonWithType:UIButtonTypeSystem];
    full.tintColor = UIColor.whiteColor;
    full.backgroundColor = [UIColor colorWithWhite:0 alpha:.48];
    full.layer.cornerRadius = 22;
    full.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    full.layer.borderColor = [UIColor colorWithWhite:1 alpha:.40].CGColor;
    [full setImage:[UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right"] forState:UIControlStateNormal];
    full.accessibilityLabel = @"Toàn màn hình";
    full.hidden = YES;
    [full addTarget:self action:@selector(toggleFull) forControlEvents:UIControlEventTouchUpInside];
    _viewer.fullButton = full;
    [_viewer.stage addSubview:full];
}
- (void)makeLogs{
    _logVC=[self page:@"Nhật ký" icon:@"doc.text"];_logs=[UITextView new];_logs.editable=NO;_logs.font=[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];_logs.backgroundColor=UIColor.secondarySystemBackgroundColor;_logs.translatesAutoresizingMaskIntoConstraints=NO;
    UIStackView*s=stack(@[label(@"Nhật ký",28,YES),button(@"Xuất nhật ký TXT",self,@selector(exportLog)),_logs],10);[_logVC.view addSubview:s];UILayoutGuide*g=_logVC.view.safeAreaLayoutGuide;[NSLayoutConstraint activateConstraints:@[[s.topAnchor constraintEqualToAnchor:g.topAnchor constant:14],[s.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-10],[s.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:14],[s.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-14]]];
}
- (void)advanceChanged:(UISwitch *)sender {
    _pushSwitch.enabled = sender.isOn && !_session;
}
- (void)audioChanged:(UISwitch *)sender {
    _audioMode.enabled = sender.isOn && !_session;
}
- (void)makeSettings{
    _settingsVC=[self page:@"Cài đặt" icon:@"gearshape"];UISwitch *sw=[UISwitch new];
    sw.on = NO;
    [sw addTarget:self action:@selector(viewOnlyChanged:) forControlEvents:UIControlEventValueChanged];UIStackView*row=[[UIStackView alloc]initWithArrangedSubviews:@[label(@"Chỉ xem (không điều khiển)",16,YES),sw]];row.axis=UILayoutConstraintAxisHorizontal;row.alignment=UIStackViewAlignmentCenter;row.distribution=UIStackViewDistributionEqualSpacing;
    _audioSwitch = [UISwitch new];
    _audioSwitch.on = YES;
    _audioSwitch.accessibilityLabel = @"Nhận AirPlay từ A11";
    UIStackView *audioRow = [[UIStackView alloc] initWithArrangedSubviews:@[
        label(@"Nhận AirPlay từ A11",16,YES),_audioSwitch]];
    audioRow.alignment = UIStackViewAlignmentCenter;
    audioRow.distribution = UIStackViewDistributionEqualSpacing;
    audioRow.spacing = 12;
    _audioMode = [[UISegmentedControl alloc] initWithItems:@[@"Đồng bộ", @"450 ms", @"250 ms", @"150 ms"]];
    _audioMode.selectedSegmentIndex = TV134Sync;
    _audioMode.enabled = _audioSwitch.isOn;
    _audioMode.accessibilityLabel = @"Chế độ phát AirPlay";
    [_audioSwitch addTarget:self action:@selector(audioChanged:) forControlEvents:UIControlEventValueChanged];
    UILabel *audioHint = label(@"Nhận AirPlay được bật sẵn. Chọn chế độ trước khi kết nối. Xem video chọn Đồng bộ. Chơi game thử 150 ms. Khi thiếu gói, máy yêu cầu gửi lại ngay. Nếu tiếng bị dồn, máy tạm phát nhanh hơn 1–3% sau khi mạng ổn định. Âm có thể cao hơn một chút. Nếu tiếng vẫn ngắt, hãy ngắt kết nối rồi chọn 250 ms hoặc 450 ms. Các mốc này là thời gian chờ phát dự kiến. Độ trễ thực tế có thể khác.\n\nTrên A11, mở ô phát nhạc trong Trung tâm điều khiển → AirPlay → TrollVNC A14. Giữ Receiver đang mở.",14,NO);
    audioHint.textColor = UIColor.secondaryLabelColor;
    _advanceSwitch = [UISwitch new];
    _advanceSwitch.on = YES;
    _advanceSwitch.accessibilityLabel = @"Yêu cầu khung H.264 sớm";
    UIStackView *advance = [[UIStackView alloc] initWithArrangedSubviews:@[
        label(@"Yêu cầu khung H.264 sớm",16,YES), _advanceSwitch]];
    advance.axis = UILayoutConstraintAxisHorizontal;
    advance.alignment = UIStackViewAlignmentCenter;
    advance.distribution = UIStackViewDistributionEqualSpacing;
    advance.spacing = 12;
    _pushSwitch = [UISwitch new];
    _pushSwitch.on = YES;
    _pushSwitch.accessibilityLabel = @"Gửi H.264 liên tục";
    [_advanceSwitch addTarget:self action:@selector(advanceChanged:) forControlEvents:UIControlEventValueChanged];
    UIStackView *push = [[UIStackView alloc] initWithArrangedSubviews:@[
        label(@"Gửi H.264 liên tục",16,YES), _pushSwitch]];
    push.axis = UILayoutConstraintAxisHorizontal;
    push.alignment = UIStackViewAlignmentCenter;
    push.distribution = UIStackViewDistributionEqualSpacing;
    push.spacing = 12;
    UILabel *hint = label(@"Cả hai tùy chọn H.264 đều bật sẵn. Trên Server, chọn 60 FPS và bật giảm trễ. Để so sánh A/B/C trên Server V10.23, đặt tỷ lệ 1,00, chọn chế độ trong H.264 hình gốc rồi nhấn Áp dụng. Kết nối lại và xuất log ở cả hai máy.",14,NO);
    hint.textColor = UIColor.secondaryLabelColor;
    [self scroll:stack(@[label(@"Cài đặt",28,YES),row,stack(@[audioRow,_audioMode,audioHint],8),stack(@[advance,push,hint],8)],20) in:_settingsVC];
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

- (void)viewOnlyChanged:(UISwitch*)sw {
    [_canvas releaseTouch];
    _canvas.viewOnly = sw.on;
    _keyboardButton.hidden = !_connected || sw.on;
    [self addLog:sw.on ? @"Chế độ chỉ xem" : @"Chế độ điều khiển"];
}
- (void)refreshVisibleLog {
    if (self.selectedViewController != _logVC) return;
    BOOL follow = !_logs.text.length ||
        _logs.contentOffset.y + _logs.bounds.size.height >= _logs.contentSize.height - 40;
    CGPoint offset = _logs.contentOffset;
    // Keep the visible text bounded while preserving more history in TXT.
    NSUInteger n = MIN(_entries.count, (NSUInteger)500);
    _logs.text = [[_entries subarrayWithRange:NSMakeRange(_entries.count - n, n)] componentsJoinedByString:@"\n"];
    if (follow && _logs.text.length) [_logs scrollRangeToVisible:NSMakeRange(_logs.text.length - 1, 1)];
    else _logs.contentOffset = offset;
}
- (void)tabBarController:(UITabBarController *)bar didSelectViewController:(UIViewController *)vc {
    if (vc != _viewer) [_canvas releaseTouch];
    if (vc == _logVC) [self refreshVisibleLog];
}
- (void)appendLog:(NSString *)message at:(NSDate *)date {
    if (!_logClock) {
        _logClock = [NSDateFormatter new];
        _logClock.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        _logClock.dateFormat = @"HH:mm:ss.SSS";
    }
    [_entries addObject:[NSString stringWithFormat:@"[%@] %@", [_logClock stringFromDate:date], message]];
    if (_entries.count > 4000) [_entries removeObjectAtIndex:0];
    if (self.selectedViewController != _logVC || _logRefreshPending) return;
    _logRefreshPending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        self.logRefreshPending = NO;
        [self refreshVisibleLog];
    });
}
- (void)addLog:(NSString *)message {
    // Timestamp the event before waiting for UIKit. TXT export uses the entries
    // directly and remains current while the log view is hidden.
    NSDate *date = NSDate.date;
    if (NSThread.isMainThread) [self appendLog:message at:date];
    else dispatch_async(dispatch_get_main_queue(), ^{ [self appendLog:message at:date]; });
}
- (void)setLANBusy:(BOOL)busy {
    _connectButton.enabled = _hostField.enabled = _portField.enabled = _passwordField.enabled = !busy;
    _lanButton.enabled = !_session;
    UIButtonConfiguration *cfg = _lanButton.configuration;
    cfg.title = busy ? @"Hủy đo Wi-Fi" : @"Đo Wi-Fi nội bộ";
    _lanButton.configuration = cfg;
}
- (void)cancelLAN {
    if (!_lanSession) return;
    [_lanSession stop];
    _lanButton.enabled = NO;
    _lanResult.text = @"Đang dừng phép đo…";
}
- (void)measureLAN {
    [self.view endEditing:YES];
    if (_lanSession) { [self cancelLAN]; return; }
    if (_session || _reconnectPending) return;
    NSString *host = [_hostField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *pw = _passwordField.text ?: @"";
    int port = _portField.text.intValue;
    struct in_addr ip;
    if (!host.length || inet_pton(AF_INET, host.UTF8String, &ip) != 1 ||
        port < 1 || port > 65535 || !pw.length || [pw lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 8) {
        _lanResult.text = @"Kiểm tra IPv4, cổng và mật khẩu VNC (1–8 byte).";
        return;
    }
    VNCSession *s = [VNCSession new];
    s.host = host;
    s.password = pw;
    s.port = port;
    _lanSession = s;
    [self setLANBusy:YES];
    _lanResult.text = @"Đang kết nối và kiểm tra Server…";
    [self addLog:@"v0.3.41 TVL1 phase=start | Đo Wi-Fi nội bộ hai chiều"];
    __weak typeof(self) weak = self;
    __weak VNCSession *weakSession = s;
    s.log = ^(NSString *line) { [weak addLog:line]; };
    s.status = ^(NSString *line, BOOL running) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MainController *me = weak;
            VNCSession *current = weakSession;
            if (!me || !current || me.lanSession != current || atomic_load(&current->_cancel)) return;
            if (running) me.lanResult.text = line;
        });
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            rfbClient *cl = rfbGetClient(8, 3, 4);
            NSString *message = tvLANTest(s, cl);
            @synchronized(s) { s->_lanSocket = -1; }
            if (cl) rfbClientCleanup(cl);
            s.password = nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                MainController *me = weak;
                if (!me || me.lanSession != s) return;
                me.lanSession = nil;
                [me setLANBusy:NO];
                me.lanResult.text = atomic_load(&s->_cancel) ? @"Đã hủy đo Wi-Fi." : message;
                [me addLog:me.lanResult.text];
            });
        }
    });
}
- (void)connect{
    if (_lanSession) return;
    [self.view endEditing:YES];if(_session){[self disconnect];return;}
    NSString*host=[_hostField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];int port=_portField.text.intValue;NSString*pw=_passwordField.text?:@"";
    if(!host.length||port<1||port>65535||!pw.length||[pw lengthOfBytesUsingEncoding:NSUTF8StringEncoding]>8){[self addLog:@"IP/cổng/mật khẩu không hợp lệ"];_connectionState.text=@"Kiểm tra IP, cổng và mật khẩu (1–8 byte)";return;}
    [[NSUserDefaults standardUserDefaults]setObject:host forKey:@"host"];[[NSUserDefaults standardUserDefaults]setObject:@(port).stringValue forKey:@"port"];
    [self startRFBHost:host port:port password:pw h264:_h264Switch.isOn retry:_reconnectSwitch.isOn];
}

- (void)clearRemoteCanvas {
    [_canvas releaseTouch];
    _canvas.image = nil;
    _canvas.pixelW = _canvas.pixelH = 0;
    _viewer.placeholder.hidden = NO;
    _viewer.fullButton.hidden = !_full;
    _keyboardButton.hidden = YES;
}

- (void)finishRFBSession {
    if (_full) [self toggleFull];
    _lanButton.enabled = !_lanSession;
    _session = nil;
    _connected = NO;
    _reconnectPending = NO;
    _h264Switch.enabled = YES;
    _advanceSwitch.enabled = YES;
    _pushSwitch.enabled = _advanceSwitch.isOn;
    _audioSwitch.enabled = YES;
    _audioMode.enabled = _audioSwitch.isOn;
    _audioStatus.hidden = YES;
    [self clearRemoteCanvas];
    _viewer.placeholder.text = _connectionState.text;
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
    session.receiveAudio = _audioSwitch.isOn;
    switch (session.receiveAudio ? _audioMode.selectedSegmentIndex : TV134Sync) {
        case TV135Game150: session.audioPolicy = TV135Game150; break;
        case TV134Game250: session.audioPolicy = TV134Game250; break;
        case TV134Fast450: session.audioPolicy = TV134Fast450; break;
        default: session.audioPolicy = TV134Sync; break;
    }
    _audioStatus.hidden=YES;
    session->_advanceEnabled = h264 && _advanceSwitch.isOn;
    session->_pushEnabled = session->_advanceEnabled && _pushSwitch.isOn;
    self.session = session;
    _lanButton.enabled = NO;
    _reconnectPending = NO;
    _h264Switch.enabled = NO;
    _advanceSwitch.enabled = NO;
    _pushSwitch.enabled = NO;
    _audioSwitch.enabled = NO;
    _audioMode.enabled = NO;
    _connectionState.text = @"Đang kết nối…";
    [self addLog:[NSString stringWithFormat:@"Kết nối %@:%d", host, port]];
    __weak typeof(self) weak = self;
    __weak VNCSession *weakSession = session;
    session.log = ^(NSString *message) { [weak addLog:message]; };
    session.audioState = ^(NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MainController *me=weak;
            VNCSession *current=weakSession;
            if (!me || !current || me.session!=current || atomic_load(&current->_cancel) || me.reconnectPending) return;
            me.audioStatus.text=message;
            me.audioStatus.hidden=NO;
        });
    };
    session.status = ^(NSString *message, BOOL ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MainController *me = weak;
            VNCSession *current = weakSession;
            if (!me || !current || me.session != current) return;
            me.connected = ok;
            me.canvas.multi = ok && current.multi;
            me.connectionState.text = me.viewer.placeholder.text = message;
            me.keyboardButton.hidden = !ok || me.canvas.viewOnly;
            [me addLog:message];
            if (ok) {
                me.selectedIndex = 1;
                return;
            }
            BOOL retryable = current->_connectedAt > 0 && !atomic_load(&current->_cancel) &&
                ![current->_failurePhase hasSuffix:@"invalid"];
            // Re-arm after a resumed connection has been stable, without looping on immediate failures.
            BOOL canRetry = retry || (current->_connectedAt > 0 && CACurrentMediaTime() - current->_connectedAt >= 5);
            if (!canRetry || !me.reconnectSwitch.isOn || !retryable ||
                UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
                if (!canRetry && retryable && me.reconnectSwitch.isOn)
                    [me addLog:@"RFB dừng thử lại vì phiên vừa nối lại đã ngắt trong 5 giây đầu"];
                [me finishRFBSession];
                return;
            }
            me.reconnectPending = YES;
            me.audioStatus.hidden = YES;
            [me clearRemoteCanvas];
            me.connectionState.text = me.viewer.placeholder.text = @"Đang thử kết nối lại…";
            [me addLog:@"RFB thử kết nối lại một lần"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                if (me.session != current || !me.reconnectPending) return;
                if (!me.reconnectSwitch.isOn ||
                    UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
                    me.connectionState.text = me.viewer.placeholder.text = @"Mất kết nối";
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
        if (me.canvas.pixelW != w || me.canvas.pixelH != h)
            [me updateRemoteWidth:w height:h];
        return [me.canvas showVideoPixel:pixel reset:reset];
    };
    session.frame = ^(UIImage *image, int w, int h) {
        MainController *me = weak;
        if (!me || me.session != weakSession) return;
        if (me.canvas.pixelW != w || me.canvas.pixelH != h)
            [me updateRemoteWidth:w height:h];
        me.canvas.image = image;
    };
    UIButtonConfiguration *configuration = _connectButton.configuration;
    configuration.title = @"Ngắt kết nối";
    _connectButton.configuration = configuration;
    [session start];
}

- (void)disconnect {
    [_canvas releaseTouch];
    [_session stop];
    _connected = NO;
    _keyboardButton.hidden = YES;
    if (_reconnectPending) {
        [self finishRFBSession];
        _connectionState.text = _viewer.placeholder.text = @"Đã ngắt kết nối";
    } else {
        _connectionState.text = @"Đang ngắt…";
    }
    [self addLog:@"Yêu cầu ngắt kết nối"];
}
- (void)backgrounded {
    [self cancelLAN];
    [_canvas releaseTouch];
    if (_reconnectPending) {
        [self finishRFBSession];
        _connectionState.text = _viewer.placeholder.text = @"Mất kết nối";
    }
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return _full ? _viewer.supportedInterfaceOrientations : UIInterfaceOrientationMaskAllButUpsideDown;
}
- (void)followRemoteOrientation {
    TV138Axis axis = tv138Axis(_full, _canvas.pixelW, _canvas.pixelH);
    if (axis == _viewer.axis) return;
    _viewer.axis = axis;
    [_viewer.view setNeedsLayout];
    UIWindowScene *scene = self.view.window.windowScene;
    UIInterfaceOrientationMask target = self.supportedInterfaceOrientations;
    // NewFBSize distinguishes portrait from landscape, not the two landscape sides.
    if (axis == TV138Landscape && !UIInterfaceOrientationIsLandscape(scene.interfaceOrientation))
        target = UIInterfaceOrientationMaskLandscapeRight;
    if (!_full && _previousOrientation != UIInterfaceOrientationUnknown)
        target = (1u << _previousOrientation) & UIInterfaceOrientationMaskAllButUpsideDown;
    [self addLog:[NSString stringWithFormat:@"v0.3.41 UI phase=fullscreen full=%d size=%dx%d axis=%@",
        _full, _canvas.pixelW, _canvas.pixelH,
        axis == TV138Portrait ? @"portrait" : axis == TV138Landscape ? @"landscape" : @"free"]];
    if (@available(iOS 16.0, *)) {
        [_viewer setNeedsUpdateOfSupportedInterfaceOrientations];
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        if (!scene || !target) return;
        UIWindowSceneGeometryPreferencesIOS *geometry =
            [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:target];
        __weak typeof(self) weak = self;
        [scene requestGeometryUpdateWithPreferences:geometry errorHandler:^(NSError *error) {
            // Layout also follows the frame when the scene stays locked to one axis.
            [weak addLog:[NSString stringWithFormat:@"v0.3.41 UI phase=geometryDenied code=%ld", (long)error.code]];
        }];
    } else {
        [UIViewController attemptRotationToDeviceOrientation];
    }
}
- (void)updateRemoteWidth:(int)width height:(int)height {
    [_canvas releaseTouch];
    _canvas.pixelW = width;
    _canvas.pixelH = height;
    _viewer.placeholder.hidden = YES;
    _viewer.fullButton.hidden = NO;
    if (_full) {
        [self followRemoteOrientation];
        // A resolution change can move the black bars without changing the axis.
        [_viewer.view setNeedsLayout];
    }
    [_canvas setNeedsLayout];
}
- (void)toggleFull {
    [_canvas releaseTouch];
    if (!_full) _previousOrientation = self.view.window.windowScene.interfaceOrientation;
    _full = !_full;
    _viewer.immersive = _full;
    if (@available(iOS 18.0, *)) {
        [self setTabBarHidden:_full animated:NO];
    } else {
        self.tabBar.hidden = _full;
    }
    NSString *symbol = _full ? @"arrow.down.right.and.arrow.up.left" : @"arrow.up.left.and.arrow.down.right";
    [_viewer.fullButton setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    _viewer.fullButton.accessibilityLabel = _full ? @"Thoát toàn màn hình" : @"Toàn màn hình";
    _viewer.fullButton.hidden = !_full && !_canvas.pixelW;
    [self followRemoteOrientation];
    [_viewer setNeedsStatusBarAppearanceUpdate];
    [_viewer setNeedsUpdateOfHomeIndicatorAutoHidden];
    [self setNeedsStatusBarAppearanceUpdate];
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    [_viewer.view setNeedsLayout];
    [self.view setNeedsLayout];
}
- (UIViewController *)childViewControllerForHomeIndicatorAutoHidden { return self.selectedViewController; }
- (UIViewController *)childViewControllerForStatusBarHidden { return self.selectedViewController; }
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [_canvas releaseTouch];
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self.viewer setNeedsUpdateOfHomeIndicatorAutoHidden];
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }];
}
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
    NSMutableArray<NSString *> *rows = [_entries mutableCopy];
    if (_session && _session.useH264) {
        const TV123Snapshot saved = _session->_exportSnapshot;
        if (saved.throughFrame) {
            NSString *clock = [_logClock stringFromDate:NSDate.date];
            [rows addObject:[NSString stringWithFormat:@"[%@] v0.3.41 RFB50 phase=sourceExcluded samples=%u scope=running throughFrame=%llu | Phiên đang chạy · chỉ tính khoảng đo đã hoàn tất",
                clock,saved.excluded,(unsigned long long)saved.throughFrame]];
            [rows addObject:[NSString stringWithFormat:@"[%@] %@",clock,tv123Summary(TVDirect,saved.direct,saved.throughFrame,YES)]];
            [rows addObject:[NSString stringWithFormat:@"[%@] %@",clock,tv123Summary(TVRemote,saved.remote,saved.throughFrame,YES)]];
        }
    }
    if(![[rows componentsJoinedByString:@"\n"] writeToURL:u atomically:YES encoding:NSUTF8StringEncoding error:&e]){[self addLog:@"Không thể xuất nhật ký"];return;}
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

