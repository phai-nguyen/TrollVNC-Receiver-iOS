// SPDX-License-Identifier: GPL-2.0-or-later
#define _POSIX_C_SOURCE 200809L
#include "../Sources/TV108RFBRead.h"
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static void pauseMs(int ms) {
    struct timespec delay = {.tv_sec = ms / 1000, .tv_nsec = (ms % 1000) * 1000000L};
    while (nanosleep(&delay, &delay) == -1 && errno == EINTR) {}
}

typedef struct {
    int fd, count, periodMs;
    atomic_bool *cancel;
} Writer;

static void *writeOrCancel(void *data) {
    Writer *writer = data;
    if (writer->cancel) {
        pauseMs(writer->periodMs);
        atomic_store(writer->cancel, true);
    } else {
        for (int i = 0; i < writer->count; ++i) {
            assert(write(writer->fd, "x", 1) == 1);
            pauseMs(writer->periodMs);
        }
    }
    return NULL;
}

int main(void) {
    int sockets[2];
    atomic_bool cancelled = false;
    char out[16];
    char saved[] = "abc";
    char *start = saved;
    unsigned int buffered = 3;

    // Preserve read-ahead for the next field and avoid consuming the next message.
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0);
    assert(write(sockets[1], "defQ", 4) == 4);
    TV108ReadResult read = tv108ReadExact(sockets[0], &start, &buffered, out, 2, 500, 1000, &cancelled);
    assert(read.status == TV108ReadComplete && buffered == 1 && memcmp(out, "ab", 2) == 0);
    read = tv108ReadExact(sockets[0], &start, &buffered, out, 4, 500, 1000, &cancelled);
    assert(read.status == TV108ReadComplete && buffered == 0 && memcmp(out, "cdef", 4) == 0);
    assert(read.chunks == 2 && read.maxPauseMs >= 0);
    assert(recv(sockets[0], out, 1, 0) == 1 && out[0] == 'Q');
    assert(write(sockets[1], "gh", 2) == 2);
    assert(shutdown(sockets[1], SHUT_WR) == 0);
    read = tv108ReadExact(sockets[0], &start, &buffered, out, 5, 500, 1000, &cancelled);
    assert(read.status == TV108ReadEOF && read.bytes == 2 && read.error == 0);
    assert(read.firstMs >= 0 && read.lastMs >= read.firstMs && memcmp(out, "gh", 2) == 0);
    close(sockets[0]);
    close(sockets[1]);

    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0);
    pthread_t worker;
    // Total transfer exceeds the idle timeout, with regular progress in between.
    Writer writer = {.fd = sockets[1], .count = 6, .periodMs = 90};
    assert(pthread_create(&worker, NULL, writeOrCancel, &writer) == 0);
    read = tv108ReadExact(sockets[0], &start, &buffered, out, 6, 320, 2000, &cancelled);
    assert(read.status == TV108ReadComplete && read.bytes == 6 && read.elapsedMs >= 320);
    assert(memcmp(out, "xxxxxx", 6) == 0);
    assert(read.chunks >= 2 && read.maxPauseMs > 0 && read.maxPauseMs <= read.elapsedMs);
    assert(pthread_join(worker, NULL) == 0);

    assert(write(sockets[1], "z", 1) == 1);
    read = tv108ReadExact(sockets[0], &start, &buffered, out, 2, 40, 500, &cancelled);
    assert(read.status == TV108ReadInactivity && read.bytes == 1 && read.error == ETIMEDOUT);

    writer.count = 12;
    writer.periodMs = 25;
    assert(pthread_create(&worker, NULL, writeOrCancel, &writer) == 0);
    read = tv108ReadExact(sockets[0], &start, &buffered, out, 12, 500, 140, &cancelled);
    assert(read.status == TV108ReadDeadline && read.error == ETIMEDOUT && read.bytes < 12);
    assert(pthread_join(worker, NULL) == 0);
    close(sockets[0]);
    close(sockets[1]);

    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0);
    writer.cancel = &cancelled;
    assert(pthread_create(&worker, NULL, writeOrCancel, &writer) == 0);
    read = tv108ReadExact(sockets[0], &start, &buffered, out, 1, 2000, 4000, &cancelled);
    assert(read.status == TV108ReadCancelled && read.error == 0 && read.bytes == 0);
    assert(pthread_join(worker, NULL) == 0);
    close(sockets[0]);
    close(sockets[1]);
    atomic_store(&cancelled, false);
    read = tv108ReadExact(-1, &start, &buffered, out, 1, 100, 1000, &cancelled);
    assert(read.status == TV108ReadSocketError && read.error == EBADF);
    puts("RFB H.264 read PASS (read-ahead, fragmentation, EOF, timeouts, cancellation, socket error)");
    return 0;
}
