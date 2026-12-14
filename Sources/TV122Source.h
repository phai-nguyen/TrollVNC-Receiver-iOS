// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdbool.h>
#include <stdint.h>

// Token = (manual run number << 1) | active. An inactive token keeps its
// number, so even a complete on/off pair between reports is observable.
typedef enum { TVUnmarked, TVRemote, TVDirect, TVMixed, TVTransition } TVOrigin;
static inline TVOrigin tvSourceOf(uint32_t before, uint32_t after, bool remote) {
    if (before != after) return remote ? TVMixed : TVTransition;
    if (after & 1u) return remote ? TVMixed : TVDirect;
    return remote ? TVRemote : TVUnmarked;
}
static inline const char *tvSourceName(TVOrigin source) {
    switch (source) {
        case TVDirect: return "A11_DIRECT";
        case TVRemote: return "A14_REMOTE";
        case TVMixed: return "MIXED";
        case TVTransition: return "TRANSITION";
        default: return "UNMARKED";
    }
}
static inline const char *tvSourceTitle(TVOrigin source) {
    switch (source) {
        case TVDirect: return "A11 trực tiếp (đánh dấu)";
        case TVRemote: return "A14 điều khiển";
        case TVMixed: return "Xen kẽ hai nguồn";
        case TVTransition: return "Đổi lượt đo";
        default: return "Chưa xác định nguồn";
    }
}

static inline uint32_t tv122Next(uint32_t token, bool direct) {
    if (!direct) return token & ~1u;
    if (token & 1u) return token;
    return token == 0xfffffffeu ? 3u : token + 3u;
}
static inline bool tv122Pack(uint32_t token, uint8_t msg[8]) {
    const uint32_t run = token >> 1;
    if (!run) return false;
    msg[0] = 214; msg[1] = 'S'; msg[2] = '1'; msg[3] = token & 1u;
    msg[4] = run >> 24; msg[5] = run >> 16; msg[6] = run >> 8; msg[7] = run;
    return true;
}

// Use the same inclusive read thresholds as the exported frame trace.
typedef struct {
    uint64_t large, over100, over200, largeOver200;
} TV123Reads;
static inline void tv123Read(TV123Reads *counts, uint32_t size, int64_t ms) {
    const bool large = size > 48u * 1024u;
    counts->large += large;
    counts->over100 += ms >= 100;
    counts->over200 += ms >= 200;
    counts->largeOver200 += large && ms >= 200;
}

// Only entire, single-source intervals qualify. Weight rates by elapsed
// time. Submission to the display layer is not a physical display timestamp.
typedef struct {
    unsigned samples;
    double seconds;
    uint64_t received, decoded, submitted, gaps, slowGaps;
    double maxReadMs, maxVTMs, maxDownWaitMs;
    TV123Reads reads;
} TV122Total;
static inline bool tv122Accumulate(TV122Total totals[3], TVOrigin source, TV122Total row) {
    if ((source != TVDirect && source != TVRemote) || !(row.seconds >= 2.0)) return false;
    TV122Total *out = &totals[source];
    ++out->samples;
    out->seconds += row.seconds;
    out->received += row.received;
    out->decoded += row.decoded;
    out->submitted += row.submitted;
    out->gaps += row.gaps;
    out->slowGaps += row.slowGaps;
    out->reads.large += row.reads.large;
    out->reads.over100 += row.reads.over100;
    out->reads.over200 += row.reads.over200;
    out->reads.largeOver200 += row.reads.largeOver200;
    if (row.maxReadMs > out->maxReadMs) out->maxReadMs = row.maxReadMs;
    if (row.maxVTMs > out->maxVTMs) out->maxVTMs = row.maxVTMs;
    if (row.maxDownWaitMs > out->maxDownWaitMs) out->maxDownWaitMs = row.maxDownWaitMs;
    return true;
}

// Publish a value copy of one consistent boundary to the UI. A TXT export
// neither drains counters nor attributes an in-progress mixed interval.
typedef struct {
    uint64_t throughFrame;
    unsigned excluded;
    TV122Total direct, remote;
} TV123Snapshot;
static inline TV123Snapshot tv123Snapshot(const TV122Total totals[3], uint64_t frame, unsigned excluded) {
    return (TV123Snapshot){frame, excluded, totals[TVDirect], totals[TVRemote]};
}
