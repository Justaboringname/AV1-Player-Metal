// Shared by MetalBackend.m and deblock.metal. All strides and offsets count elements, not bytes.
struct DeblockArgs {
    unsigned int maskWords;     // 32-bit words per Av1Filter
    unsigned int levelStride;   // 4x4 blocks per row of the level map
    unsigned int superblockRow;
    unsigned int lumaStride;
    unsigned int rowsAbove;     // 1 when the level map starts one row early
    unsigned int horizontalEdges; // 0: filter across columns, 1: filter across rows
    unsigned int blockRows;     // 4x4 luma rows in this superblock row
    unsigned int halfWidth;
    unsigned int chromaLevels;  // start of the chroma level map
    unsigned int chromaStride;
    unsigned int planeOffset[2]; // U and V
};
