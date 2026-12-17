#import <Metal/Metal.h>
#import <IOSurface/IOSurface.h>

#include <stdatomic.h>
#include "LF.inc"
static _Atomic int rowsFiltered, failedMetal;
int metal_rows(void) { return atomic_load(&rowsFiltered); }
static _Atomic int mode = 1, outstanding;
void set_gpu_mode(int m) { mode = m; }
@interface PixelGPU : NSObject {
    id<MTLDevice> dev;
    id<MTLCommandQueue> queue, displayQueue;
    id<MTLCommandBuffer> pending;
    Dav1dPicture holding;
    id<MTLComputePipelineState> pipeline, filter;
    NSMutableArray<id<MTLBuffer>> *buffers, *scratch;
}
- (id<MTLBuffer>)acquire:(NSUInteger)n;
- (void)releaseBlock:(id<MTLBuffer>)buf;
- (BOOL)write:(Dav1dPicture *)p to:(CVPixelBufferRef)target;
@end
@implementation PixelGPU
- (instancetype)init {
    self = [super init];
    if (!self)
        return nil;
    dev = MTLCreateSystemDefaultDevice();
    if (!dev)
        return nil;
    queue = [dev newCommandQueue];
    displayQueue = [dev newCommandQueue];
    buffers = [NSMutableArray new];
    scratch = [NSMutableArray new];
    NSError *err = nil;
    NSString *src =
        @"#include <metal_stdlib>\n"
         "using namespace metal;\n"
         "kernel void p010(device const ushort *s [[buffer(0)]],constant uint4& layout [[buffer(1)]],"
         "texture2d<float,access::write> y [[texture(0)]],texture2d<float,access::write> uv "
         "[[texture(1)]],uint2 i [[thread_position_in_grid]]){"
         "uint2 t=i*2;uint h=t.y*layout.x+t.x;uint c=i.y*layout.y+i.x;"
         "constexpr float scale=64.0f/65535.0f;"
         "y.write(float4(float(s[h])*scale),t);y.write(float4(float(s[h+1])*scale),t+uint2(1,0));"
         "y.write(float4(float(s[h+layout.x])*scale),t+uint2(0,1));y.write(float4(float(s[h+layout.x+1])"
         "*scale),t+uint2(1,1));"
         "uv.write(float4(float(s[layout.z+c])*scale,float(s[layout.w+c])*scale,0,1),i);}";
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
    if (!lib) {
        NSLog(@"Metal: %@", err);
        return nil;
    }
    pipeline = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"p010"] error:&err];
    if (!pipeline || !queue)
        return nil;
    if (mode) {
        id<MTLLibrary> lib2 = [dev newLibraryWithSource:lfKernel options:nil error:&err];
        if (lib2)
            filter =
                [dev newComputePipelineStateWithFunction:[lib2 newFunctionWithName:@"lf10"] error:&err];
        if (!filter)
            fprintf(stderr, "filter: %s\n", err.localizedDescription.UTF8String);
    }
    return self;
}
- (id<MTLBuffer>)acquire:(NSUInteger)n {
    @synchronized(buffers) {
        while (buffers.count) {
            id<MTLBuffer> b = buffers.lastObject;
            [buffers removeLastObject];
            if (b.length == n)
                return b;
        }
    }
    return [dev newBufferWithLength:n options:MTLResourceStorageModeShared];
}
- (void)releaseBlock:(id<MTLBuffer>)buf {
    @synchronized(buffers) {
        [buffers addObject:buf];
    }
}
- (BOOL)write:(Dav1dPicture *)p to:(CVPixelBufferRef)target {
    const int w = p->p.w, h = p->p.h;
    if (w % 2 || h % 2 || p->p.bpc != 10)
        return NO;
    IOSurfaceRef surf = CVPixelBufferGetIOSurface(target);
    if (!surf)
        return NO;
    id<MTLTexture> tex[2];
    for (int i = 0; i < 2; i++) {
        MTLTextureDescriptor *desc = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:i ? MTLPixelFormatRG16Unorm : MTLPixelFormatR16Unorm
                                         width:w >> i
                                        height:h >> i
                                     mipmapped:NO];
        desc.usage = MTLTextureUsageShaderWrite;
        desc.storageMode = MTLStorageModeShared;
        tex[i] = [dev newTextureWithDescriptor:desc iosurface:surf plane:i];
        if (!tex[i])
            return NO;
    }
    id<MTLCommandBuffer> cmd = [displayQueue commandBuffer];
    id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
    if (!enc)
        return NO;
    uint32_t layout[] = {p->stride[0] / 2, p->stride[1] / 2, (p->data[1] - p->data[0]) / 2,
                         (p->data[2] - p->data[0]) / 2};
    [enc setComputePipelineState:pipeline];
    [enc setBuffer:(__bridge id<MTLBuffer>)p->allocator_data offset:0 atIndex:0];
    [enc setBytes:layout length:sizeof(layout) atIndex:1];
    [enc setTexture:tex[0] atIndex:0];
    [enc setTexture:tex[1] atIndex:1];
    [enc dispatchThreads:MTLSizeMake(w / 2, h / 2, 1) threadsPerThreadgroup:MTLSizeMake(32, 8, 1)];
    [enc endEncoding];
    [cmd commit];
#ifdef PIPE
    holding = *p;
    memset(p, 0, sizeof(*p));
    pending = cmd;
    return YES;
#else
    [cmd waitUntilCompleted];
    return cmd.status == MTLCommandBufferStatusCompleted;
