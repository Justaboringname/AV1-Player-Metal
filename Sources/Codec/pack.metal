#include <metal_stdlib>
using namespace metal;

// Planar 10-bit 4:2:0 in one buffer to P010. Each thread writes a 2x2 luma block and one UV pair.
struct PackArgs {
    uint lumaStride, chromaStride, uOffset, vOffset;
};

kernel void pack_p010(device const ushort *src [[buffer(0)]],
                      constant PackArgs &a [[buffer(1)]],
                      texture2d<float, access::write> luma [[texture(0)]],
                      texture2d<float, access::write> chroma [[texture(1)]],
                      uint2 i [[thread_position_in_grid]]) {
    // P010 keeps its 10 bits at the top of each 16-bit word.
    constexpr float scale = 64.0f / 65535.0f;
    const uint2 t = i * 2;
    const uint y = t.y * a.lumaStride + t.x;
    const uint c = i.y * a.chromaStride + i.x;
    luma.write(float4(float(src[y]) * scale), t);
    luma.write(float4(float(src[y + 1]) * scale), t + uint2(1, 0));
    luma.write(float4(float(src[y + a.lumaStride]) * scale), t + uint2(0, 1));
    luma.write(float4(float(src[y + a.lumaStride + 1]) * scale), t + uint2(1, 1));
    chroma.write(float4(float(src[a.uOffset + c]) * scale, float(src[a.vOffset + c]) * scale, 0, 1), i);
}
