// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef TV108_RFB_READ_H
#define TV108_RFB_READ_H

#include <stdatomic.h>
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

#endif
