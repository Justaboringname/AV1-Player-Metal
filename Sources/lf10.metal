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
kernel void lf10(device ushort *pixels [[buffer(0)]],
                 device const uint *masks [[buffer(1)]],
                 device const uchar4 *levels [[buffer(2)]],
                 constant uchar *lut [[buffer(3)]],
                 constant uint *arg [[buffer(4)]],
                 uint2 xy [[thread_position_in_grid]]) {
    // U and V share the 4:2:0 transform mask, with distinct loop-filter levels.
    if(xy.y>=arg[6]){
        bool row=arg[5]!=0;
        uint halfW=arg[7],plane=xy.x>=halfW?1:0;
        uint x=(xy.x-plane*halfW)>>2,y=xy.y-arg[6];
        if((row?(arg[2]*16+y):x)==0)return;
        uint mi=(x>>4)*arg[0]+192u+(row?32u+y:(x&15u))*2u;
        uint k=row?(x&15):y;
        uint bit=1u<<((k&7)+((k>>3)*16));
        uint m0=masks[mi],m1=masks[mi+1];
        if(!((m0|m1)&bit))return;
        uint index=arg[8]+arg[1]*(y+arg[4])+x;
        uint L=levels[index][plane+2];
        if(!L)L=levels[index-(row?arg[1]:1u)][plane+2];
        if(!L||L>63)return;
        uint lane=xy.x&3;
        uint py=arg[2]*64+4*y+(row?0:lane);
        uint px=4*x+(row?lane:0);
        edge(pixels+arg[10+plane]+py*arg[9]+px,row?int(arg[9]):1,(m1&bit)?6:4,int(lut[L])<<2,int(lut[64+L])<<2,int(L>>4)<<2);
        return;
    }
    uint x=xy.x>>2, y=xy.y;
    bool row=arg[5]!=0;
    if((row ? (y+arg[2]*32) : x)==0)return;
    uint mi=(x>>5)*arg[0]+(row?32+y:x&31)*3;
    uint bit=1u<<(row?(x&31):y);
    uint m0=masks[mi],m1=masks[mi+1],m2=masks[mi+2];
    if(!((m0|m1|m2)&bit))return;
    int wd=(m2&bit)?16:(m1&bit)?8:4;
    uint index=arg[1]*(y+arg[4])+x;
    uint L=levels[index][arg[5]];
    if(!L)L=levels[index-(row?arg[1]:1u)][arg[5]];
    if(!L||L>63)return;
    uint lane=xy.x&3;
    uint py=arg[2]*128+4*y+(row?0:lane);
    uint px=4*x+(row?lane:0);
    edge(pixels+py*arg[3]+px,row?int(arg[3]):1,wd,int(lut[L])<<2,int(lut[64+L])<<2,int(L>>4)<<2);
}
