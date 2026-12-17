#import <Foundation/Foundation.h>
#include "Codec.h"
#include <dav1d/dav1d.h>
#include <stdlib.h>
#include <errno.h>
#include <arm_neon.h>
#include <dispatch/dispatch.h>
#include "GPU.inc"
struct Decoder {
    void *gpu;
    Dav1dContext *ctx;
    Dav1dData in;
    Dav1dPicture pic;
    CVPixelBufferPoolRef pool;
    int w, h, bpc, drain;
};
Decoder *decoder_open(int delay, int threads) {
    Dav1dSettings s;
    dav1d_default_settings(&s);
    s.n_threads = threads;
    s.frame_size_limit = 8192 * 4608;
    s.max_frame_delay = delay;
    Decoder *d = calloc(1, sizeof(*d));
    if (!d)
        return NULL;
    atomic_store(&failedMetal, 0);
    PixelGPU *gpu = mode < 0 ? nil : [PixelGPU new];
    if (gpu) {
        d->gpu = (__bridge_retained void *)gpu;
        s.allocator = (Dav1dPicAllocator){d->gpu, allocPic, freePic};
    }
    registeredGPU = d->gpu;
    if (dav1d_open(&d->ctx, &s)) {
        if (d->gpu)
            CFRelease(d->gpu);
        free(d);
        return NULL;
    }
    return d;
}
int complete_pixels(Decoder *d) {
    return (!d->gpu || [(__bridge PixelGPU *)d->gpu complete]) && !atomic_load(&failedMetal);
}
void decoder_free(Decoder *d) {
    if (!d)
        return;
    complete_pixels(d);
    dav1d_data_unref(&d->in);
    dav1d_picture_unref(&d->pic);
    dav1d_close(&d->ctx);
    if (d->pool)
        CVPixelBufferPoolRelease(d->pool);
    if (d->gpu)
        CFRelease(d->gpu);
    free(d);
}
int feed(Decoder *d, CMBlockBufferRef bb, int64_t pts) {
    if (d->in.sz)
        return -1;
    size_t sz = CMBlockBufferGetDataLength(bb);
    if (!sz)
        return 0;
    uint8_t *data = dav1d_data_create(&d->in, sz);
    if (!data || CMBlockBufferCopyDataBytes(bb, 0, sz, data))
        return -1;
    d->in.m.timestamp = pts;
    return 0;
}
void finish_input(Decoder *d) { d->drain = 1; }
int receive(Decoder *d, int64_t *pts) {
    if (atomic_load(&failedMetal))
        return -1;
    dav1d_picture_unref(&d->pic);
    // A second get_picture call without new data starts draining frame threads.
    if (!d->in.sz && !d->drain)
        return 0;
    for (;;) {
        if (d->in.sz) {
            int r = dav1d_send_data(d->ctx, &d->in);
            if (r < 0 && r != DAV1D_ERR(EAGAIN))
                return -1;
        }
        int r = dav1d_get_picture(d->ctx, &d->pic);
        if (!r) {
            *pts = d->pic.m.timestamp;
            return 1;
        }
        if (r != DAV1D_ERR(EAGAIN))
            return -1;
        if (!d->in.sz)
            return 0;
    }
}
static void planes(Dav1dPicture *p, CVPixelBufferRef dst, int part, int n) {
    for (int plane = 0; plane < 2; plane++) {
        int h = plane ? (p->p.h + 1) / 2 : p->p.h, w = plane ? (p->p.w + 1) / 2 : p->p.w;
        uint8_t *out = CVPixelBufferGetBaseAddressOfPlane(dst, plane);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(dst, plane);
        for (int y = h * part / n; y < h * (part + 1) / n; y++) {
            uint8_t *a = (uint8_t *)p->data[plane] + p->stride[plane] * y;
            uint8_t *b = plane ? (uint8_t *)p->data[2] + p->stride[1] * y : NULL;
            uint8_t *z = out + stride * y;
            if (p->p.bpc == 8) {
                if (!plane)
                    memcpy(z, a, w);
                else
                    for (int x = 0; x < w; x++) {
                        z[2 * x] = a[x];
                        z[2 * x + 1] = b[x];
                    }
            } else {
                uint16_t *dst16 = (void *)z, *u = (void *)a, *v = (void *)b;
                if (!plane) {
                    for (int x = 0; x < w; x++)
                        dst16[x] = u[x] << 6;
                } else {
                    int x = 0;
                    for (; x + 8 <= w; x += 8) {
                        uint16x8x2_t uv = {
                            {vshlq_n_u16(vld1q_u16(u + x), 6), vshlq_n_u16(vld1q_u16(v + x), 6)}};
                        vst2q_u16(dst16 + 2 * x, uv);
                    }
                    for (; x < w; x++) {
                        dst16[2 * x] = u[x] << 6;
                        dst16[2 * x + 1] = v[x] << 6;
                    }
                }
            }
        }
    }
}
#ifdef EXACT
#include "../Tests/check.inc"
#endif
CVPixelBufferRef frame(Decoder *d) {
    Dav1dPicture *p = &d->pic;
    if (!p->data[0] || p->p.layout != DAV1D_PIXEL_LAYOUT_I420 || (p->p.bpc != 10 && p->p.bpc != 8))
        return NULL;
    int w = p->p.w, h = p->p.h, b = p->p.bpc;
    const Dav1dSequenceHeader *s = p->seq_hdr;
    if (!d->pool || w != d->w || h != d->h || b != d->bpc) {
        if (d->pool) {
            CVPixelBufferPoolRelease(d->pool);
            d->pool = NULL;
        }
        int fmt = b == 10 ? (s->color_range ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                                            : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                          : (s->color_range ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                                            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
        NSDictionary *attrs = @{
            (id)kCVPixelBufferWidthKey : @(w),
            (id)kCVPixelBufferHeightKey : @(h),
            (id)kCVPixelBufferPixelFormatTypeKey : @(fmt),
            (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
            (id)kCVPixelBufferMetalCompatibilityKey : @YES
        };
        if (CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs, &d->pool))
            return NULL;
        d->w = w;
        d->h = h;
        d->bpc = b;
    }
    CVPixelBufferRef out = NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(NULL, d->pool, &out))
        return NULL;
    BOOL gpuOK = d->gpu && [(__bridge PixelGPU *)d->gpu write:p to:out];
    if (!gpuOK) {
        if (CVPixelBufferLockBaseAddress(out, 0)) {
            CVPixelBufferRelease(out);
            return NULL;
        }
        dispatch_apply(w >= 6000 ? 4 : 1, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                       ^(size_t i) {
                         planes(p, out, (int)i, w >= 6000 ? 4 : 1);
                       });
        CVPixelBufferUnlockBaseAddress(out, 0);
    }
    CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey,
                          s->pri == 9 ? kCVImageBufferColorPrimaries_ITU_R_2020
                                      : kCVImageBufferColorPrimaries_ITU_R_709_2,
                          kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(out, kCVImageBufferYCbCrMatrixKey,
                          s->mtrx == 9 ? kCVImageBufferYCbCrMatrix_ITU_R_2020
                                       : kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                          kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey,
                          s->trc == 18   ? kCVImageBufferTransferFunction_ITU_R_2100_HLG
                          : s->trc == 16 ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
                                         : kCVImageBufferTransferFunction_ITU_R_709_2,
                          kCVAttachmentMode_ShouldPropagate);

    return out;
}
