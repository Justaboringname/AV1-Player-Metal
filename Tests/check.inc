#ifdef EXACT
#include <CommonCrypto/CommonDigest.h>

// Only hash the visible bytes. Core Video may align each plane's stride.
void check_p010(CVPixelBufferRef image, int64_t pts) {
    if (CVPixelBufferGetPixelFormatType(image) != kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange &&
        CVPixelBufferGetPixelFormatType(image) != kCVPixelFormatType_420YpCbCr10BiPlanarFullRange) {
        fprintf(stderr, "Expected a 10-bit 4:2:0 frame.\n");
        exit(2);
    }
    if (CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly)) exit(3);
    uint8_t bytes[8][CC_SHA256_DIGEST_LENGTH], *base = bytes[0];
    dispatch_apply(8, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i){
        int plane = i >= 6, step = plane ? 2 : 6, part = plane ? i-6 : i;
        size_t h = CVPixelBufferGetHeightOfPlane(image, plane);
        size_t width = CVPixelBufferGetWidthOfPlane(image, plane) * (plane ? 4 : 2);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(image, plane);
        const uint8_t *src = CVPixelBufferGetBaseAddressOfPlane(image, plane);
        CC_SHA256_CTX ctx;
        CC_SHA256_Init(&ctx);
        for (size_t y = part*h/step; y < (part+1)*h/step; y++)
            CC_SHA256_Update(&ctx, src + y*stride, (CC_LONG)width);
        CC_SHA256_Final(base + i * CC_SHA256_DIGEST_LENGTH, &ctx);
    });
    CVPixelBufferUnlockBaseAddress(image,kCVPixelBufferLock_ReadOnly);
    unsigned char result[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes, sizeof(bytes), result);
    printf("%lld ",pts);
    for (int i=0; i<32; i++) printf("%02x",result[i]);
    printf("\n");
}
#endif
