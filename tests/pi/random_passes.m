// Random passes, copies, dispatches and CPU writes on a few textures of random size and format, several command buffers
// on their way at once. Prints a hash of all textures for each start value. Two builds of the driver that draw the same
// print the same: random_passes 1 100 >before, then again with the other build, and diff. No screen required.
// clang -O2 -fobjc-arc -framework Metal -framework Foundation random_passes.m -o random_passes
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <stdlib.h>

enum { TEXTURES = 6, BUFFERS = 14 };
static const MTLPixelFormat kFormats[] = { MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA16Float, MTLPixelFormatR8Unorm };
typedef struct { float corners[4][2], color[4], size[2]; uint32_t mode, salt; } Draw;
static const float kWhole[4][2] = { { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } };
static uint64_t gRandom;
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static id<MTLComputePipelineState> gFill, gSample;
static id<MTLSamplerState> gSamplers[2];
static NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *gPipelines;

static uint32_t any(uint32_t n) {
    gRandom = gRandom * 6364136223846793005ull + 1442695040888963407ull;
    return (uint32_t)(gRandom >> 33) % n;
}

static id<MTLRenderPipelineState> pipeline(MTLPixelFormat format, bool blend, bool sample) {
    NSNumber *key = @(format * 4 + blend * 2 + sample);
    if (!gPipelines[key]) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:@"corner"];
        d.fragmentFunction = [gLibrary newFunctionWithName:sample ? @"sampled" : @"plain"];
        d.colorAttachments[0].pixelFormat = format;
        d.colorAttachments[0].blendingEnabled = blend;
        d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        gPipelines[key] = [gDevice newRenderPipelineStateWithDescriptor:d error:NULL];
    }
    return gPipelines[key];
}

static unsigned bytes(MTLPixelFormat f) { return f == MTLPixelFormatRGBA16Float ? 8 : f == MTLPixelFormatR8Unorm ? 1 : 4; }

static id<MTLRenderCommandEncoder> encoder(id<MTLCommandBuffer> c, id<MTLTexture> t, bool load) {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = t;
    d.colorAttachments[0].loadAction = load ? MTLLoadActionLoad : MTLLoadActionClear;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    const double r = any(256) / 255., g = any(256) / 255., b = any(256) / 255.;
    d.colorAttachments[0].clearColor = MTLClearColorMake(r, g, b, 1);
    return [c renderCommandEncoderWithDescriptor:d];
}

static void quad(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> p, const Draw *d, id<MTLTexture> t, id<MTLSamplerState> s, MTLPrimitiveType type) {
    [e setRenderPipelineState:p];
    [e setVertexBytes:d length:sizeof(*d) atIndex:0];
    [e setFragmentBytes:d length:sizeof(*d) atIndex:0];
    if (t) {
        [e setFragmentTexture:t atIndex:0];
        [e setFragmentSamplerState:s atIndex:0];
    }
    [e drawPrimitives:type vertexStart:0 vertexCount:4];
}

