// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef __APPLE__
#define _POSIX_C_SOURCE 200809L
#endif
#include "TV108RFBRead.h"
#include <errno.h>
#include <poll.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>

static int64_t monotonicMs(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

TV108ReadResult tv108ReadExact(int socket, char **bufferStart, unsigned int *buffered,
                             void *output, size_t length, int idleMs, int limitMs,
                             const atomic_bool *cancelled) {
    return tv108ReadWatching(socket, bufferStart, buffered, output, length,
                             idleMs, limitMs, cancelled, NULL, NULL);
}

TV108ReadResult tv108ReadWatching(int socket, char **bufferStart, unsigned int *buffered,
                             void *output, size_t length, int idleMs, int limitMs,
                             const atomic_bool *cancelled, TV108Progress progress, void *context) {
    return tv108ReadResponsive(socket,bufferStart,buffered,output,length,idleMs,limitMs,
                               cancelled,progress,context,NULL);
}

// Return 1 only for the RFB socket. An input-only wake is not image progress.
int tv108WaitReadable(int socket, int waitMs, const TV108Wake *wake, bool reading) {
    struct pollfd fds[2] = {
        {.fd=socket, .events=POLLIN},
        {.fd=wake ? wake->fd : -1, .events=POLLIN}
    };
    const int n = poll(fds, wake ? 2 : 1, waitMs);
    if (n <= 0) return n;
    if (wake && fds[1].revents) {
        if (!(fds[1].revents & POLLIN) || !wake->flush(wake->context,reading)) {
            errno = EIO;
            return -1;
        }
    }
    return fds[0].revents ? 1 : 0;
}

TV108ReadResult tv108ReadResponsive(int socket, char **bufferStart, unsigned int *buffered,
                             void *output, size_t length, int idleMs, int limitMs,
                             const atomic_bool *cancelled, TV108Progress progress, void *context,
                             const TV108Wake *wake) {
    TV108ReadResult result = {.firstMs = -1, .lastMs = -1};
    const int64_t start = monotonicMs();
    const int64_t deadline = start + limitMs;
    int64_t idleDeadline = start + idleMs;
    unsigned char *bytes = output;

    if (atomic_load(cancelled)) {
        result.status = TV108ReadCancelled;
        return result;
    }
    if (*buffered && length) {
        unsigned int take = length < *buffered ? (unsigned int)length : *buffered;
        memcpy(bytes, *bufferStart, take);
        *bufferStart += take;
        *buffered -= take;
        result.bytes = take;
        result.chunks = 1;
        result.firstMs = result.lastMs = 0;
    }

    while (result.bytes < length) {
        if (atomic_load(cancelled)) {
            result.status = TV108ReadCancelled;
            break;
        }
        int64_t now = monotonicMs();
        if (now >= deadline || now >= idleDeadline) {
            result.status = idleDeadline < deadline ? TV108ReadInactivity : TV108ReadDeadline;
            result.error = ETIMEDOUT;
            break;
        }
        ssize_t count = recv(socket, bytes + result.bytes, length - result.bytes, MSG_DONTWAIT);
        if (count > 0) {
            now = monotonicMs();
            const int64_t gap = now - start - (result.bytes ? result.lastMs : 0);
            if (gap > result.maxPauseMs) result.maxPauseMs = gap;
            ++result.chunks;
            if (!result.bytes) result.firstMs = now - start;
            result.bytes += (size_t)count;
            result.lastMs = now - start;
            idleDeadline = now + idleMs;
            if (progress && result.bytes < length && !progress(context, &result)) {
                result.status = TV108ReadSocketError;
                result.error = EIO; // The progress callback failed, not recv.
                break;
            }
            continue;
        }
        if (!count) {
            result.status = TV108ReadEOF;
            break;
        }
        int error = errno;
        if (error == EINTR) continue;
        if (error == EAGAIN || error == EWOULDBLOCK) {
            int64_t remaining = (idleDeadline < deadline ? idleDeadline : deadline) - now;
            // Wake periodically for local cancellation, even during a silent peer.
            int waitMs = remaining < 100 ? (int)remaining : 100;
            if (tv108WaitReadable(socket,waitMs,wake,true) >= 0 || errno == EINTR) continue;
            error = errno;
        }
        result.status = TV108ReadSocketError;
        result.error = error;
        break;
    }
    result.elapsedMs = monotonicMs() - start;
    return result;
}
