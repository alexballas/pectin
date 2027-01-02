// An app keeps a picture of 1920x1080 and draws only what changed: small parts far from each other, as a desktop app
// does. The rest must stay as it was. Then measures each case. Passes on an Apple GPU. No screen required.
// clang -O2 -fobjc-arc -framework Metal -framework Foundation separate_updates.m -o separate_updates
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

enum { W = 1920, H = 1080, WARM = 8, RUNS = 101 };
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLRenderPipelineState> gPaint;
static id<MTLTexture> gPicture;
static uint32_t gExpected[H][W];
static int gChecks, gFailed;

static void finish(id<MTLCommandBuffer> c) {
    [c commit];
    [c waitUntilCompleted];
    if (c.error) {
        printf("FAIL: %s\n", c.error.description.UTF8String);
        gFailed++;
    }
}

static id<MTLRenderCommandEncoder> encoder(id<MTLCommandBuffer> c, bool clear, double green) {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = gPicture;
    d.colorAttachments[0].loadAction = clear ? MTLLoadActionClear : MTLLoadActionLoad;
    d.colorAttachments[0].clearColor = MTLClearColorMake(0, green, 0, 1);
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    return [c renderCommandEncoderWithDescriptor:d];
}

static void check(const char *name) {
    id<MTLBuffer> b = [gDevice newBufferWithLength:sizeof(gExpected) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    [e copyFromTexture:gPicture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(W, H, 1)
              toBuffer:b destinationOffset:0 destinationBytesPerRow:W * 4 destinationBytesPerImage:sizeof(gExpected)];
    [e endEncoding];
    finish(c);
    const uint32_t *p = b.contents, *q = &gExpected[0][0];
    unsigned wrong = 0;
    for (unsigned i = 0; i < W * H; ++i) wrong += p[i] != q[i];
    gChecks++;
    if (wrong) printf("FAIL %s: %u pixels\n", name, wrong), gFailed++;
}

static void fill(MTLScissorRect r, uint32_t color) {
    for (NSUInteger y = r.y; y < r.y + r.height; ++y)
        for (NSUInteger x = r.x; x < r.x + r.width; ++x) gExpected[y][x] = color;
}

static int later(const void *a, const void *b) {
    const double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

/* moves: every part is 7 pixels further in each picture. clear: the pass clears the picture first. */
static void run(const char *name, const MTLScissorRect *parts, unsigned count, bool moves, bool clear) {
    id<MTLCommandBuffer> first = [gQueue commandBuffer];
    [encoder(first, true, 1) endEncoding];
    finish(first);
    fill((MTLScissorRect){ 0, 0, W, H }, 0xff00ff00);
    double times[RUNS];
    for (unsigned i = 0; i < WARM + RUNS; ++i) @autoreleasepool {
        const uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        id<MTLCommandBuffer> c = [gQueue commandBuffer];
        id<MTLRenderCommandEncoder> e = encoder(c, clear, i & 1);
        [e setRenderPipelineState:gPaint];
        if (clear) fill((MTLScissorRect){ 0, 0, W, H }, i & 1 ? 0xff00ff00 : 0xff000000);
        for (unsigned k = 0; k < count; ++k) {
            MTLScissorRect r = parts[k];
            if (moves) r.x = (r.x + 7 * i) % (W - r.width);
            const uint32_t red = i + k + 1;
            [e setFragmentBytes:&red length:sizeof(red) atIndex:0];
            [e setScissorRect:r];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            if (moves || clear || i + 1 == WARM || i + 1 == WARM + RUNS) fill(r, 0xff000000 | red << 16);
        }
        [e endEncoding];
        finish(c);
        if (i >= WARM) times[i - WARM] = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6;
        if (i + 1 == WARM || i + 1 == WARM + RUNS || (moves && i % 10 == 0)) check(name);
    }
    qsort(times, RUNS, sizeof(double), later);
    printf("%-38s %7.3f ms\n", name, times[RUNS / 2]);
}

int main(void) {
    @autoreleasepool {
        gDevice = MTLCreateSystemDefaultDevice();
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        id<MTLLibrary> lib = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
            "vertex float4 cover(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }\n"
            "fragment float4 paint(constant uint &c [[buffer(0)]]) { return float4(c / 255.f, 0, 0, 1); }" options:nil error:&error];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [lib newFunctionWithName:@"cover"];
        d.fragmentFunction = [lib newFunctionWithName:@"paint"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        gPaint = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
        t.storageMode = MTLStorageModePrivate;
        t.usage = MTLTextureUsageRenderTarget;
        gPicture = [gDevice newTextureWithDescriptor:t];
        if (!gPaint || !gPicture) return printf("FAIL: %s\n", error.description.UTF8String), 1;
        run("two opposite corners", (MTLScissorRect[]){ { 0, 0, 64, 48 }, { W - 64, H - 48, 64, 48 } }, 2, false, false);
        run("four small parts", (MTLScissorRect[]){ { 15, 12, 164, 50 }, { 1497, 7, 212, 59 }, { 810, 700, 140, 50 }, { 17, 930, 228, 98 } }, 4, false, false);
        run("four small parts that move", (MTLScissorRect[]){ { 15, 12, 164, 50 }, { 1497, 7, 212, 59 }, { 810, 700, 140, 50 }, { 17, 930, 228, 98 } }, 4, true, false);
        run("a bar at the top and the bottom", (MTLScissorRect[]){ { 0, 0, W, 32 }, { 0, H - 32, W, 32 } }, 2, false, false);
        run("a large part and a scroll bar", (MTLScissorRect[]){ { 30, 75, 1180, 920 }, { 1850, 77, 12, 100 } }, 2, false, false);
        run("the whole picture", (MTLScissorRect[]){ { 0, 0, 32, 32 }, { 0, 0, W, H } }, 2, false, false);
        run("two corners after a clear", (MTLScissorRect[]){ { 0, 0, 64, 48 }, { W - 64, H - 48, 64, 48 } }, 2, false, true);
        printf("%s: %d of %d checks failed\n", gFailed ? "FAIL" : "PASS", gFailed, gChecks);
    }
    return gFailed != 0;
}