/* A few or about 64 draws, with and without scissors, partial viewports, lines and points */
static void pass(id<MTLCommandBuffer> c, id<MTLTexture> to, unsigned index, id<MTLTexture> const *textures, id<MTLTexture> const *views, unsigned favorite) {
    const unsigned w = (unsigned)to.width, h = (unsigned)to.height;
    id<MTLRenderCommandEncoder> e = encoder(c, to, any(6));
    const unsigned draws = any(12) ? 1 + any(7) : 62 + any(6), scissors = any(5);
    for (unsigned k = 0; k < draws; ++k) {
        const unsigned from = any(2) ? favorite : any(TEXTURES);
        const bool sample = any(2) && from != index;
        id<MTLTexture> source = views[from] && !any(5) ? views[from] : textures[from];
        Draw d = { .size = { w, h }, .mode = any(2), .salt = any(1000) };
        for (int i = 0; i < 4; ++i) d.color[i] = any(256) / 255.f;
        const float x = any(2000) / 1000.f - 1, y = any(2000) / 1000.f - 1, reach = any(3) ? .3f : 2.5f;
        for (int i = 0; i < 4; ++i) {
            d.corners[i][0] = x + (any(2000) / 1000.f - 1) * reach;
            d.corners[i][1] = y + (any(2000) / 1000.f - 1) * reach;
        }
        if (!any(3)) memcpy(d.corners, kWhole, sizeof(kWhole));
        MTLScissorRect r = { 0, 0, w, h };
        if (scissors && (scissors > 1 || any(2))) {
            r.x = any(w);
            r.y = any(h);
            r.width = 1 + any(any(2) ? w - (unsigned)r.x : MIN(w - (unsigned)r.x, 64u));
            r.height = 1 + any(any(2) ? h - (unsigned)r.y : MIN(h - (unsigned)r.y, 64u));
        }
        [e setScissorRect:r];
        MTLViewport v = { 0, 0, w, h, 0, 1 };
        if (!any(4)) {
            v.originX = any(w) - w / 3.;
            v.originY = any(h) - h / 3.;
            v.width = 1 + any(w);
            v.height = 1 + any(h);
        }
        [e setViewport:v];
        const unsigned type = any(8);
        const bool blend = !any(3);
        quad(e, pipeline(to.pixelFormat, blend, sample), &d, sample ? source : nil, gSamplers[any(2)],
             type == 0 ? MTLPrimitiveTypeLineStrip : type == 1 ? MTLPrimitiveTypePoint : MTLPrimitiveTypeTriangleStrip);
    }
    [e endEncoding];
}

static void dispatch(id<MTLCommandBuffer> c, id<MTLTexture> to, id<MTLTexture> from) {
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:from ? gSample : gFill];
    [e setTexture:to atIndex:0];
    if (from) {
        [e setTexture:from atIndex:1];
        [e setSamplerState:gSamplers[any(2)] atIndex:0];
    }
    const uint32_t w = (uint32_t)to.width, h = (uint32_t)to.height, x = any(w), y = any(h), v[4] = { x, y, any(1000) };
    [e setBytes:v length:sizeof(v) atIndex:0];
    const uint32_t width = 1 + any(w - x), height = 1 + any(h - y);
    [e dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
}

static uint64_t hashed(uint64_t hash, id<MTLBuffer> b) {
    const uint64_t *p = b.contents;
    for (size_t i = 0; i < b.length / 8; ++i) hash = (hash ^ p[i]) * 1099511628211ull;
    return hash;
}

