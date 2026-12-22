/*
 * Copyright © 2018, VideoLAN and dav1d authors
 * Copyright © 2018, Two Orioles, LLC
 * All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *
 * 1. Redistributions of source code must retain the above copyright notice, this
 *    list of conditions and the following disclaimer.
 *
 * 2. Redistributions in binary form must reproduce the above copyright notice,
 *    this list of conditions and the following disclaimer in the documentation
 *    and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
 * ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 * WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR
 * ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 * (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
 * LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
 * ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
 * SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#include <metal_stdlib>
using namespace metal;
#include "DeblockArgs.h"

inline int iabs(int a){return max(a,-a);}
inline int iclip_pixel(int a){return clamp(a,0,1023);}
inline void edge(device ushort *dst,int strideb,int wd,int E,int I,int H){
    constexpr int bitdepth_min_8=2;
    constexpr int F=4;
        int p6, p5, p4, p3, p2;
        int p1 = dst[strideb * -2], p0 = dst[strideb * -1];
        int q0 = dst[strideb * +0], q1 = dst[strideb * +1];
        int q2, q3, q4, q5, q6;
        int fm, flat8out=0, flat8in=0;

        fm = iabs(p1 - p0) <= I && iabs(q1 - q0) <= I &&
             iabs(p0 - q0) * 2 + (iabs(p1 - q1) >> 1) <= E;

        if (wd > 4) {
            p2 = dst[strideb * -3];
            q2 = dst[strideb * +2];

            fm &= iabs(p2 - p1) <= I && iabs(q2 - q1) <= I;

            if (wd > 6) {
                p3 = dst[strideb * -4];
                q3 = dst[strideb * +3];

                fm &= iabs(p3 - p2) <= I && iabs(q3 - q2) <= I;
            }
        }
        if (!fm) return;

        if (wd >= 16) {
            p6 = dst[strideb * -7];
            p5 = dst[strideb * -6];
            p4 = dst[strideb * -5];
            q4 = dst[strideb * +4];
            q5 = dst[strideb * +5];
            q6 = dst[strideb * +6];

            flat8out = iabs(p6 - p0) <= F && iabs(p5 - p0) <= F &&
                       iabs(p4 - p0) <= F && iabs(q4 - q0) <= F &&
                       iabs(q5 - q0) <= F && iabs(q6 - q0) <= F;
        }

        if (wd >= 6)
            flat8in = iabs(p2 - p0) <= F && iabs(p1 - p0) <= F &&
                      iabs(q1 - q0) <= F && iabs(q2 - q0) <= F;

        if (wd >= 8)
            flat8in &= iabs(p3 - p0) <= F && iabs(q3 - q0) <= F;

        if (wd >= 16 && (flat8out & flat8in)) {
            dst[strideb * -6] = (p6 + p6 + p6 + p6 + p6 + p6 * 2 + p5 * 2 +
                                 p4 * 2 + p3 + p2 + p1 + p0 + q0 + 8) >> 4;
            dst[strideb * -5] = (p6 + p6 + p6 + p6 + p6 + p5 * 2 + p4 * 2 +
                                 p3 * 2 + p2 + p1 + p0 + q0 + q1 + 8) >> 4;
            dst[strideb * -4] = (p6 + p6 + p6 + p6 + p5 + p4 * 2 + p3 * 2 +
                                 p2 * 2 + p1 + p0 + q0 + q1 + q2 + 8) >> 4;
            dst[strideb * -3] = (p6 + p6 + p6 + p5 + p4 + p3 * 2 + p2 * 2 +
                                 p1 * 2 + p0 + q0 + q1 + q2 + q3 + 8) >> 4;
            dst[strideb * -2] = (p6 + p6 + p5 + p4 + p3 + p2 * 2 + p1 * 2 +
                                 p0 * 2 + q0 + q1 + q2 + q3 + q4 + 8) >> 4;
            dst[strideb * -1] = (p6 + p5 + p4 + p3 + p2 + p1 * 2 + p0 * 2 +
                                 q0 * 2 + q1 + q2 + q3 + q4 + q5 + 8) >> 4;
            dst[strideb * +0] = (p5 + p4 + p3 + p2 + p1 + p0 * 2 + q0 * 2 +
                                 q1 * 2 + q2 + q3 + q4 + q5 + q6 + 8) >> 4;
            dst[strideb * +1] = (p4 + p3 + p2 + p1 + p0 + q0 * 2 + q1 * 2 +
                                 q2 * 2 + q3 + q4 + q5 + q6 + q6 + 8) >> 4;
            dst[strideb * +2] = (p3 + p2 + p1 + p0 + q0 + q1 * 2 + q2 * 2 +
                                 q3 * 2 + q4 + q5 + q6 + q6 + q6 + 8) >> 4;
            dst[strideb * +3] = (p2 + p1 + p0 + q0 + q1 + q2 * 2 + q3 * 2 +
                                 q4 * 2 + q5 + q6 + q6 + q6 + q6 + 8) >> 4;
            dst[strideb * +4] = (p1 + p0 + q0 + q1 + q2 + q3 * 2 + q4 * 2 +
                                 q5 * 2 + q6 + q6 + q6 + q6 + q6 + 8) >> 4;
            dst[strideb * +5] = (p0 + q0 + q1 + q2 + q3 + q4 * 2 + q5 * 2 +
                                 q6 * 2 + q6 + q6 + q6 + q6 + q6 + 8) >> 4;
        } else if (wd >= 8 && flat8in) {
            dst[strideb * -3] = (p3 + p3 + p3 + 2 * p2 + p1 + p0 + q0 + 4) >> 3;
            dst[strideb * -2] = (p3 + p3 + p2 + 2 * p1 + p0 + q0 + q1 + 4) >> 3;
            dst[strideb * -1] = (p3 + p2 + p1 + 2 * p0 + q0 + q1 + q2 + 4) >> 3;
            dst[strideb * +0] = (p2 + p1 + p0 + 2 * q0 + q1 + q2 + q3 + 4) >> 3;
            dst[strideb * +1] = (p1 + p0 + q0 + 2 * q1 + q2 + q3 + q3 + 4) >> 3;
            dst[strideb * +2] = (p0 + q0 + q1 + 2 * q2 + q3 + q3 + q3 + 4) >> 3;
        } else if (wd == 6 && flat8in) {
            dst[strideb * -2] = (p2 + 2 * p2 + 2 * p1 + 2 * p0 + q0 + 4) >> 3;
            dst[strideb * -1] = (p2 + 2 * p1 + 2 * p0 + 2 * q0 + q1 + 4) >> 3;
            dst[strideb * +0] = (p1 + 2 * p0 + 2 * q0 + 2 * q1 + q2 + 4) >> 3;
            dst[strideb * +1] = (p0 + 2 * q0 + 2 * q1 + 2 * q2 + q2 + 4) >> 3;
        } else {
            const int hev = iabs(p1 - p0) > H || iabs(q1 - q0) > H;

#define iclip_diff(v) clamp(int(v), -128 * (1 << bitdepth_min_8), \
                                128 * (1 << bitdepth_min_8) - 1)

            if (hev) {
                int f = iclip_diff(p1 - q1), f1, f2;
                f = iclip_diff(3 * (q0 - p0) + f);

                f1 = min(f + 4, (128 << bitdepth_min_8) - 1) >> 3;
                f2 = min(f + 3, (128 << bitdepth_min_8) - 1) >> 3;

                dst[strideb * -1] = iclip_pixel(p0 + f2);
                dst[strideb * +0] = iclip_pixel(q0 - f1);
            } else {
                int f = iclip_diff(3 * (q0 - p0));

                const int f1 = min(f + 4, (128 << bitdepth_min_8) - 1) >> 3;
                const int f2 = min(f + 3, (128 << bitdepth_min_8) - 1) >> 3;

                dst[strideb * -1] = iclip_pixel(p0 + f2);
                dst[strideb * +0] = iclip_pixel(q0 - f1);

                f = (f1 + 1) >> 1;
                dst[strideb * -2] = iclip_pixel(p1 + f);
                dst[strideb * +1] = iclip_pixel(q1 - f);
            }
#undef iclip_diff
        }
}
kernel void deblock10(device ushort *pixels [[buffer(0)]],
                      device const uint *masks [[buffer(1)]],
                      device const uchar4 *levels [[buffer(2)]],
                      constant uchar *limits [[buffer(3)]], // Av1FilterLUT: e[64], then i[64]
                      constant DeblockArgs &a [[buffer(4)]],
                      uint2 xy [[thread_position_in_grid]]) {
    const bool across = a.horizontalEdges != 0;
    const uint lane = xy.x & 3;
    device ushort *edgeStart;
    uint level, width, stride;

    if (xy.y < a.blockRows) {
        const uint x = xy.x >> 2, y = xy.y;
        // The picture border is never filtered.
        if ((across ? y + a.superblockRow * 32 : x) == 0) return;
        // filter_y[direction][32 positions][3 sizes], each size a 32-bit row mask.
        const uint m = (x >> 5) * a.maskWords + (across ? 32 + y : x & 31) * 3;
        const uint bit = 1u << (across ? (x & 31) : y);
        if (!((masks[m] | masks[m + 1] | masks[m + 2]) & bit)) return;
        width = (masks[m + 2] & bit) ? 16 : (masks[m + 1] & bit) ? 8 : 4;

        const uint index = a.levelStride * (y + a.rowsAbove) + x;
        level = levels[index][a.horizontalEdges];
        if (!level) level = levels[index - (across ? a.levelStride : 1u)][a.horizontalEdges];
        stride = across ? a.lumaStride : 1;
        edgeStart = pixels + (a.superblockRow * 128 + 4 * y + (across ? 0 : lane)) * a.lumaStride
                    + 4 * x + (across ? lane : 0);
    } else {
        // U sits in the left half of the grid and V in the right half. They share the transform
        // mask but have their own levels.
        const uint plane = xy.x >= a.halfWidth ? 1 : 0;
        const uint x = (xy.x - plane * a.halfWidth) >> 2, y = xy.y - a.blockRows;
        if ((across ? a.superblockRow * 16 + y : x) == 0) return;
        // filter_uv follows filter_y (192 words): [direction][32 positions][2 sizes][2 halves].
        const uint m = (x >> 4) * a.maskWords + 192 + (across ? 32 + y : x & 15) * 2;
        const uint k = across ? (x & 15) : y;
        const uint bit = 1u << ((k & 7) + (k >> 3) * 16);
        if (!((masks[m] | masks[m + 1]) & bit)) return;
        width = (masks[m + 1] & bit) ? 6 : 4;

        const uint index = a.chromaLevels + a.levelStride * (y + a.rowsAbove) + x;
        level = levels[index][plane + 2];
        if (!level) level = levels[index - (across ? a.levelStride : 1u)][plane + 2];
        stride = across ? a.chromaStride : 1;
        edgeStart = pixels + a.planeOffset[plane]
                    + (a.superblockRow * 64 + 4 * y + (across ? 0 : lane)) * a.chromaStride
                    + 4 * x + (across ? lane : 0);
    }
    if (!level || level > 63) return;
    edge(edgeStart, int(stride), int(width), int(limits[level]) << 2, int(limits[64 + level]) << 2,
         int(level >> 4) << 2);
}
