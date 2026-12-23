#include "Decoder.h"
#import <Foundation/Foundation.h>
#include <arm_neon.h>
#include <arpa/inet.h>
#include <dav1d/dav1d.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <malloc/malloc.h>
#include <stdlib.h>
#import "MetalBackend.h"

// Added by Patches/dav1d-1.5.4.patch.
extern void av1_set_reference_only(Dav1dContext *c, int on);

struct AV1Decoder {
    MetalBackend *metal;
    Dav1dContext *context;
    Dav1dData input;
    Dav1dPicture picture;
    CVPixelBufferPoolRef pool;
    int width, height, format; // of the pool
    bool half;
    NSDictionary *container;
};

AV1Decoder *av1_open(AV1DecoderOptions options) {
    AV1Decoder *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    Dav1dSettings settings;
    dav1d_default_settings(&settings);
    settings.n_threads = options.threads;
    settings.max_frame_delay = options.frameDelay;
    settings.frame_size_limit = 8192 * 8192;
    if (options.useMetal) {
        d->metal = [[MetalBackend alloc] initWithDeblocking:options.deblock];
        if (d->metal) settings.allocator = d->metal.allocator;
    }
    if (dav1d_open(&d->context, &settings)) {
        av1_close(d);
        return NULL;
    }
    return d;
}

static void drop_pending(AV1Decoder *d) {
    [d->metal finishPacking];
    dav1d_data_unref(&d->input);
    dav1d_picture_unref(&d->picture);
}

static void drop_pool(AV1Decoder *d) {
    [d->metal forgetTargets];
    CVPixelBufferPoolRelease(d->pool);
    d->pool = NULL;
}

void av1_close(AV1Decoder *d) {
    if (!d) return;
    drop_pending(d);
    if (d->context) dav1d_close(&d->context);
    drop_pool(d);
    d->metal = nil;
    d->container = nil;
    free(d);
    // The allocator would otherwise keep more than a gigabyte of freed 8K buffers.
    malloc_zone_pressure_relief(NULL, 0);
}

void av1_flush(AV1Decoder *d) {
    drop_pending(d);
    dav1d_flush(d->context);
    av1_set_reference_only(d->context, 0);
    d->metal.unhurried = NO;
}

void av1_set_container_attachments(AV1Decoder *d, CFDictionaryRef attachments) {
    d->container = [(__bridge NSDictionary *)attachments copy];
}

void av1_set_skip_unreferenced(AV1Decoder *d, bool skip) { av1_set_reference_only(d->context, skip); }

void av1_set_unhurried(AV1Decoder *d, bool unhurried) { d->metal.unhurried = unhurried; }
void av1_set_half_size(AV1Decoder *d, bool half) { d->half = half; }

int av1_metal_rows(const AV1Decoder *d) { return d->metal.rowsFiltered; }
long long av1_metal_predictions(const AV1Decoder *d) { return d->metal.blocksPredicted; }

AV1Result av1_send(AV1Decoder *d, CMBlockBufferRef block, int64_t pts) {
    const size_t size = CMBlockBufferGetDataLength(block);
    if (!size) return AV1ResultNeedsData;
    dav1d_data_unref(&d->input);
    uint8_t *bytes = dav1d_data_create(&d->input, size);
    if (!bytes) return AV1ResultNoMemory;
    if (CMBlockBufferCopyDataBytes(block, 0, size, bytes)) {
        dav1d_data_unref(&d->input);
        return AV1ResultBadData;
    }
    d->input.m.timestamp = pts;
    return AV1ResultNeedsData;
}

AV1Result av1_receive(AV1Decoder *d, bool drain, int64_t *pts) {
    dav1d_picture_unref(&d->picture);
    for (;;) {
        if (d->metal.failed) return AV1ResultGPUFailed;
        // dav1d_get_picture without new data starts draining delayed frames.
        const bool sending = d->input.sz > 0;
        if (!sending && !drain) return AV1ResultNeedsData;
        if (sending) {
            const int error = dav1d_send_data(d->context, &d->input);
            if (error < 0 && error != DAV1D_ERR(EAGAIN)) {
                dav1d_data_unref(&d->input);
                return AV1ResultBadData;
            }
        }
        const int error = dav1d_get_picture(d->context, &d->picture);
        if (!error) {
            if (d->picture.p.layout != DAV1D_PIXEL_LAYOUT_I420 || d->picture.p.bpc > 10) {
                dav1d_picture_unref(&d->picture);
                return AV1ResultUnsupported;
            }
            *pts = d->picture.m.timestamp;
            return AV1ResultFrame;
        }
        // dav1d also reports ENOMEM for some damaged frames, so its error codes tell us nothing more.
        if (error != DAV1D_ERR(EAGAIN)) return AV1ResultBadData;
        if (!d->input.sz && !(drain && sending)) return AV1ResultNeedsData;
    }
}

