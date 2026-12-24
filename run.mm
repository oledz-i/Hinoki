// Draws the same quad with the shader made for a 3DS material and with the universal one, and compares them.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <random>
#include <vector>
using Clock = std::chrono::steady_clock;
static double ms(Clock::time_point a) { return std::chrono::duration<double, std::milli>(Clock::now() - a).count(); }
constexpr int N = 64;
struct Vertex { float pos[4], color[4], t0[2], t1[2], t2[2], t0w, quat[4], view[3]; };
int main(int argc, char** argv) { @autoreleasepool {
    setvbuf(stdout, 0, _IOLBF, 0);
    NSString* dir = @(argv[1]); id<MTLDevice> dev = MTLCreateSystemDefaultDevice(); printf("device %s\n", dev.name.UTF8String); id<MTLCommandQueue> queue = [dev newCommandQueue];
    auto text = [&](NSString* n) { return [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:n] encoding:NSUTF8StringEncoding error:nil]; };
    MTLCompileOptions* opt = [MTLCompileOptions new]; opt.languageVersion = MTLLanguageVersion2_4; opt.preserveInvariance = YES;
    if (@available(macOS 15.0, *)) { opt.mathMode = MTLMathModeFast; opt.mathFloatingPointFunctions = MTLMathFloatingPointFunctionsFast; } else opt.fastMathEnabled = YES;
    NSError* err = nil; auto lib = [&](NSString* n) { id<MTLLibrary> l = [dev newLibraryWithSource:text(n) options:opt error:&err]; if (!l) { printf("%s does not compile: %s\n", n.UTF8String, err.localizedDescription.UTF8String); exit(1); } return l; };
    id<MTLFunction> vs = [lib(@"trivial.metal") newFunctionWithName:@"vs_main"];
    auto t = Clock::now(); id<MTLLibrary> ul = lib(@"universal.metal"); printf("universal: source compiled in %.0f ms\n", ms(t));
    id<MTLFunction> uf[2] = {[ul newFunctionWithName:@"fs_universal"], [ul newFunctionWithName:@"fs_universal_depth"]};
    MTLVertexDescriptor* vd = [MTLVertexDescriptor new]; const int sizes[8] = {4, 4, 2, 2, 2, 1, 4, 3}; int at = 0;
    for (int i = 0; i < 8; i++) { vd.attributes[i].format = (MTLVertexFormat)(MTLVertexFormatFloat + sizes[i] - 1); vd.attributes[i].offset = at; vd.attributes[i].bufferIndex = 16; at += sizes[i] * 4; }
    vd.layouts[16].stride = sizeof(Vertex);
    auto pipeline = [&](id<MTLFunction> f, bool depth, int blend) {
        MTLRenderPipelineDescriptor* d = [MTLRenderPipelineDescriptor new]; d.vertexFunction = vs; d.fragmentFunction = f; d.vertexDescriptor = vd; d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
        auto* c = d.colorAttachments[0]; c.pixelFormat = MTLPixelFormatRGBA8Unorm;
        if (blend) { c.blendingEnabled = YES; c.sourceRGBBlendFactor = blend > 4 ? MTLBlendFactorOne : MTLBlendFactorSourceAlpha; c.destinationRGBBlendFactor = (MTLBlendFactor)(blend % 5); c.sourceAlphaBlendFactor = (MTLBlendFactor)(blend % 2); }
        if (depth) d.depthAttachmentPixelFormat = d.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
        id<MTLRenderPipelineState> s = [dev newRenderPipelineStateWithDescriptor:d error:&err]; if (!s) { printf("pipeline: %s\n", err.localizedDescription.UTF8String); exit(1); } return s; };
    for (int v = 0; v < 2; v++) for (int b = 0; b < 8; b++) { t = Clock::now(); pipeline(uf[v], v, b); printf("universal %s blending %d: pipeline in %.1f ms\n", v ? "with depth" : "", b, ms(t)); }
    std::mt19937 r(5); id<MTLTexture> tex[3]; 
    for (auto& x : tex) { MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:32 height:32 mipmapped:NO]; x = [dev newTextureWithDescriptor:d]; std::vector<uint32_t> p(1024); for (auto& c : p) c = r(); [x replaceRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0 withBytes:p.data() bytesPerRow:128]; }
    MTLSamplerDescriptor* sd = [MTLSamplerDescriptor new]; sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeRepeat; sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterNearest; id<MTLSamplerState> samp = [dev newSamplerStateWithDescriptor:sd];
    std::vector<uint16_t> lut(4096); for (size_t i = 0; i < lut.size(); i += 2) { __fp16 a = (r() % 100) / 100.0f, b = (r() % 100) / 1000.0f; memcpy(&lut[i], &a, 2); memcpy(&lut[i + 1], &b, 2); }
    id<MTLBuffer> lutb = [dev newBufferWithBytes:lut.data() length:lut.size() * 2 options:0];
    Vertex q[4]; for (int i = 0; i < 4; i++) { const float x = i & 1 ? 1 : -1, y = i & 2 ? 1 : -1, w = 1 + i * 0.4f; auto& v = q[i]; memset(&v, 0, sizeof v); v.pos[0] = x * w; v.pos[1] = y * w; v.pos[2] = -(0.15f + 0.2f * i) * w; v.pos[3] = w; for (int k = 0; k < 4; k++) v.color[k] = ((i * 5 + k * 3) % 7) / 6.0f; v.t0[0] = x * 0.7f + 0.5f; v.t0[1] = y * 0.7f + 0.5f; v.t1[0] = y; v.t1[1] = x * 1.3f; v.t2[0] = x * 2; v.t2[1] = y * 0.8f; v.t0w = 1 + 0.1f * i; }
    id<MTLBuffer> vb = [dev newBufferWithBytes:q length:sizeof q options:0]; struct { uint32_t clip, flip; float pad[2], coef[4]; float more[64]; } vu{}; vu.flip = 0;
    MTLTextureDescriptor* cd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:N height:N mipmapped:NO]; cd.usage = MTLTextureUsageRenderTarget; id<MTLTexture> color = [dev newTextureWithDescriptor:cd];
    cd.pixelFormat = MTLPixelFormatDepth32Float_Stencil8; cd.storageMode = MTLStorageModePrivate; id<MTLTexture> depth = [dev newTextureWithDescriptor:cd];
    MTLDepthStencilDescriptor* dd = [MTLDepthStencilDescriptor new]; dd.depthWriteEnabled = YES; dd.depthCompareFunction = MTLCompareFunctionAlways; id<MTLDepthStencilState> ds = [dev newDepthStencilStateWithDescriptor:dd]; id<MTLBuffer> back = [dev newBufferWithLength:N * N * 4 options:0];
    int cases = 0, bad = 0, badDepth = 0, worst = 0; long drawn = 0; double source_ms = 0, pipe_ms = 0; std::vector<double> each;
    for (int n = 0;; n++) { @autoreleasepool {
        NSString* name = [NSString stringWithFormat:@"%04d", n]; NSData* bin = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:[name stringByAppendingString:@".bin"]]]; if (!bin) break;
        const char* b = (const char*)bin.bytes; uint32_t extra[3]; memcpy(extra, b + 1328 + 112, 12); const bool has_depth = extra[1];
        t = Clock::now(); id<MTLFunction> f = [lib([name stringByAppendingString:@".metal"]) newFunctionWithName:@"fs_main"]; const double a = ms(t); source_ms += a; t = Clock::now(); id<MTLRenderPipelineState> own = pipeline(f, has_depth, 0); const double c = ms(t); pipe_ms += c; each.push_back(a + c);
        id<MTLRenderPipelineState> two[2] = {own, pipeline(uf[extra[0]], has_depth, 0)}; std::vector<uint8_t> px[2]; std::vector<float> dz[2];
        for (int k = 0; k < 2; k++) {
            id<MTLCommandBuffer> cb = [queue commandBuffer]; MTLRenderPassDescriptor* p = [MTLRenderPassDescriptor renderPassDescriptor]; p.colorAttachments[0].texture = color; p.colorAttachments[0].loadAction = MTLLoadActionClear; p.colorAttachments[0].clearColor = MTLClearColorMake(0.2, 0.9, 0.4, 0.6); p.colorAttachments[0].storeAction = MTLStoreActionStore;
            if (has_depth) { p.depthAttachment.texture = p.stencilAttachment.texture = depth; p.depthAttachment.loadAction = MTLLoadActionClear; p.depthAttachment.clearDepth = 0.777; p.depthAttachment.storeAction = MTLStoreActionStore; }
            id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:p]; [e setRenderPipelineState:two[k]]; if (has_depth) [e setDepthStencilState:ds]; [e setVertexBuffer:vb offset:0 atIndex:16]; [e setVertexBytes:&vu length:sizeof vu atIndex:0];
            struct { float scale, offset; uint32_t enabled, w; } vz{-1, 0, extra[2] != 0, extra[2] == 2}; if (vz.enabled) [e setDepthClipMode:MTLDepthClipModeClamp]; [e setVertexBytes:&vz length:16 atIndex:4];
            [e setFragmentBytes:b length:1328 atIndex:0]; [e setFragmentBuffer:lutb offset:0 atIndex:1]; [e setFragmentBuffer:lutb offset:0 atIndex:2]; [e setFragmentBuffer:lutb offset:0 atIndex:3]; [e setFragmentBytes:b + 1328 length:112 atIndex:4];
            const int slots[3] = {0, 6, 7}; for (int i = 0; i < 3; i++) { [e setFragmentTexture:tex[i] atIndex:slots[i]]; [e setFragmentSamplerState:samp atIndex:i]; }
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4]; [e endEncoding];
            if (has_depth) { id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder]; [bl copyFromTexture:depth sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(N, N, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:N * 4 destinationBytesPerImage:N * N * 4 options:MTLBlitOptionDepthFromDepthStencil]; [bl endEncoding]; }
            id<MTLBlitCommandEncoder> sy = [cb blitCommandEncoder]; if (color.storageMode == MTLStorageModeManaged) [sy synchronizeResource:color]; [sy endEncoding];
            [cb commit]; [cb waitUntilCompleted]; if (cb.error) { printf("%s failed: %s\n", name.UTF8String, cb.error.localizedDescription.UTF8String); return 1; }
            px[k].resize(N * N * 4); [color getBytes:px[k].data() bytesPerRow:N * 4 fromRegion:MTLRegionMake2D(0, 0, N, N) mipmapLevel:0]; dz[k].assign(N * N, 0); if (has_depth) memcpy(dz[k].data(), back.contents, N * N * 4);
        }
        int off = 0, most = 0, offz = 0; for (int i = 0; i < N * N; i++) { int m = 0; for (int c = 0; c < 4; c++) m = std::max(m, abs(px[0][i * 4 + c] - px[1][i * 4 + c])); most = std::max(most, m); off += m > 4; offz += std::fabs(dz[0][i] - dz[1][i]) > 1e-4f; drawn += abs(px[0][i * 4] - 51) > 1 || abs(px[0][i * 4 + 1] - 230) > 1; }
        worst = std::max(worst, most); if (off > N * N / 50) { if (bad++ < 12) printf("%s: %d of %d pixels differ, by %d at most\n", name.UTF8String, off, N * N, most); } if (offz > N * N / 50) { if (badDepth++ < 12) printf("%s: depth differs in %d pixels\n", name.UTF8String, offz); } cases++;
    } }
    std::sort(each.begin(), each.end());
    printf("%d materials, %ld pixels drawn: %d with another picture, %d with another depth; largest difference anywhere %d of 255\n", cases, drawn, bad, badDepth, worst);
    printf("made for the draw: source %.1f ms + pipeline %.1f ms on average, slowest %.0f ms\n", source_ms / cases, pipe_ms / cases, each.back());
    return bad || badDepth;
} }
