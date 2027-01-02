// A render target read back with another texel size (renderer/src/metal/surface_cast.h), on the GPU and by hand.
// clang++ -std=c++20 -fobjc-arc -framework Metal -framework Foundation -I vita3k/renderer/src/metal .ci/tests/surface_cast.mm
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <cstdio>
#include <cstring>
#include <vector>

#include "surface_cast.h"
using renderer::metal::SurfaceCast;

struct Format {
    MTLPixelFormat real, raw;
    uint32_t bytes;
};
static const Format formats[] = {
    { MTLPixelFormatR8Unorm, MTLPixelFormatR8Uint, 1 }, { MTLPixelFormatRG8Unorm, MTLPixelFormatR16Uint, 2 }, { MTLPixelFormatR16Float, MTLPixelFormatR16Uint, 2 },
    { MTLPixelFormatB5G6R5Unorm, MTLPixelFormatR16Uint, 2 }, { MTLPixelFormatRGBA8Unorm, MTLPixelFormatR32Uint, 4 }, { MTLPixelFormatRGBA8Unorm_sRGB, MTLPixelFormatR32Uint, 4 },
    { MTLPixelFormatRG16Float, MTLPixelFormatR32Uint, 4 }, { MTLPixelFormatRG11B10Float, MTLPixelFormatR32Uint, 4 }, { MTLPixelFormatRGB10A2Unorm, MTLPixelFormatR32Uint, 4 },
    { MTLPixelFormatRGBA16Float, MTLPixelFormatRG32Uint, 8 }, { MTLPixelFormatRG32Float, MTLPixelFormatRG32Uint, 8 }, { MTLPixelFormatRGBA32Float, MTLPixelFormatRGBA32Uint, 16 },
};

int main() {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            printf("no Metal device here\n");
            return 1;
        }
        printf("device: %s\n", device.name.UTF8String);
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:@(renderer::metal::surface_cast_source) options:nil error:&error];
        if (!library) {
            printf("does not compile: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"cast_surface"] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        int cases = 0, bad = 0;
        // the game's render target: 32 x 16 pixels
        constexpr uint32_t W = 32, H = 16;
        for (const Format &from : formats)
            for (const Format &to : formats)
                for (float scale : { 1.0f, 1.5f, 2.0f })
                    for (int part = 0; part < 2; part++) {
                        if (from.bytes == to.bytes)
                            continue;
                        const uint32_t source_w = W * scale, source_h = H * scale;
                        const uint32_t row_bytes = W * from.bytes;
                        // the whole target, or a part that starts inside it
                        const uint32_t start_byte = part ? 16 : 0, start_row = part ? 4 : 0;
                        const uint32_t target_w = (row_bytes - start_byte) / to.bytes * scale, target_h = (H - start_row) * scale;
                        // what the GPU has: each of our pixels tells where it is
                        std::vector<uint8_t> pixels(source_w * source_h * from.bytes);
                        for (size_t i = 0; i < pixels.size(); i++)
                            pixels[i] = static_cast<uint8_t>((i * 167 + (i >> 8) * 31) & 0x3F);
                        const auto make = [&](const Format &format, uint32_t w, uint32_t h, MTLTextureUsage usage) {
                            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format.real width:w height:h mipmapped:NO];
                            d.usage = usage | MTLTextureUsagePixelFormatView;
                            d.storageMode = MTLStorageModePrivate;
                            return [device newTextureWithDescriptor:d];
                        };
                        id<MTLTexture> source = make(from, source_w, source_h, MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget);
                        id<MTLTexture> target = make(to, target_w, target_h, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
                        id<MTLTexture> source_view = [source newTextureViewWithPixelFormat:from.raw], target_view = [target newTextureViewWithPixelFormat:to.raw];
                        if (!source_view || !target_view) {
                            printf("no view: %lu -> %lu\n", (unsigned long)from.real, (unsigned long)to.real);
                            bad++;
                            continue;
                        }
                        id<MTLBuffer> in = [device newBufferWithBytes:pixels.data() length:pixels.size() options:0];
                        id<MTLBuffer> out = [device newBufferWithLength:target_w * target_h * to.bytes options:0];
                        id<MTLCommandBuffer> commands = [queue commandBuffer];
                        id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
                        [blit copyFromBuffer:in sourceOffset:0 sourceBytesPerRow:source_w * from.bytes sourceBytesPerImage:pixels.size() sourceSize:MTLSizeMake(source_w, source_h, 1)
                                   toTexture:source destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
                        [blit endEncoding];
                        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                        const SurfaceCast cast{ from.bytes, to.bytes, start_byte, start_row, scale, source_w, source_h };
                        [encoder setComputePipelineState:pipeline];
                        [encoder setTexture:source_view atIndex:0];
                        [encoder setTexture:target_view atIndex:1];
                        [encoder setBytes:&cast length:sizeof cast atIndex:0];
                        [encoder dispatchThreadgroups:MTLSizeMake((target_w + 7) / 8, (target_h + 7) / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                        [encoder endEncoding];
                        blit = [commands blitCommandEncoder];
                        [blit copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(target_w, target_h, 1)
                                     toBuffer:out destinationOffset:0 destinationBytesPerRow:target_w * to.bytes destinationBytesPerImage:target_w * target_h * to.bytes];
                        [blit endEncoding];
                        [commands commit];
                        [commands waitUntilCompleted];

                        // by hand: byte by byte, as the game addresses its memory
                        const uint8_t *got = static_cast<const uint8_t *>(out.contents);
                        int wrong = 0;
                        for (uint32_t y = 0; y < target_h; y++)
                            for (uint32_t x = 0; x < target_w; x++) {
                                const uint32_t gx = (x + 0.5f) / scale, gy = (y + 0.5f) / scale;
                                const float ix = x + 0.5f - gx * scale, iy = y + 0.5f - gy * scale;
                                for (uint32_t b = 0; b < to.bytes; b++) {
                                    const uint32_t address = start_byte + gx * to.bytes + b;
                                    const uint32_t sx = (address / from.bytes) * scale + ix, sy = (start_row + gy) * scale + iy;
                                    const uint8_t want = pixels[(sy * source_w + sx) * from.bytes + address % from.bytes];
                                    wrong += got[(y * target_w + x) * to.bytes + b] != want;
                                }
                            }
                        cases++;
                        if (commands.status != MTLCommandBufferStatusCompleted || wrong) {
                            bad++;
                            printf("WRONG: %lu -> %lu at %.1fx part %d: %d bytes\n", (unsigned long)from.real, (unsigned long)to.real, scale, part, wrong);
                        }
                    }
        printf("surface cast: %d cases, %d wrong\n", cases, bad);
        return bad || !cases;
    }
}
