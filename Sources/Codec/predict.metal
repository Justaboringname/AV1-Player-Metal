#include <metal_stdlib>
using namespace metal;
#include "PredictOp.h"

// AV1 translational inter prediction for 8-bit and 10-bit video, bit-exact with dav1d's put_8tap,
// prep_8tap, avg and w_avg, which keep 4 fractional bits at either depth. Every intermediate value is
// an integer below 2^24, so 32-bit float arithmetic is exact. A thread computes four neighboring
// samples; a threadgroup computes one PredictUnit.

template <typename Sample> struct Depth;
template <> struct Depth<uchar> {
    typedef packed_uchar4 Four;
    static constant constexpr float highest = 255;
};
template <> struct Depth<ushort> {
    typedef packed_ushort4 Four;
    static constant constexpr float highest = 1023;
};

template <typename Sample> struct PredictPictures {
    device const Sample *references[7];
    uint stride[2]; // luma, chroma
    uint planeOffset[3];
    int width[2], height[2];
};

struct Taps {
    float4 a, b;
};
// dav1d_mc_subpel_filters: regular, smooth, sharp, then regular and smooth for sides up to 4.
// Entry 0 of each set is the unfiltered sample.
constant Taps filters[5 * 16] = {
    {float4(0, 0, 0, 64), float4(0, 0, 0, 0)},
    {float4(0, 1, -3, 63), float4(4, -1, 0, 0)},
    {float4(0, 1, -5, 61), float4(9, -2, 0, 0)},
    {float4(0, 1, -6, 58), float4(14, -4, 1, 0)},
    {float4(0, 1, -7, 55), float4(19, -5, 1, 0)},
    {float4(0, 1, -7, 51), float4(24, -6, 1, 0)},
    {float4(0, 1, -8, 47), float4(29, -6, 1, 0)},
    {float4(0, 1, -7, 42), float4(33, -6, 1, 0)},
    {float4(0, 1, -7, 38), float4(38, -7, 1, 0)},
    {float4(0, 1, -6, 33), float4(42, -7, 1, 0)},
    {float4(0, 1, -6, 29), float4(47, -8, 1, 0)},
    {float4(0, 1, -6, 24), float4(51, -7, 1, 0)},
    {float4(0, 1, -5, 19), float4(55, -7, 1, 0)},
    {float4(0, 1, -4, 14), float4(58, -6, 1, 0)},
    {float4(0, 0, -2, 9), float4(61, -5, 1, 0)},
    {float4(0, 0, -1, 4), float4(63, -3, 1, 0)},
    {float4(0, 0, 0, 64), float4(0, 0, 0, 0)},
    {float4(0, 1, 14, 31), float4(17, 1, 0, 0)},
    {float4(0, 0, 13, 31), float4(18, 2, 0, 0)},
    {float4(0, 0, 11, 31), float4(20, 2, 0, 0)},
    {float4(0, 0, 10, 30), float4(21, 3, 0, 0)},
    {float4(0, 0, 9, 29), float4(22, 4, 0, 0)},
    {float4(0, 0, 8, 28), float4(23, 5, 0, 0)},
    {float4(0, -1, 8, 27), float4(24, 6, 0, 0)},
    {float4(0, -1, 7, 26), float4(26, 7, -1, 0)},
    {float4(0, 0, 6, 24), float4(27, 8, -1, 0)},
    {float4(0, 0, 5, 23), float4(28, 8, 0, 0)},
    {float4(0, 0, 4, 22), float4(29, 9, 0, 0)},
    {float4(0, 0, 3, 21), float4(30, 10, 0, 0)},
    {float4(0, 0, 2, 20), float4(31, 11, 0, 0)},
    {float4(0, 0, 2, 18), float4(31, 13, 0, 0)},
    {float4(0, 0, 1, 17), float4(31, 14, 1, 0)},
    {float4(0, 0, 0, 64), float4(0, 0, 0, 0)},
    {float4(-1, 1, -3, 63), float4(4, -1, 1, 0)},
    {float4(-1, 3, -6, 62), float4(8, -3, 2, -1)},
    {float4(-1, 4, -9, 60), float4(13, -5, 3, -1)},
    {float4(-2, 5, -11, 58), float4(19, -7, 3, -1)},
    {float4(-2, 5, -11, 54), float4(24, -9, 4, -1)},
    {float4(-2, 5, -12, 50), float4(30, -10, 4, -1)},
    {float4(-2, 5, -12, 45), float4(35, -11, 5, -1)},
    {float4(-2, 6, -12, 40), float4(40, -12, 6, -2)},
    {float4(-1, 5, -11, 35), float4(45, -12, 5, -2)},
    {float4(-1, 4, -10, 30), float4(50, -12, 5, -2)},
    {float4(-1, 4, -9, 24), float4(54, -11, 5, -2)},
    {float4(-1, 3, -7, 19), float4(58, -11, 5, -2)},
    {float4(-1, 3, -5, 13), float4(60, -9, 4, -1)},
    {float4(-1, 2, -3, 8), float4(62, -6, 3, -1)},
    {float4(0, 1, -1, 4), float4(63, -3, 1, -1)},
    {float4(0, 0, 0, 64), float4(0, 0, 0, 0)},
    {float4(0, 0, -2, 63), float4(4, -1, 0, 0)},
    {float4(0, 0, -4, 61), float4(9, -2, 0, 0)},
    {float4(0, 0, -5, 58), float4(14, -3, 0, 0)},
    {float4(0, 0, -6, 55), float4(19, -4, 0, 0)},
    {float4(0, 0, -6, 51), float4(24, -5, 0, 0)},
    {float4(0, 0, -7, 47), float4(29, -5, 0, 0)},
    {float4(0, 0, -6, 42), float4(33, -5, 0, 0)},
    {float4(0, 0, -6, 38), float4(38, -6, 0, 0)},
    {float4(0, 0, -5, 33), float4(42, -6, 0, 0)},
    {float4(0, 0, -5, 29), float4(47, -7, 0, 0)},
    {float4(0, 0, -5, 24), float4(51, -6, 0, 0)},
    {float4(0, 0, -4, 19), float4(55, -6, 0, 0)},
    {float4(0, 0, -3, 14), float4(58, -5, 0, 0)},
    {float4(0, 0, -2, 9), float4(61, -4, 0, 0)},
    {float4(0, 0, -1, 4), float4(63, -2, 0, 0)},
    {float4(0, 0, 0, 64), float4(0, 0, 0, 0)},
    {float4(0, 0, 15, 31), float4(17, 1, 0, 0)},
    {float4(0, 0, 13, 31), float4(18, 2, 0, 0)},
    {float4(0, 0, 11, 31), float4(20, 2, 0, 0)},
    {float4(0, 0, 10, 30), float4(21, 3, 0, 0)},
    {float4(0, 0, 9, 29), float4(22, 4, 0, 0)},
    {float4(0, 0, 8, 28), float4(23, 5, 0, 0)},
    {float4(0, 0, 7, 27), float4(24, 6, 0, 0)},
    {float4(0, 0, 6, 26), float4(26, 6, 0, 0)},
    {float4(0, 0, 6, 24), float4(27, 7, 0, 0)},
    {float4(0, 0, 5, 23), float4(28, 8, 0, 0)},
    {float4(0, 0, 4, 22), float4(29, 9, 0, 0)},
    {float4(0, 0, 3, 21), float4(30, 10, 0, 0)},
    {float4(0, 0, 2, 20), float4(31, 11, 0, 0)},
    {float4(0, 0, 2, 18), float4(31, 13, 0, 0)},
    {float4(0, 0, 1, 17), float4(31, 15, 0, 0)}};

