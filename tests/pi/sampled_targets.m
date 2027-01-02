// A texture is drawn and then sampled, over and over, as games and apps do with effects: in one or more passes, whole or
// in part, one picture or several in a command buffer. Every picture must have the latest contents. Then measures each
// case. Passes on an Apple GPU. No screen required.
// clang -O2 -fobjc-arc -framework Metal -framework Foundation sampled_targets.m -o sampled_targets
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

enum { W = 1920, H = 1080, WARM = 12, RUNS = 60, TOGETHER = 3 };
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLRenderPipelineState> gPaint, gShow;
static id<MTLSamplerState> gSampler;
static int gChecks, gFailed;

static id<MTLTexture> picture(void) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    return [gDevice newTextureWithDescriptor:d];
}

static void finish(id<MTLCommandBuffer> c) {
    [c commit];
    [c waitUntilCompleted];
    if (c.error) {
        printf("FAIL: %s\n", c.error.description.UTF8String);
        gFailed++;
    }
}

static void draw(id<MTLCommandBuffer> c, id<MTLTexture> from, id<MTLTexture> to, uint32_t number, MTLScissorRect r, bool clear) {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = to;
    d.colorAttachments[0].loadAction = clear ? MTLLoadActionClear : MTLLoadActionLoad;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:d];
    [e setRenderPipelineState:from ? gShow : gPaint];
    [e setFragmentBytes:&number length:sizeof(number) atIndex:0];
    if (from) {
        [e setFragmentTexture:from atIndex:0];
        [e setFragmentSamplerState:gSampler atIndex:0];
    }
    [e setScissorRect:r];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}

static void check(const char *name, id<MTLTexture> t, const uint32_t *expected) {
    id<MTLBuffer> b = [gDevice newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(W, H, 1)
              toBuffer:b destinationOffset:0 destinationBytesPerRow:W * 4 destinationBytesPerImage:W * H * 4];
    [e endEncoding];
    finish(c);
    const uint32_t *p = b.contents;
    unsigned wrong = 0;
    for (unsigned i = 0; i < W * H; ++i) wrong += p[i] != expected[i];
    gChecks++;
    if (wrong) printf("FAIL %s: %u pixels\n", name, wrong), gFailed++;
}

static int later(const void *a, const void *b) {
    const double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

/* passes: how many draw the texture before it is sampled. WHOLE: each draws everything. PART: the first does, and the
 * others a quarter of it. SMALL: each draws 92x55 pixels somewhere else. together: pictures in a command buffer. */
enum size { WHOLE, PART, SMALL };
static void run(const char *name, unsigned passes, enum size size, unsigned together) {
    const bool small = size == SMALL;
    id<MTLTexture> drawn = picture(), shown[TOGETHER];
    for (unsigned k = 0; k < together; ++k) shown[k] = picture();
    uint32_t *expected = calloc(W * H * TOGETHER, 4), *now = calloc(W * H, 4);
    double times[RUNS];
    uint32_t number = 0;
    for (unsigned i = 0; i < WARM + RUNS; ++i) @autoreleasepool {
        const bool checked = i % 12 == 11;
        const uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        id<MTLCommandBuffer> c = [gQueue commandBuffer];
        for (unsigned k = 0; k < together; ++k) {
            for (unsigned p = 0; p < passes; ++p, ++number) {
                MTLScissorRect r = { 0, 0, W, H };
                if (small && number) r = (MTLScissorRect){ number * 461 % (W - 92), number * 231 % (H - 55), 92, 55 };
                else if (p && size == PART) r = (MTLScissorRect){ W / 4, H / 4, W / 2, H / 2 };
                draw(c, nil, drawn, number, r, !small && !p);
                if (small || checked)
                    for (NSUInteger y = r.y; y < r.y + r.height; ++y)
                        for (NSUInteger x = r.x; x < r.x + r.width; ++x)
                            now[y * W + x] = 0xff000000 | (x * 7 + number * 19 & 255) << 16 | (y * 13 + number * 11 & 255) << 8 | (x + y + number * 5 & 255);
            }
            draw(c, drawn, shown[k], 0, (MTLScissorRect){ 0, 0, W, H }, true);
            if (checked) memcpy(expected + W * H * k, now, W * H * 4);
        }
        finish(c);
        if (i >= WARM) times[i - WARM] = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6 / together;
        if (checked) {
            check(name, drawn, now);
            for (unsigned k = 0; k < together; ++k) check(name, shown[k], expected + W * H * k);
        }
    }
    qsort(times, RUNS, sizeof(double), later);
    printf("%-44s %u in a command buffer: %7.3f ms per picture\n", name, together, times[RUNS / 2]);
    free(expected);
    free(now);
}

int main(void) {
    @autoreleasepool {
        gDevice = MTLCreateSystemDefaultDevice();
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        id<MTLLibrary> lib = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
            "vertex float4 cover(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }\n"
            "fragment float4 paint(float4 p [[position]], constant uint &n [[buffer(0)]]) { uint x = p.x, y = p.y;\n"
            "  return float4((x * 7 + n * 19) & 255, (y * 13 + n * 11) & 255, (x + y + n * 5) & 255, 255) / 255; }\n"
            "fragment float4 show(float4 p [[position]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {\n"
            "  return t.sample(s, p.xy / float2(1920, 1080)); }" options:nil error:&error];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [lib newFunctionWithName:@"cover"];
        d.fragmentFunction = [lib newFunctionWithName:@"paint"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        gPaint = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        d.fragmentFunction = [lib newFunctionWithName:@"show"];
        gShow = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        gSampler = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        if (!gPaint || !gShow) return printf("FAIL: %s\n", error.description.UTF8String), 1;
        for (unsigned together = 1; together <= TOGETHER; together += TOGETHER - 1) {
            run("drawn in one pass", 1, WHOLE, together);
            run("drawn in a pass, a quarter in another", 2, PART, together);
            run("drawn in a pass, a quarter in three others", 4, PART, together);
            run("drawn in two whole passes", 2, WHOLE, together);
            run("drawn in three whole passes", 3, WHOLE, together);
            run("92x55 pixels drawn", 1, SMALL, together);
            run("92x55 pixels drawn twice", 2, SMALL, together);
        }
        printf("%s: %d of %d checks failed\n", gFailed ? "FAIL" : "PASS", gFailed, gChecks);
    }
    return gFailed != 0;
}
