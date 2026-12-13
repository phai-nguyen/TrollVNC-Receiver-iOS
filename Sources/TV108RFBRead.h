// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef TV108_RFB_READ_H
#define TV108_RFB_READ_H

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef enum {
    TV108ReadComplete, TV108ReadInactivity, TV108ReadDeadline, TV108ReadEOF,
    TV108ReadSocketError, TV108ReadCancelled
} TV108ReadStatus;

typedef struct {
    TV108ReadStatus status;
    size_t bytes;
    int error;
    int64_t firstMs, lastMs, elapsedMs;
    int64_t maxPauseMs; // Includes the wait for the first byte.
    unsigned chunks;   // Buffered data and successful recv calls.
} TV108ReadResult;

// Read from an RFB TCP stream after draining LibVNCClient's existing read-ahead.
// The caller must close the session if a read fails after consuming data.
TV108ReadResult tv108ReadExact(int socket, char **bufferStart, unsigned int *buffered,
                             void *output, size_t length, int idleMs, int limitMs,
                             const atomic_bool *cancelled);

// Called synchronously after a partial recv. Returning false aborts the
// stream. The absolute deadline and idle timeout span the whole read.
typedef bool (*TV108Progress)(void *context, const TV108ReadResult *progress);
TV108ReadResult tv108ReadWatching(int socket, char **bufferStart, unsigned int *buffered,
                             void *output, size_t length, int idleMs, int limitMs,
                             const atomic_bool *cancelled, TV108Progress progress, void *context);

// Optional local wakeup. The callback runs on the RFB reader, never on
// the UI thread. It must not read from the RFB socket or restart a timeout.
typedef struct {
    int fd;
    bool (*flush)(void *context, bool reading);
    void *context;
} TV108Wake;
int tv108WaitReadable(int socket, int waitMs, const TV108Wake *wake, bool reading);
TV108ReadResult tv108ReadResponsive(int socket, char **bufferStart, unsigned int *buffered,
                             void *output, size_t length, int idleMs, int limitMs,
                             const atomic_bool *cancelled, TV108Progress progress, void *context,
                             const TV108Wake *wake);

#endif