// Four horizontally filtered samples with 4 fractional bits, from samples -3...8.
static float4 filter_row(float4 a, float4 b, float4 c, constant Taps &t) {
    const float4 sum = a * t.a.x + float4(a.yzw, b.x) * t.a.y + float4(a.zw, b.xy) * t.a.z +
                       float4(a.w, b.xyz) * t.a.w + b * t.b.x + float4(b.yzw, c.x) * t.b.y +
                       float4(b.zw, c.xy) * t.b.z + float4(b.w, c.xyz) * t.b.w;
    return floor((sum + 2.0f) * 0.25f);
}
template <typename Sample> static float4 load(device const Sample *p) {
    return float4(vec<Sample, 4>(*reinterpret_cast<device const typename Depth<Sample>::Four *>(p)));
}
template <typename Sample> static float4 filter_row(device const Sample *p, constant Taps &t) {
    return filter_row(load(p), load(p + 4), load(p + 8), t);
}

// Rounds to samples. Inputs have 4 fractional bits; `first` may still carry more when it is alone.
static float4 finish(const PredictOp op, float4 first, float4 second) {
    if (!(op.flags & PREDICT_COMPOUND)) return floor((first + 8.0f) * (1.0f / 16));
    if (op.weight == 8) return floor((first + second + 16.0f) * (1.0f / 32));
    return floor((first * op.weight + second * (16 - op.weight) + 128.0f) * (1.0f / 256));
}
template <typename Sample> static void store(device Sample *p, float4 result, int width) {
    const vec<Sample, 4> value = vec<Sample, 4>(clamp(result, 0.0f, Depth<Sample>::highest));
    if (width > 2) {
        *reinterpret_cast<device typename Depth<Sample>::Four *>(p) = value;
    } else {
        p[0] = value.x;
        p[1] = value.y;
    }
}

