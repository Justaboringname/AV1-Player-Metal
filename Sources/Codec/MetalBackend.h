#pragma once
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>
#include "Decoder.h"
#include <dav1d/dav1d.h>

// Owns dav1d's picture memory and the two GPU jobs: in-loop deblocking and P010 packing.
// Device and pipelines are shared by the process; queues and buffers belong to one decoder.
@interface MetalBackend : NSObject

- (nullable instancetype)initWithDeblocking:(AV1DeblockMode)mode;

// Hand this to dav1d. The backend must outlive the context.
- (Dav1dPicAllocator)allocator;

// Starts packing and takes ownership of the picture. A target of half the size gets a scaled
// picture. Returns NO, leaving the picture alone, when the format needs the CPU path.
- (BOOL)beginPacking:(nonnull Dav1dPicture *)picture into:(nonnull CVPixelBufferRef)target;
- (BOOL)finishPacking;

// Drop textures of a pixel buffer pool that is about to go away.
- (void)forgetTargets;

@property(atomic) BOOL unhurried; // see av1_set_unhurried
@property(readonly) BOOL failed;
@property(readonly) int rowsFiltered;
@property(readonly) long long blocksPredicted;
@end
