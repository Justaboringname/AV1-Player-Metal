// Shared by MetalBackend.m and deblock.metal. Strides and offsets count samples, not bytes.
struct DeblockArgs {
    unsigned int lumaStride, chromaStride;
    unsigned int planeOffset[2]; // U and V
    unsigned int firstRow;       // luma row where this superblock row starts
    unsigned int across;         // 0: vertical edges, filtered along rows. 1: horizontal edges.
};

// One edge, four samples long, packed into 32 bits.
//   0-11 column and 12-16 row in steps of 4 samples of its plane, the row within the superblock row
//   17-22 level, 23-24 plane, 25-26 size: 0 is 4 taps, 1 is 8 (6 for chroma), 2 is 16
#define DEBLOCK_EDGE(x, y, level, plane, size) \
    ((unsigned)(x) | (unsigned)(y) << 12 | (unsigned)(level) << 17 | (unsigned)(plane) << 23 | (unsigned)(size) << 25)