// Whole-sample vertical motion: no second pass.
template <typename Sample>
kernel void predict_rows(device Sample *target [[buffer(0)]],
                         device const PredictOp *ops [[buffer(1)]],
                         constant PredictPictures<Sample> &pictures [[buffer(2)]],
                         device const PredictUnit *units [[buffer(3)]],
                         uint index [[threadgroup_position_in_grid]],
                         uint thread_index [[thread_index_in_threadgroup]]) {
    const PredictUnit unit = units[index];
    const PredictOp op = ops[unit.op];
    const int width = 1 << op.log2Width, height = 1 << op.log2Height;
    const int x = (thread_index & 3) * 4, y = thread_index >> 2;
    if (x >= width || y >= height) return;
    const uint stride = pictures.stride[op.flags & PREDICT_CHROMA];
    const uint offset = (unit.row * 16 + y) * stride + unit.column * 16 + x;
    const uint middle = offset + 3 * stride;
    const float4 first = filter_row(pictures.references[op.reference[0]] + op.source[0] + middle, filters[op.tapsX[0]]);
    float4 second = 0;
    if (op.flags & PREDICT_COMPOUND)
        second = filter_row(pictures.references[op.reference[1]] + op.source[1] + middle, filters[op.tapsX[1]]);
    store(target + op.target + offset, finish(op, first, second), width);
}

static float4 filter_column(threadgroup const float4 (*line)[4], int x, constant Taps &t) {
    return line[0][x] * t.a.x + line[1][x] * t.a.y + line[2][x] * t.a.z + line[3][x] * t.a.w +
           line[4][x] * t.b.x + line[5][x] * t.b.y + line[6][x] * t.b.z + line[7][x] * t.b.w;
}
static float4 filter_columns(const PredictOp op, threadgroup const float4 (*middle)[24][4], int x, int y) {
    const float4 first = filter_column(&middle[0][y], x, filters[op.tapsY[0]]) * (1.0f / 64);
    // A single prediction is rounded only once, in finish(). dav1d does the same.
    if (!(op.flags & PREDICT_COMPOUND)) return finish(op, first, 0);
    const float4 second = filter_column(&middle[1][y], x, filters[op.tapsY[1]]) * (1.0f / 64);
    return finish(op, floor(first + 0.5f), floor(second + 0.5f));
}

