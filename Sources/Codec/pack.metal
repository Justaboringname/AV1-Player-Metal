#include <metal_stdlib>
using namespace metal;

// Planar 10-bit 4:2:0 in one buffer to P010, which keeps its 10 bits at the top of each word.
struct PackArgs {
    uint lumaStride, chromaStride, uOffset, vOffset;
    uint width, height; // of the luma source, both even
    uint topLeftChroma; // sited on the first of the two luma rows, not between them
};
constant float scale = 64.0f / 65535.0f;

// Each thread writes a 2x2 luma block and one UV pair.
kernel void pack_p010(device const ushort *src [[buffer(0)]],
                      constant PackArgs &a [[buffer(1)]],
                      texture2d<float, access::write> luma [[texture(0)]],
                      texture2d<float, access::write> chroma [[texture(1)]],
                      uint2 i [[thread_position_in_grid]]) {
    const uint2 t = i * 2;
    const uint y = t.y * a.lumaStride + t.x;
    const uint c = i.y * a.chromaStride + i.x;
    luma.write(float4(float(src[y]) * scale), t);
    luma.write(float4(float(src[y + 1]) * scale), t + uint2(1, 0));
    luma.write(float4(float(src[y + a.lumaStride]) * scale), t + uint2(0, 1));
    luma.write(float4(float(src[y + a.lumaStride + 1]) * scale), t + uint2(1, 1));
    chroma.write(float4(float(src[a.uOffset + c]) * scale, float(src[a.vOffset + c]) * scale, 0, 1), i);
}

// The same at half the width and height. Luma is the mean of 2x2 samples. Chroma sits a quarter of
// a sample off that grid, so its mean is weighted to keep colors where they were.
kernel void pack_half(device const ushort *src [[buffer(0)]],
                      constant PackArgs &a [[buffer(1)]],
                      texture2d<float, access::write> luma [[texture(0)]],
                      texture2d<float, access::write> chroma [[texture(1)]],
                      uint2 i [[thread_position_in_grid]]) {
    for (uint n = 0; n < 4; n++) {
        const uint2 out = i * 2 + uint2(n & 1, n >> 1);
        if (out.x * 2 >= a.width || out.y * 2 >= a.height) continue; // half of 4050 rows is odd
        device const ushort *p = src + out.y * 2 * a.lumaStride + out.x * 2;
        const uint sum = p[0] + p[1] + p[a.lumaStride] + p[a.lumaStride + 1];
        luma.write(float4(float((sum + 2) >> 2) * scale), out);
    }
    const uint2 last = uint2(a.width, a.height) / 2 - 1;
    const uint x[3] = {i.x ? 2 * i.x - 1 : 0, min(2 * i.x, last.x), min(2 * i.x + 1, last.x)};
    const uint y[3] = {i.y ? 2 * i.y - 1 : 0, min(2 * i.y, last.y), min(2 * i.y + 1, last.y)};
    const uint3 wx = uint3(1, 4, 3), wy = a.topLeftChroma ? wx : uint3(0, 4, 4);
    uint2 sum = 0;
    for (uint r = a.topLeftChroma ? 0 : 1; r < 3; r++) {
        for (uint k = 0; k < 3; k++) {
            const uint at = y[r] * a.chromaStride + x[k];
            sum += wy[r] * wx[k] * uint2(src[a.uOffset + at], src[a.vOffset + at]);
        }
    }
    chroma.write(float4(float2((sum + 32) >> 6) * scale, 0, 1), i);
}