// MARK: Pixel conversion on the CPU: 8-bit, odd sizes, and decoders without Metal

static void convert_rows(const Dav1dPicture *p, CVPixelBufferRef target, int part, int parts) {
    for (int plane = 0; plane < 2; plane++) {
        const int h = plane ? (p->p.h + 1) / 2 : p->p.h, w = plane ? (p->p.w + 1) / 2 : p->p.w;
        uint8_t *base = CVPixelBufferGetBaseAddressOfPlane(target, plane);
        const size_t stride = CVPixelBufferGetBytesPerRowOfPlane(target, plane);
        for (int y = h * part / parts; y < h * (part + 1) / parts; y++) {
            const uint8_t *a = (uint8_t *)p->data[plane] + p->stride[plane] * y;
            const uint8_t *b = plane ? (uint8_t *)p->data[2] + p->stride[1] * y : NULL;
            uint8_t *out = base + stride * y;
            if (p->p.bpc == 8 && !plane) {
                memcpy(out, a, w);
            } else if (p->p.bpc == 8) {
                for (int x = 0; x < w; x++) {
                    out[2 * x] = a[x];
                    out[2 * x + 1] = b[x];
                }
            } else {
                // P010 keeps its 10 bits at the top of each 16-bit word.
                const uint16_t *u = (const void *)a, *v = (const void *)b;
                uint16_t *out16 = (void *)out;
                int x = 0;
                if (!plane) {
                    for (; x < w; x++) out16[x] = u[x] << 6;
                    continue;
                }
                for (; x + 8 <= w; x += 8) {
                    const uint16x8x2_t uv = {
                        {vshlq_n_u16(vld1q_u16(u + x), 6), vshlq_n_u16(vld1q_u16(v + x), 6)}};
                    vst2q_u16(out16 + 2 * x, uv);
                }
                for (; x < w; x++) {
                    out16[2 * x] = u[x] << 6;
                    out16[2 * x + 1] = v[x] << 6;
                }
            }
        }
    }
}

// Half the width and height: see pack_half in pack.metal for the weights.
#define HALVE(NAME, SAMPLE, WIDE, SHIFT)                                                            \
    static void NAME##_luma(const SAMPLE *a, const SAMPLE *b, SAMPLE *restrict out, int w) {       \
        for (int x = 0; x < w; x++)                                                                \
            out[x] = (SAMPLE)(((a[2 * x] + a[2 * x + 1] + b[2 * x] + b[2 * x + 1] + 2) >> 2) << SHIFT); \
    }                                                                                              \
    static SAMPLE NAME##_sum(const SAMPLE *const rows[3], const int wy[3], int l, int m, int r) {  \
        WIDE sum = 32;                                                                             \
        for (int i = 0; i < 3; i++) sum += wy[i] * (rows[i][l] + 4 * rows[i][m] + 3 * rows[i][r]);  \
        return (SAMPLE)((sum >> 6) << SHIFT);                                                      \
    }                                                                                              \
    static void NAME##_chroma(const SAMPLE *const u[3], const SAMPLE *const v[3], const int wy[3], \
                              SAMPLE *restrict out, int w, int last) {                             \
        const int inner = (last + 1) / 2; /* beyond it the right neighbor is missing */            \
        for (int x = 0; x < w; x++) {                                                              \
            if (x == 1)                                                                            \
                for (; x < inner; x++) {                                                           \
                    out[2 * x] = NAME##_sum(u, wy, 2 * x - 1, 2 * x, 2 * x + 1);                   \
                    out[2 * x + 1] = NAME##_sum(v, wy, 2 * x - 1, 2 * x, 2 * x + 1);               \
                }                                                                                  \
            if (x == w) break;                                                                     \
            const int l = x ? 2 * x - 1 : 0, m = MIN(2 * x, last), r = MIN(2 * x + 1, last);       \
            out[2 * x] = NAME##_sum(u, wy, l, m, r);                                               \
            out[2 * x + 1] = NAME##_sum(v, wy, l, m, r);                                           \
        }                                                                                          \
    }
HALVE(halve8, uint8_t, int, 0)
HALVE(halve10, uint16_t, int, 6)

