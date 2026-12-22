#ifndef AV1_PREDICT_OP_H
#define AV1_PREDICT_OP_H
// Work items for GPU motion compensation. Shared by the dav1d patch, MetalBackend.m and predict.metal.

enum {
    PREDICT_CHROMA = 1,
    PREDICT_COMPOUND = 2, // average of two references
    PREDICT_COLUMNS = 4,  // needs the vertical filter
    PREDICT_EDGE = 8,     // reads samples outside a reference picture
};

// One plane of one block, interpolated from one or two reference pictures. Offsets count samples
// from the start of a picture's memory.
struct PredictOp {
    unsigned int target;
    unsigned int source[2];     // three rows above and three samples left of the block
    short x[2], y[2];           // block position in the reference planes, for PREDICT_EDGE
    unsigned char tapsX[2], tapsY[2]; // filter set * 16 + sixteenths of a sample
    unsigned char reference[2]; // index into the frame's references
    unsigned char log2Width, log2Height;
    unsigned char weight;       // of the first reference, in sixteenths
    unsigned char flags;
    unsigned char plane, unused;
};

// Up to 16x16 samples of one op: the work of one threadgroup.
struct PredictUnit {
    unsigned int op;
    unsigned char column, row; // in steps of 16 samples
    unsigned short unused;
};

#ifndef __METAL_VERSION__
#include <stdatomic.h>
#include <dav1d/dav1d.h>

struct PredictFrame {
    const Dav1dPicture *current;
    const Dav1dPicture *references[7];
};

// The prediction work of one superblock row of one tile. Filled while parsing, sent to the GPU as
// soon as its references are ready, and awaited by the scheduler before reconstruction.
struct PredictRow {
    atomic_int state; // 0: not sent, 1: running, 2: done
    int count, capacity;
    struct PredictOp *ops;
};

// Implemented in MetalBackend.m.
int av1_metal_owns(const Dav1dPicAllocator *allocator); // the cookie is a MetalBackend
int av1_metal_can_predict(const Dav1dPicAllocator *allocator);
void av1_metal_predict(void *cookie, const struct PredictFrame *frame, void *context, struct PredictRow *row);
void av1_metal_drain(void *cookie); // Returns when nothing is running and no callback is active.
// Implemented in the dav1d patch. The first never blocks. The second may wait for dav1d's task lock,
// so it must run where no other completion depends on it.
void av1_predictions_done(void *const *contexts, struct PredictRow *const *rows, int count);
void av1_predictions_wake(void *const *contexts, int count);
#endif
#endif
