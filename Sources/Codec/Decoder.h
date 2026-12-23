#pragma once
#include <CoreMedia/CoreMedia.h>
#include <CoreVideo/CoreVideo.h>

// C interface to dav1d plus the Metal backend. One decoder belongs to one thread at a time.
// All state lives in the decoder, so several can exist side by side.

typedef struct AV1Decoder AV1Decoder;

typedef enum {
    AV1DeblockCPU = 0,
    AV1DeblockMetal = 1,
    AV1DeblockAlternate = 2, // Tests only: every other eligible row stays on the CPU.
} AV1DeblockMode;

typedef struct {
    int threads;
    int frameDelay;
    bool useMetal; // false: no GPU work at all, neither deblocking nor pixel packing
    AV1DeblockMode deblock;
} AV1DecoderOptions;

typedef enum {
    AV1ResultFrame = 1,
    AV1ResultNeedsData = 0,
    AV1ResultBadData = -1,     // This packet is damaged. Later packets may still decode.
    AV1ResultGPUFailed = -2,   // Reopen with useMetal = false.
    AV1ResultUnsupported = -3, // Not 4:2:0 at 8 or 10 bits.
    AV1ResultNoMemory = -4,
} AV1Result;

AV1Decoder *av1_open(AV1DecoderOptions options);
void av1_close(AV1Decoder *decoder);

// Forget all references and queued work but keep threads, pipelines and buffers.
void av1_flush(AV1Decoder *decoder);

// Core Video attachments from the container. Used where the bitstream leaves a value
// unspecified. Pixel aspect ratio and clean aperture always come from here.
void av1_set_container_attachments(AV1Decoder *decoder, CFDictionaryRef attachments);

// Skip frames that nothing else references. Later pictures are unaffected.
void av1_set_skip_unreferenced(AV1Decoder *decoder, bool skip);

AV1Result av1_send(AV1Decoder *decoder, CMBlockBufferRef data, int64_t pts);

// Call until it stops returning AV1ResultFrame. With drain, also returns delayed frames.
AV1Result av1_receive(AV1Decoder *decoder, bool drain, int64_t *pts);

// While frames are ready well before they are due, let work for the GPU pile up a little. Fewer and
// larger batches run at a lower clock. av1_flush turns this off.
void av1_set_unhurried(AV1Decoder *decoder, bool unhurried);

// Produce pictures of half the width and height, for screens that cannot show more. Applies from
// the next av1_copy_frame. Pictures with an odd size or a clean aperture keep their full size.
void av1_set_half_size(AV1Decoder *decoder, bool half);

// Turn the frame from av1_receive into a displayable buffer. GPU packing may still be running:
// call av1_finish_frame before showing it. Only one frame can be in flight.
CVPixelBufferRef av1_copy_frame(AV1Decoder *decoder) CF_RETURNS_RETAINED;
AV1Result av1_finish_frame(AV1Decoder *decoder);

// Superblock rows deblocked by the GPU so far.
int av1_metal_rows(const AV1Decoder *decoder);
// Planes of blocks predicted by the GPU so far.
long long av1_metal_predictions(const AV1Decoder *decoder);