static uint64_t run(uint64_t start, unsigned *failed) {
    gRandom = start * 0x9E3779B97F4A7C15ull + 12345;
    id<MTLTexture> textures[TEXTURES], views[TEXTURES];
    for (int i = 0; i < TEXTURES; ++i) {
        const MTLPixelFormat f = kFormats[i < 3 ? i : (int)any(4)];
        const unsigned size = any(4);
        const unsigned w = size == 0 ? 1 + any(70) : size == 1 ? 65 + any(500) : size == 2 ? 600 + any(1400) : 1920;
        const unsigned h = size == 0 ? 1 + any(70) : size == 1 ? 65 + any(400) : size == 2 ? 300 + any(800) : 1080;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
        d.storageMode = any(3) ? MTLStorageModePrivate : MTLStorageModeShared;
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView |
                  (f == MTLPixelFormatBGRA8Unorm ? 0 : MTLTextureUsageShaderWrite);
        textures[i] = [gDevice newTextureWithDescriptor:d];
        const bool swapped = any(2);
        views[i] = f == MTLPixelFormatBGRA8Unorm ? [textures[i] newTextureViewWithPixelFormat:swapped ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatBGRA8Unorm_sRGB]
                 : f == MTLPixelFormatRGBA8Unorm ? [textures[i] newTextureViewWithPixelFormat:swapped ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatRGBA8Unorm_sRGB] : nil;
        id<MTLCommandBuffer> c = [gQueue commandBuffer];
        [encoder(c, textures[i], false) endEncoding];
        [c commit];
    }
    NSMutableArray<id<MTLCommandBuffer>> *all = [NSMutableArray array];
    const unsigned favorite = any(TEXTURES);   /* often drawn to and sampled in turn */
    for (int n = 0; n < BUFFERS; ++n) @autoreleasepool {
        id<MTLCommandBuffer> c = [gQueue commandBuffer];
        for (unsigned k = 0, steps = 1 + any(4); k < steps; ++k) {
            const unsigned i = any(2) ? favorite : any(TEXTURES), what = any(10), other = any(2) ? favorite : any(TEXTURES);
            id<MTLTexture> t = textures[i];
            if (what < 2 && t.pixelFormat != MTLPixelFormatBGRA8Unorm) {
                dispatch(c, t, other != i && any(3) ? textures[other] : nil);
            } else if (what == 2) {
                for (unsigned s = 0; s < TEXTURES; ++s) {
                    if (s == i || textures[s].pixelFormat != t.pixelFormat) continue;
                    const unsigned w = (unsigned)MIN(t.width, textures[s].width), h = (unsigned)MIN(t.height, textures[s].height), x = any(w), y = any(h);
                    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
                    [e copyFromTexture:textures[s] sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(x, y, 0) sourceSize:MTLSizeMake(w - x, h - y, 1)
                             toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(x, y, 0)];
                    [e endEncoding];
                    break;
                }
            } else {
                pass(c, views[i] && !any(4) ? views[i] : t, i, textures, views, favorite);
            }
        }
        [c commit];
        [all addObject:c];
        const unsigned after = any(5);
        if (after < 2) [c waitUntilCompleted];
        for (int i = 0; after == 1 && i < TEXTURES; ++i) {   /* the CPU writes a part of the first shared one */
            id<MTLTexture> t = textures[i];
            if (t.storageMode != MTLStorageModeShared) continue;
            const unsigned x = any((uint32_t)t.width), y = any((uint32_t)t.height), b = bytes(t.pixelFormat);
            const unsigned w = (unsigned)MIN(t.width - x, 40), h = (unsigned)MIN(t.height - y, 30);
            NSMutableData *d = [NSMutableData dataWithLength:w * h * b];
            uint8_t *p = d.mutableBytes;
            for (unsigned k = 0; k < w * h * b; ++k) p[k] = b == 8 && k % 2 ? 0x38 : any(256);   /* halves below 1 */
            [t replaceRegion:MTLRegionMake2D(x, y, w, h) mipmapLevel:0 withBytes:p bytesPerRow:w * b];
            break;
        }
    }
    /* each texture, and how a pass sees it */
    uint64_t hash = 14695981039346656037ull;
    for (int i = 0; i < TEXTURES; ++i) @autoreleasepool {
        id<MTLTexture> t = textures[i];
        const unsigned w = (unsigned)t.width, h = (unsigned)t.height, row = (w * bytes(t.pixelFormat) + 255) & ~255u, wide = (w * 8 + 255) & ~255u;
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:w height:h mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModePrivate;
        id<MTLTexture> seen = [gDevice newTextureWithDescriptor:td];
        id<MTLBuffer> a = [gDevice newBufferWithLength:row * h options:MTLResourceStorageModeShared];
        id<MTLBuffer> b = [gDevice newBufferWithLength:wide * h options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> c = [gQueue commandBuffer];
        id<MTLRenderCommandEncoder> r = encoder(c, seen, false);
        Draw d = { .color = { 1, 1, 1, 1 }, .size = { w, h }, .mode = 2 };
        memcpy(d.corners, kWhole, sizeof(kWhole));
        quad(r, pipeline(MTLPixelFormatRGBA16Float, false, true), &d, t, gSamplers[0], MTLPrimitiveTypeTriangleStrip);
        [r endEncoding];
        id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
        [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
                  toBuffer:a destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row * h];
        [e copyFromTexture:seen sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
                  toBuffer:b destinationOffset:0 destinationBytesPerRow:wide destinationBytesPerImage:wide * h];
        [e endEncoding];
        [c commit];
        [c waitUntilCompleted];
        *failed += c.status != MTLCommandBufferStatusCompleted;
        hash = hashed(hashed(hash, a), b);
    }
    for (id<MTLCommandBuffer> c in all) *failed += c.status != MTLCommandBufferStatusCompleted;
    return hash;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        gDevice = MTLCreateSystemDefaultDevice();
        gQueue = [gDevice newCommandQueue];
        gPipelines = [NSMutableDictionary dictionary];
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
            "struct Draw { packed_float2 corners[4]; float4 color; float2 size; uint mode, salt; };\n"
            "struct Corner { float4 at [[position]]; float size [[point_size]]; };\n"
            "vertex Corner corner(uint i [[vertex_id]], constant Draw &d [[buffer(0)]]) {\n"
            "  return { float4(float2(d.corners[i]), 0, 1), float(1 + d.salt % 9) }; }\n"
            "fragment float4 plain(Corner v [[stage_in]], constant Draw &d [[buffer(0)]]) { uint x = v.at.x, y = v.at.y;\n"
            "  return d.mode == 0 ? d.color : float4((x * 7 + d.salt * 19) & 255, (y * 13 + d.salt * 11) & 255, (x + y + d.salt * 5) & 255, 128 + (x & 127)) / 255; }\n"
            "fragment float4 sampled(Corner v [[stage_in]], constant Draw &d [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {\n"
            "  float2 uv = v.at.xy / d.size; return d.mode == 2 ? t.sample(s, uv) : t.sample(s, d.mode ? uv : uv * 0.5f + 0.125f) * d.color; }\n"
            "kernel void fill(uint2 p [[thread_position_in_grid]], constant uint4 &v [[buffer(0)]], texture2d<float, access::write> t [[texture(0)]]) {\n"
            "  uint2 q = p + v.xy; t.write(float4((q.x * 3 + v.z) & 255, (q.y * 5 + v.z) & 255, (q.x ^ q.y) & 255, 255) / 255, q); }\n"
            "kernel void sample(uint2 p [[thread_position_in_grid]], constant uint4 &v [[buffer(0)]], texture2d<float, access::write> t [[texture(0)]],\n"
            "                   texture2d<float> from [[texture(1)]], sampler s [[sampler(0)]]) {\n"
            "  uint2 q = p + v.xy; t.write(from.sample(s, (float2(q) + 0.5f) / float2(t.get_width(), t.get_height()), level(0)), q); }" options:nil error:&error];
        if (!gLibrary) return printf("FAIL: %s\n", error.description.UTF8String), 1;
        gFill = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"fill"] error:&error];
        gSample = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"sample"] error:&error];
        MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
        gSamplers[0] = [gDevice newSamplerStateWithDescriptor:d];
        d.minFilter = d.magFilter = MTLSamplerMinMagFilterLinear;
        gSamplers[1] = [gDevice newSamplerStateWithDescriptor:d];
        if (!gFill || !gSample) return printf("FAIL: %s\n", error.description.UTF8String), 1;
        const int first = argc > 1 ? atoi(argv[1]) : 1, count = argc > 2 ? atoi(argv[2]) : 20;
        int bad = 0;
        for (int i = first; i < first + count; ++i) @autoreleasepool {
            unsigned failed = 0;
            const uint64_t hash = run(i, &failed);
            printf("%d %016llx%s\n", i, hash, failed ? " FAIL: a command buffer" : "");
            bad += failed > 0;
        }
        return bad != 0;
    }
}