static void halve_rows(const Dav1dPicture *p, CVPixelBufferRef target, int part, int parts) {
    const bool deep = p->p.bpc > 8;
    const int lastRow = (p->p.h + 1) / 2 - 1, last = (p->p.w + 1) / 2 - 1;
    static const int between[3] = {0, 4, 4}, first[3] = {1, 4, 3};
    const int *wy = p->seq_hdr->chr == DAV1D_CHR_COLOCATED ? first : between;
    for (int plane = 0; plane < 2; plane++) {
        const int h = (int)CVPixelBufferGetHeightOfPlane(target, plane);
        const int w = (int)CVPixelBufferGetWidthOfPlane(target, plane);
        uint8_t *base = CVPixelBufferGetBaseAddressOfPlane(target, plane);
        const size_t stride = CVPixelBufferGetBytesPerRowOfPlane(target, plane);
        for (int y = h * part / parts; y < h * (part + 1) / parts; y++) {
            void *out = base + stride * y;
            if (!plane) {
                const uint8_t *a = (uint8_t *)p->data[0] + p->stride[0] * 2 * y, *b = a + p->stride[0];
                if (deep) halve10_luma((const void *)a, (const void *)b, out, w);
                else halve8_luma(a, b, out, w);
                continue;
            }
            const void *u[3], *v[3];
            const int rows[3] = {MAX(2 * y - 1, 0), MIN(2 * y, lastRow), MIN(2 * y + 1, lastRow)};
            for (int i = 0; i < 3; i++) {
                u[i] = (uint8_t *)p->data[1] + p->stride[1] * rows[i];
                v[i] = (uint8_t *)p->data[2] + p->stride[1] * rows[i];
            }
            if (deep) halve10_chroma((const void *)u, (const void *)v, wy, out, w, last);
            else halve8_chroma((const void *)u, (const void *)v, wy, out, w, last);
        }
    }
}

static bool convert_on_cpu(const Dav1dPicture *p, CVPixelBufferRef target) {
    if (CVPixelBufferLockBaseAddress(target, 0)) return false;
    const int parts = (int64_t)p->p.w * p->p.h > 4000000 ? 4 : 1;
    const bool half = CVPixelBufferGetWidth(target) < (size_t)p->p.w;
    dispatch_apply(parts, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                   ^(size_t i) { (half ? halve_rows : convert_rows)(p, target, (int)i, parts); });
    CVPixelBufferUnlockBaseAddress(target, 0);
    return true;
}

// MARK: Color description

static void attach(CVPixelBufferRef buffer, CFStringRef key, CFTypeRef value) {
    if (value) CVBufferSetAttachment(buffer, key, value, kCVAttachmentMode_ShouldPropagate);
}

// Bitstream first, then the container, then the usual guess from the picture size.
static CFStringRef color_name(AV1Decoder *d, CFStringRef key, int code, CFStringRef (*name)(int),
                              CFStringRef hd, CFStringRef sd) {
    const bool unspecified = code == 0 || code == 2 || code == 3;
    CFStringRef value = unspecified ? NULL : name(code);
    if (!value) value = (__bridge CFStringRef)d->container[(__bridge NSString *)key];
    return value ? value : d->picture.p.h > 576 ? hd : sd;
}

// Big-endian payloads as in the HEVC SEI messages, which is what Core Video expects.
static NSData *mastering_payload(const Dav1dMasteringDisplay *m) {
    struct __attribute__((packed)) {
        uint16_t gbr[3][2], white[2];
        uint32_t max, min;
    } out;
    static const int order[3] = {1, 2, 0}; // dav1d stores red, green, blue
#define CHROMATICITY(v) htons((uint16_t)(((v) * 50000u + 32768) >> 16)) // 0.16 to units of 0.00002
    for (int i = 0; i < 3; i++)
        for (int k = 0; k < 2; k++) out.gbr[i][k] = CHROMATICITY(m->primaries[order[i]][k]);
    for (int k = 0; k < 2; k++) out.white[k] = CHROMATICITY(m->white_point[k]);
#undef CHROMATICITY
    // Luminance: 24.8 and 18.14 fixed point to units of 0.0001 cd/m2.
    out.max = htonl((uint32_t)(((uint64_t)m->max_luminance * 10000 + 128) >> 8));
    out.min = htonl((uint32_t)(((uint64_t)m->min_luminance * 10000 + 8192) >> 14));
    return [NSData dataWithBytes:&out length:sizeof(out)];
}