// Both filters: 23 rows go through threadgroup memory.
template <typename Sample>
kernel void predict_both(device Sample *target [[buffer(0)]],
                         device const PredictOp *ops [[buffer(1)]],
                         constant PredictPictures<Sample> &pictures [[buffer(2)]],
                         device const PredictUnit *units [[buffer(3)]],
                         uint index [[threadgroup_position_in_grid]],
                         uint thread_index [[thread_index_in_threadgroup]]) {
    threadgroup float4 middle[2][24][4];
    const PredictUnit unit = units[index];
    const PredictOp op = ops[unit.op];
    const int width = 1 << op.log2Width, height = min(1 << op.log2Height, 16);
    const int column = thread_index & 3, x = column * 4, y = thread_index >> 2;
    const uint stride = pictures.stride[op.flags & PREDICT_CHROMA];
    const uint offset = (unit.row * 16 + y) * stride + unit.column * 16 + x;
    if (x < width && y < height + 7) {
        middle[0][y][column] = filter_row(pictures.references[op.reference[0]] + op.source[0] + offset, filters[op.tapsX[0]]);
        if (op.flags & PREDICT_COMPOUND)
            middle[1][y][column] = filter_row(pictures.references[op.reference[1]] + op.source[1] + offset, filters[op.tapsX[1]]);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (x < width && y < height) store(target + op.target + offset, filter_columns(op, middle, column, y), width);
}

// The same near picture borders, where references repeat their outermost samples.
template <typename Sample>
kernel void predict_edge(device Sample *target [[buffer(0)]],
                         device const PredictOp *ops [[buffer(1)]],
                         constant PredictPictures<Sample> &pictures [[buffer(2)]],
                         device const PredictUnit *units [[buffer(3)]],
                         uint index [[threadgroup_position_in_grid]],
                         uint thread_index [[thread_index_in_threadgroup]]) {
    threadgroup float4 middle[2][24][4];
    const PredictUnit unit = units[index];
    const PredictOp op = ops[unit.op];
    const int width = 1 << op.log2Width, height = min(1 << op.log2Height, 16);
    const int column = thread_index & 3, x = column * 4, y = thread_index >> 2;
    const uint chroma = op.flags & PREDICT_CHROMA, stride = pictures.stride[chroma];
    const int2 corner = int2(unit.column, unit.row) * 16;
    if (x < width && y < height + 7) {
        const int lastX = pictures.width[chroma] - 1, lastY = pictures.height[chroma] - 1;
        for (int i = 0; i < (op.flags & PREDICT_COMPOUND ? 2 : 1); i++) {
            device const Sample *line = pictures.references[op.reference[i]] + pictures.planeOffset[op.plane] +
                                        clamp(op.y[i] + corner.y + y - 3, 0, lastY) * int(stride);
            float4 samples[3];
            for (int k = 0; k < 12; k++)
                samples[k / 4][k % 4] = line[clamp(op.x[i] + corner.x + x - 3 + k, 0, lastX)];
            middle[i][y][column] = filter_row(samples[0], samples[1], samples[2], filters[op.tapsX[i]]);
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (x < width && y < height)
        store(target + op.target + (corner.y + y) * stride + corner.x + x, filter_columns(op, middle, column, y), width);
}

#define BOTH_DEPTHS(NAME)                                                                          \
    template [[host_name(#NAME "_8")]] kernel decltype(NAME<uchar>) NAME<uchar>;                   \
    template [[host_name(#NAME "_10")]] kernel decltype(NAME<ushort>) NAME<ushort>;
BOTH_DEPTHS(predict_rows)
BOTH_DEPTHS(predict_both)
BOTH_DEPTHS(predict_edge)