#endif
}
- (BOOL)complete {
    if (!pending)
        return YES;
    [pending waitUntilCompleted];
    BOOL success = pending.status == MTLCommandBufferStatusCompleted;
    pending = nil;
    dav1d_picture_unref(&holding);
    return success;
}
- (BOOL)available {
    return filter != nil;
}
- (BOOL)filter:(const Dav1dPicture *)p
         masks:(const void *)masks
         msize:(int)ms
        levels:(const void *)lv
          step:(int)stride
           lut:(const void *)lut
           row:(int)sby
        height:(int)h4
            uv:(const void *)uv {
    id<MTLBuffer> pix = (__bridge id<MTLBuffer>)p->allocator_data;
    if (!filter || pix.contents != p->data[0])
        return NO;
    const int back = sby > 0;
    const int ch = uv ? (h4 + 1) / 2 : 0;
    NSUInteger mb = ms * (p->p.w / 128), offset = (mb + 255) & ~255;
    id<MTLBuffer> data = nil;
    @synchronized(scratch) {
        if (scratch.count) {
            data = scratch.lastObject;
            [scratch removeLastObject];
        }
    }
    if (!data || data.length < offset + 4 * stride * 50)
        data = [dev newBufferWithLength:offset + 4 * stride * 50 options:MTLResourceStorageModeShared];
    if (!data)
        return NO;
    memcpy(data.contents, masks, mb);
    memcpy(data.contents + offset, (const uint8_t *)lv - back * stride * 4, 4 * stride * (back + h4));
    if (uv)
        memcpy(data.contents + offset + 4 * stride * 33, (const uint8_t *)uv - back * stride * 4,
               4 * stride * (back + ch));
    id<MTLCommandBuffer> cmd = [queue commandBuffer];
    if (!cmd)
        return NO;
    id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
    if (!enc)
        return NO;
    [enc setComputePipelineState:filter];
    [enc setBuffer:pix offset:0 atIndex:0];
    [enc setBuffer:data offset:0 atIndex:1];
    [enc setBuffer:data offset:offset atIndex:2];
    [enc setBytes:lut length:128 atIndex:3];
    for (int i = 0; i < 2; i++) {
        uint32_t a[] = {ms / 4,
                        stride,
                        sby,
                        p->stride[0] / 2,
                        back,
                        i,
                        h4,
                        p->p.w / 2,
                        stride * 33,
                        p->stride[1] / 2,
                        (p->data[1] - p->data[0]) / 2,
                        (p->data[2] - p->data[0]) / 2};
        [enc setBytes:a length:sizeof(a) atIndex:4];
        [enc dispatchThreads:MTLSizeMake(p->p.w, h4 + ch, 1)
            threadsPerThreadgroup:MTLSizeMake(64, 2, 1)];
        if (!i)
            [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
    }
    [enc endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted];
    @synchronized(scratch) {
        [scratch addObject:data];
    }
    if (cmd.status != MTLCommandBufferStatusCompleted) {
        atomic_store(&failedMetal, 1);
    }
    atomic_fetch_add(&rowsFiltered, 1);
    return YES;
}

@end
static void *registeredGPU;
int av1_filter_possible(void *cookie, const Dav1dPicture *p) {
    return cookie && cookie == registeredGPU && [(__bridge PixelGPU *)cookie available] &&
           p->allocator_data;
}
int av1_filter_metal(void *cookie, const Dav1dPicture *p, const void *masks, int ms, const void *levels,
                     int step, const void *lut, int sby, int h4, const void *uv) {
    @autoreleasepool {
        int policy = atomic_load(&mode);
        int busy = atomic_fetch_add(&outstanding, 1);
        int result = (policy < 2 || busy < policy - 1) && [(__bridge PixelGPU *)cookie filter:p
                                                                                        masks:masks
                                                                                        msize:ms
                                                                                       levels:levels
                                                                                         step:step
                                                                                          lut:lut
                                                                                          row:sby
                                                                                       height:h4
                                                                                           uv:uv];
        atomic_fetch_sub(&outstanding, 1);
        return result;
    }
}

static int allocPic(Dav1dPicture *p, void *cookie) {
    if (p->p.layout != DAV1D_PIXEL_LAYOUT_I420)
        return DAV1D_ERR(EINVAL);
    size_t w = (p->p.w + 127) & ~127, h = (p->p.h + 127) & ~127;
    size_t ys = w * (p->p.bpc > 8 ? 2 : 1), cs = ys / 2;
    if (!(ys % 1024))
        ys += 64;
    if (!(cs % 1024))
        cs += 64;
    size_t luma = ys * h + 64, chroma = cs * (h / 2) + 64;
    PixelGPU *gpu = (__bridge PixelGPU *)cookie;
    id<MTLBuffer> b = [gpu acquire:luma + 2 * chroma];
    if (!b)
        return DAV1D_ERR(ENOMEM);
    p->stride[0] = ys;
    p->stride[1] = cs;
    p->data[0] = b.contents;
    p->data[1] = p->data[0] + luma;
    p->data[2] = p->data[1] + chroma;
    p->allocator_data = (__bridge_retained void *)b;
    return 0;
}
static void freePic(Dav1dPicture *p, void *cookie) {
    PixelGPU *gpu = (__bridge PixelGPU *)cookie;
    id<MTLBuffer> b = (__bridge_transfer id<MTLBuffer>)p->allocator_data;
    [gpu releaseBlock:b];
}