static void describe(AV1Decoder *d, const Dav1dPicture *p, CVPixelBufferRef buffer) {
    const Dav1dSequenceHeader *s = p->seq_hdr;
    CFStringRef transfer = color_name(d, kCVImageBufferTransferFunctionKey, s->trc,
                                      CVTransferFunctionGetStringForIntegerCodePoint,
                                      kCVImageBufferTransferFunction_ITU_R_709_2,
                                      kCVImageBufferTransferFunction_ITU_R_709_2);
    attach(buffer, kCVImageBufferTransferFunctionKey, transfer);
    attach(buffer, kCVImageBufferColorPrimariesKey,
           color_name(d, kCVImageBufferColorPrimariesKey, s->pri, CVColorPrimariesGetStringForIntegerCodePoint,
                      kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferColorPrimaries_SMPTE_C));
    attach(buffer, kCVImageBufferYCbCrMatrixKey,
           color_name(d, kCVImageBufferYCbCrMatrixKey, s->mtrx, CVYCbCrMatrixGetStringForIntegerCodePoint,
                      kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_601_4));
    CFTypeRef siting = s->chr == DAV1D_CHR_COLOCATED  ? kCVImageBufferChromaLocation_TopLeft
                       : s->chr == DAV1D_CHR_VERTICAL ? kCVImageBufferChromaLocation_Left
                                                      : NULL;
    if (!siting) siting = (__bridge CFTypeRef)d->container[(__bridge id)kCVImageBufferChromaLocationTopFieldKey];
    attach(buffer, kCVImageBufferChromaLocationTopFieldKey, siting);

    // HDR10 static metadata. HLG does not use it.
    if (CFEqual(transfer, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ)) {
        id mastering = p->mastering_display ? mastering_payload(p->mastering_display) : nil;
        id light = nil;
        if (p->content_light) {
            const uint16_t levels[2] = {htons(p->content_light->max_content_light_level),
                                        htons(p->content_light->max_frame_average_light_level)};
            light = [NSData dataWithBytes:levels length:sizeof(levels)];
        }
        if (!mastering) mastering = d->container[(__bridge id)kCVImageBufferMasteringDisplayColorVolumeKey];
        if (!light) light = d->container[(__bridge id)kCVImageBufferContentLightLevelInfoKey];
        attach(buffer, kCVImageBufferMasteringDisplayColorVolumeKey, (__bridge CFTypeRef)mastering);
        attach(buffer, kCVImageBufferContentLightLevelInfoKey, (__bridge CFTypeRef)light);
    }
    for (id key in @[ (__bridge id)kCVImageBufferPixelAspectRatioKey, (__bridge id)kCVImageBufferCleanApertureKey ])
        attach(buffer, (__bridge CFStringRef)key, (__bridge CFTypeRef)d->container[key]);
}

// MARK: Output

static bool prepare_pool(AV1Decoder *d) {
    const Dav1dPicture *p = &d->picture;
    const bool full = p->seq_hdr->color_range;
    const int format = p->p.bpc == 10 ? (full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                                              : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                                      : (full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                                              : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    const bool half = d->half && p->p.w % 2 == 0 && p->p.h % 2 == 0 &&
                      !d->container[(__bridge id)kCVImageBufferCleanApertureKey];
    const int width = p->p.w >> half, height = p->p.h >> half;
    if (d->pool && d->width == width && d->height == height && d->format == format) return true;
    drop_pool(d);
    // Never age buffers out: the backend caches one texture pair per surface.
    NSDictionary *poolAttributes = @{(__bridge id)kCVPixelBufferPoolMaximumBufferAgeKey : @0};
    NSDictionary *attributes = @{
        (__bridge id)kCVPixelBufferWidthKey : @(width),
        (__bridge id)kCVPixelBufferHeightKey : @(height),
        (__bridge id)kCVPixelBufferPixelFormatTypeKey : @(format),
        (__bridge id)kCVPixelBufferIOSurfacePropertiesKey : @{},
        (__bridge id)kCVPixelBufferMetalCompatibilityKey : @YES,
    };
    if (CVPixelBufferPoolCreate(NULL, (__bridge CFDictionaryRef)poolAttributes,
                                (__bridge CFDictionaryRef)attributes, &d->pool))
        return false;
    d->width = width;
    d->height = height;
    d->format = format;
    return true;
}

static CVPixelBufferRef copy_frame(AV1Decoder *d) {
    if (!d->picture.data[0] || !prepare_pool(d)) return NULL;
    CVPixelBufferRef buffer = NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(NULL, d->pool, &buffer)) return NULL;
    describe(d, &d->picture, buffer); // First: packing takes the picture away.
    if (![d->metal beginPacking:&d->picture into:buffer] && !convert_on_cpu(&d->picture, buffer)) {
        CVPixelBufferRelease(buffer);
        return NULL;
    }
    return buffer;
}

CVPixelBufferRef av1_copy_frame(AV1Decoder *d) {
    // The caller decodes whole films in one call. Metal's temporary objects must not pile up there.
    @autoreleasepool {
        return copy_frame(d);
    }
}

AV1Result av1_finish_frame(AV1Decoder *d) {
    if (d->metal && (![d->metal finishPacking] || d->metal.failed)) return AV1ResultGPUFailed;
    return AV1ResultNeedsData;
}
