// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License along
// with this program; if not, write to the Free Software Foundation, Inc.,
// 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.

#include "metal_impl.h"
#include "surface_cast.h"

#include <gxm/functions.h>
#include <mem/functions.h>
#include <renderer/functions.h>
#include <util/align.h>
#include <util/log.h>

#include <algorithm>
#include <bit>

namespace renderer::metal {

// at most this many color surfaces are kept (the least recently used one goes)
static constexpr size_t MAX_COLOR_SURFACES = 96;
static constexpr size_t MAX_DEPTH_SURFACES = 48;

static uint64_t frame_now = 0;

static MTLPixelFormat surface_pixel_format(SceGxmColorBaseFormat base_format, bool gamma, bool native_rgba4) {
    const vk::Format vk_format = vulkan::color::translate_surface_format(base_format, native_rgba4, false);
    MTLPixelFormat format = to_pixel_format(vk_format);
    if (format == MTLPixelFormatInvalid) {
        LOG_ERROR_ONCE("Metal: no render target format for color format {}", log_hex(static_cast<uint32_t>(base_format)));
        format = MTLPixelFormatRGBA8Unorm;
    }
    if (gamma) {
        const MTLPixelFormat srgb = to_srgb(format);
        if (srgb == format)
            LOG_WARN_ONCE("Metal: gamma correction asked with a format that has none");
        format = srgb;
    }
    return format;
}

static SurfaceTiling tiling_of(SceGxmColorSurfaceType type) {
    if (type == SCE_GXM_COLOR_SURFACE_LINEAR)
        return SurfaceTiling::Linear;
    if (type == SCE_GXM_COLOR_SURFACE_SWIZZLED)
        return SurfaceTiling::Swizzled;
    return SurfaceTiling::Tiled;
}

static uint64_t swizzle_key(const vk::ComponentMapping &mapping) {
    return static_cast<uint64_t>(mapping.r) | (static_cast<uint64_t>(mapping.g) << 8) | (static_cast<uint64_t>(mapping.b) << 16) | (static_cast<uint64_t>(mapping.a) << 24);
}

bool &writing_surface_back() {
    static thread_local bool writing = false;
    return writing;
}

// Notices when the game writes into the memory of a render target (as the Vulkan renderer does). A game
// that loads an ordinary texture where a render target used to be got the old picture instead.
static void watch_surface(MemState &mem, ColorSurface &surface) {
    const Address begin = surface.address;
    const Address end = begin + surface.total_bytes;
    const Address first_page = align(begin, KiB(4));
    const Address last_page = align_down(end, KiB(4));
    // (small ones share their page with too much else)
    if (first_page >= last_page)
        return;
    std::shared_ptr<ColorSurface::Watch> watch = surface.watch;
    add_protect(mem, first_page, last_page - first_page, MemPerm::ReadOnly, [watch, begin, end](Address address, bool write) {
        if (write && address >= begin && address < end && !writing_surface_back())
            watch->dirty.store(true, std::memory_order_release);
        watch->unprotected.store(true, std::memory_order_release);
        return true;
    });
}

id<MTLTexture> SurfaceCache::view_of(ColorSurface &surface, MTLPixelFormat format, const vk::ComponentMapping &swizzle) {
    const std::lock_guard lock(view_mutex);
    if (format == surface.pixel_format && is_identity(swizzle))
        return surface.texture;
    if (bytes_per_texel(format) != bytes_per_texel(surface.pixel_format)) {
        LOG_WARN_ONCE("Metal: a render target sampled with another texel size is not supported yet");
        return nil;
    }
    const uint64_t key = (static_cast<uint64_t>(format) << 32) | swizzle_key(swizzle);
    auto found = surface.views.find(key);
    if (found != surface.views.end())
        return found->second;
    id<MTLTexture> view = [surface.texture newTextureViewWithPixelFormat:format
                                                            textureType:MTLTextureType2D
                                                                 levels:NSMakeRange(0, 1)
                                                                 slices:NSMakeRange(0, 1)
                                                                swizzle:to_swizzle(swizzle)];
    surface.views[key] = view;
    return view;
}

// the surface whose memory holds this address (the closest one starting at or below it)
static ColorSurface *find_containing(std::map<Address, std::unique_ptr<ColorSurface>> &colors, Address address) {
    auto it = colors.upper_bound(address);
    if (it == colors.begin())
        return nullptr;
    --it;
    ColorSurface &surface = *it->second;
    if (it->first + surface.total_bytes <= address)
        return nullptr;
    return &surface;
}

ColorSurface *SurfaceCache::retrieve_color_for_framebuffer(MemState &mem, const SceGxmColorSurface &color, uint64_t scene) {
    const std::lock_guard lock(color_mutex);
    const Address address = color.data.address();
    const float res = impl->state.res_multiplier;
    const uint32_t original_width = color.width;
    const uint32_t original_height = color.height;
    const uint32_t width = std::max(1u, static_cast<uint32_t>(original_width * res));
    const uint32_t height = std::max(1u, static_cast<uint32_t>(original_height * res));

    if (width > 16384 || height > 16384)
        return nullptr;
    const SceGxmColorBaseFormat base_format = gxm::get_base_format(color.colorFormat);
    const MTLPixelFormat pixel_format = surface_pixel_format(base_format, color.gamma != 0, impl->native_rgba4);
    const SurfaceTiling tiling = tiling_of(color.surfaceType);
    const uint32_t stride_bytes = color.strideInPixels * gxm::bits_per_pixel(base_format) / 8;
    const uint32_t total_bytes = stride_bytes * original_height;

    if (ColorSurface *found = find_containing(colors, address)) {
        ColorSurface &surface = *found;
        // see the Vulkan renderer's retrieve_color_surface_for_framebuffer
        const bool in_range = address + total_bytes <= surface.address + surface.total_bytes + 4;
        const bool probably_freed = surface.address != address && in_range;
        const bool extent_changed = surface.height < height || stride_bytes != surface.stride_bytes || tiling != surface.tiling;
        const bool stat_changed = surface.address == address
            && (extent_changed || surface.width < width || base_format != surface.format || to_linear(pixel_format) != to_linear(surface.pixel_format));
        if (probably_freed || stat_changed || !in_range) {
            colors.erase(surface.address);
        } else {
            surface.last_used_frame = frame_now;
            surface.written_scene = scene;
            // A reused address can have a new channel ordering.
            surface.swizzle = vulkan::color::translate_swizzle(color.colorFormat);
            // drawn into again: what the GPU has counts from here on
            const bool open = surface.watch->unprotected.exchange(false, std::memory_order_acq_rel);
            surface.watch->dirty.store(false, std::memory_order_release);
            if (open)
                watch_surface(mem, surface);
            return &surface;
        }
    }

    if (colors.size() >= MAX_COLOR_SURFACES) {
        auto oldest = colors.begin();
        for (auto it = colors.begin(); it != colors.end(); ++it) {
            if (it->second->last_used_frame < oldest->second->last_used_frame)
                oldest = it;
        }
        colors.erase(oldest);
    }

    auto created = std::make_unique<ColorSurface>();
    ColorSurface &surface = *created;
    surface.address = address;
    surface.total_bytes = total_bytes;
    surface.stride_bytes = stride_bytes;
    surface.width = static_cast<uint16_t>(width);
    surface.height = static_cast<uint16_t>(height);
    surface.original_width = static_cast<uint16_t>(original_width);
    surface.original_height = static_cast<uint16_t>(original_height);
    surface.format = base_format;
    surface.tiling = tiling;
    surface.swizzle = vulkan::color::translate_swizzle(color.colorFormat);
    surface.pixel_format = pixel_format;
    surface.needs_clear = true;
    surface.last_used_frame = frame_now;
    surface.written_scene = scene;

    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pixel_format width:width height:height mipmapped:NO];
    descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    descriptor.storageMode = MTLStorageModePrivate;
    surface.texture = [impl->device newTextureWithDescriptor:descriptor];
    if (!surface.texture) {
        LOG_ERROR("Metal: could not make a {}x{} render target", width, height);
        return nullptr;
    }
    surface.texture.label = [NSString stringWithFormat:@"Surface 0x%X", address];

    ColorSurface *result = created.get();
    colors[address] = std::move(created);
    watch_surface(mem, *result);
    return result;
}

DepthSurface *SurfaceCache::retrieve_depth_for_framebuffer(const SceGxmDepthStencilSurface &ds, uint32_t width, uint32_t height,
    uint32_t samples_per_texel_x, uint32_t samples_per_texel_y) {
    const Address address = ds.depth_data ? ds.depth_data.address() : ds.stencil_data.address();
    const SurfaceTiling tiling = ds.get_type() == SCE_GXM_DEPTH_STENCIL_SURFACE_LINEAR ? SurfaceTiling::Linear : SurfaceTiling::Tiled;
    const uint32_t stride = ds.get_stride();
    DepthSurface &surface = depths[address];
    surface.last_used_frame = frame_now;
    if (surface.texture && surface.width >= width && surface.height >= height && surface.stride_samples == stride && surface.tiling == tiling)
        return &surface;

    if (depths.size() > MAX_DEPTH_SURFACES) {
        auto oldest = depths.end();
        for (auto it = depths.begin(); it != depths.end(); ++it) {
            if (it->first == address)
                continue;
            if (oldest == depths.end() || it->second.last_used_frame < oldest->second.last_used_frame)
                oldest = it;
        }
        if (oldest != depths.end())
            depths.erase(oldest);
    }

    DepthSurface &target = depths[address];
    if (width > 16384 || height > 16384) {
        target = {};
        return &target;
    }
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8
                                                                                         width:std::max(1u, width)
                                                                                        height:std::max(1u, height)
                                                                                     mipmapped:NO];
    descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    descriptor.storageMode = MTLStorageModePrivate;
    target.texture = [impl->device newTextureWithDescriptor:descriptor];
    target.width = width;
    target.height = height;
    target.initialized = false;
    target.copies.clear();
    const float res = impl->state.res_multiplier;
    target.memory_width = static_cast<uint32_t>(width / res) * samples_per_texel_x;
    target.memory_height = static_cast<uint32_t>(height / res) * samples_per_texel_y;
    target.samples_per_texel_x = samples_per_texel_x;
    target.samples_per_texel_y = samples_per_texel_y;
    target.stride_samples = stride;
    target.tiling = tiling;
    target.has_depth = static_cast<bool>(ds.depth_data);
    const uint32_t bytes_per_sample = ds.get_format() == SCE_GXM_DEPTH_STENCIL_FORMAT_S8 ? 1 : ds.get_format() == SCE_GXM_DEPTH_STENCIL_FORMAT_D16 ? 2 : 4;
    target.total_bytes = bytes_per_sample * stride * (tiling == SurfaceTiling::Tiled ? align(target.memory_height, 32u) : target.memory_height);
    target.last_used_frame = frame_now;
    return &target;
}

// Shadow maps and other depth buffers the game samples (the Vulkan renderer's retrieve_depth_stencil_as_texture).
// Read from memory instead they were empty: nothing writes a depth buffer back there.
id<MTLTexture> SurfaceCache::retrieve_depth_as_texture(const SceGxmTexture &texture, MetalContextImpl &ctx, uint64_t scene) {
    const SceGxmTextureBaseFormat base_format = gxm::get_base_format(gxm::get_format(texture));
    uint32_t bytes_per_sample = 4;
    switch (base_format) {
    case SCE_GXM_TEXTURE_BASE_FORMAT_U16:
        bytes_per_sample = 2;
        break;
    case SCE_GXM_TEXTURE_BASE_FORMAT_X8U24:
    case SCE_GXM_TEXTURE_BASE_FORMAT_F32:
    case SCE_GXM_TEXTURE_BASE_FORMAT_F32M:
        break;
    default:
        return nil;
    }

    const uint32_t memory_width = gxm::get_width(texture);
    const uint32_t memory_height = gxm::get_height(texture);
    SurfaceTiling tiling;
    uint32_t stride_samples;
    switch (texture.texture_type()) {
    case SCE_GXM_TEXTURE_LINEAR:
        tiling = SurfaceTiling::Linear;
        stride_samples = align(memory_width, 8);
        break;
    case SCE_GXM_TEXTURE_LINEAR_STRIDED:
        tiling = SurfaceTiling::Linear;
        stride_samples = gxm::get_stride_in_bytes(texture) / bytes_per_sample;
        break;
    case SCE_GXM_TEXTURE_TILED:
        tiling = SurfaceTiling::Tiled;
        stride_samples = align(memory_width, 32);
        break;
    default:
        // a depth buffer is never swizzled
        return nil;
    }
    if (!memory_width || !memory_height || stride_samples % 32 != 0)
        return nil;

    const Address address = texture.data_addr << 2;
    auto found = depths.upper_bound(address);
    if (found == depths.begin())
        return nil;
    --found;
    DepthSurface &surface = found->second;
    if (!surface.texture || !surface.initialized || !surface.has_depth || surface.tiling != tiling || surface.stride_samples != stride_samples)
        return nil;
    if (address + bytes_per_sample * stride_samples * memory_height > found->first + surface.total_bytes)
        return nil;
    surface.last_used_frame = frame_now;

    const float res = impl->state.res_multiplier;
    const uint32_t delta = (address - found->first) / bytes_per_sample;
    const uint32_t x = static_cast<uint32_t>((delta % stride_samples) * res) / surface.samples_per_texel_x;
    const uint32_t y = static_cast<uint32_t>((delta / stride_samples) * res) / surface.samples_per_texel_y;
    const uint32_t width = std::max(1u, static_cast<uint32_t>(memory_width * res) / surface.samples_per_texel_x);
    const uint32_t height = std::max(1u, static_cast<uint32_t>(memory_height * res) / surface.samples_per_texel_y);

    if (surface.texture != ctx.depth_texture && delta == 0 && memory_width == surface.memory_width && memory_height == surface.memory_height)
        return surface.texture;
    if (x >= surface.width || y >= surface.height || width > 16384 || height > 16384)
        return nil;

    // the depth buffer being drawn, or a part of it: a copy, once per scene
    DepthSurface::Copy *copy = nullptr;
    for (auto &existing : surface.copies) {
        if (existing.x == x && existing.y == y && existing.width == width && existing.height == height)
            copy = &existing;
    }
    if (!copy) {
        if (surface.copies.size() >= 4)
            surface.copies.erase(surface.copies.begin());
        MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8 width:width height:height mipmapped:NO];
        descriptor.usage = MTLTextureUsageShaderRead;
        descriptor.storageMode = MTLStorageModePrivate;
        DepthSurface::Copy created{ x, y, width, height, [impl->device newTextureWithDescriptor:descriptor], 0 };
        if (!created.texture)
            return nil;
        surface.copies.push_back(created);
        copy = &surface.copies.back();
    }
    if (copy->copied_scene != scene) {
        if (!ctx.copy_buffer) {
            ctx.copy_buffer = [impl->queue commandBuffer];
            ctx.copy_buffer.label = @"Render targets sampled";
        }
        id<MTLBlitCommandEncoder> blit = [ctx.copy_buffer blitCommandEncoder];
        if (!blit)
            return nil;
        [blit copyFromTexture:surface.texture
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:MTLOriginMake(x, y, 0)
                   sourceSize:MTLSizeMake(std::min(width, surface.width - x), std::min(height, surface.height - y), 1)
                    toTexture:copy->texture
             destinationSlice:0
             destinationLevel:0
            destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit endEncoding];
        copy->copied_scene = scene;
    }
    return copy->texture;
}

static MTLPixelFormat raw_format(uint32_t bytes) {
    switch (bytes) {
    case 1: return MTLPixelFormatR8Uint;
    case 2: return MTLPixelFormatR16Uint;
    case 4: return MTLPixelFormatR32Uint;
    case 8: return MTLPixelFormatRG32Uint;
    case 16: return MTLPixelFormatRGBA32Uint;
    default: return MTLPixelFormatInvalid;
    }
}

id<MTLTexture> SurfaceCache::cast_surface(ColorSurface &surface, ColorSurface::Cast wanted, uint32_t start_byte, uint32_t start_row,
    const vk::ComponentMapping &swizzle, MetalContextImpl &ctx, uint64_t scene) {
    const uint32_t source_bytes = bytes_per_texel(surface.pixel_format);
    const uint32_t target_bytes = bytes_per_texel(wanted.pixel_format);
    const MTLPixelFormat source_raw = raw_format(source_bytes), target_raw = raw_format(target_bytes);
    if (source_raw == MTLPixelFormatInvalid || target_raw == MTLPixelFormatInvalid || cast_failed)
        return nil;
    // (surfaces kept in a wider format than the game's hold other bytes than the game expects)
    if (source_bytes * 8 != gxm::bits_per_pixel(surface.format) || target_bytes * 8 != gxm::bits_per_pixel(wanted.format)) {
        LOG_INFO_ONCE("Metal: a render target kept as {} can't be read with another texel size", static_cast<int>(surface.pixel_format));
        return nil;
    }
    if (!cast_pipeline) {
        NSError *error = nil;
        id<MTLLibrary> library = [impl->device newLibraryWithSource:[NSString stringWithUTF8String:surface_cast_source] options:nil error:&error];
        id<MTLFunction> function = [library newFunctionWithName:@"cast_surface"];
        cast_pipeline = function ? [impl->device newComputePipelineStateWithFunction:function error:&error] : nil;
        if (!cast_pipeline) {
            LOG_ERROR("Metal: could not make the texel size conversion: {}", error ? error.localizedDescription.UTF8String : "no reason given");
            cast_failed = true;
            return nil;
        }
        LOG_INFO("Metal: the game reads a render target with another texel size ({} bytes drawn, {} sampled)", source_bytes, target_bytes);
    }

    ColorSurface::Cast *cast = nullptr;
    for (auto &existing : surface.casts) {
        if (existing.x == wanted.x && existing.y == wanted.y && existing.width == wanted.width && existing.height == wanted.height
            && existing.format == wanted.format && existing.pixel_format == wanted.pixel_format && existing.swizzle == wanted.swizzle) {
            cast = &existing;
            break;
        }
    }
    if (!cast) {
        if (surface.casts.size() >= 8)
            surface.casts.erase(surface.casts.begin());
        MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:wanted.pixel_format width:wanted.width height:wanted.height mipmapped:NO];
        descriptor.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
        descriptor.storageMode = MTLStorageModePrivate;
        wanted.texture = [impl->device newTextureWithDescriptor:descriptor];
        if (!wanted.texture)
            return nil;
        wanted.view = is_identity(swizzle) ? wanted.texture
                                           : [wanted.texture newTextureViewWithPixelFormat:wanted.pixel_format
                                                                               textureType:MTLTextureType2D
                                                                                    levels:NSMakeRange(0, 1)
                                                                                    slices:NSMakeRange(0, 1)
                                                                                   swizzle:to_swizzle(swizzle)];
        surface.casts.push_back(wanted);
        cast = &surface.casts.back();
    }
    if (cast->copied_scene == scene)
        return cast->view;

    id<MTLTexture> source = view_of(surface, source_raw, vk::ComponentMapping{});
    id<MTLTexture> target = [cast->texture newTextureViewWithPixelFormat:target_raw];
    if (!source || !target)
        return nil;
    if (!ctx.copy_buffer) {
        ctx.copy_buffer = [impl->queue commandBuffer];
        ctx.copy_buffer.label = @"Render targets sampled";
    }
    id<MTLComputeCommandEncoder> encoder = [ctx.copy_buffer computeCommandEncoder];
    if (!encoder)
        return nil;
    const SurfaceCast parameters{ source_bytes, target_bytes, start_byte, start_row, impl->state.res_multiplier, surface.width, surface.height };
    [encoder setComputePipelineState:cast_pipeline];
    [encoder setTexture:source atIndex:0];
    [encoder setTexture:target atIndex:1];
    [encoder setBytes:&parameters length:sizeof(parameters) atIndex:0];
    [encoder dispatchThreadgroups:MTLSizeMake((cast->width + 7) / 8, (cast->height + 7) / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [encoder endEncoding];
    cast->copied_scene = scene;
    return cast->view;
}

id<MTLTexture> SurfaceCache::retrieve_color_as_texture(const SceGxmTexture &texture, SceGxmColorBaseFormat base_format,
    MetalContextImpl &ctx, uint64_t scene, id<MTLTexture> current_target) {
    const std::lock_guard lock(color_mutex);
    const Address address = texture.data_addr << 2;
    ColorSurface *found = find_containing(colors, address);
    if (!found)
        return nil;
    ColorSurface &surface = *found;
    if (surface.watch->dirty.load(std::memory_order_acquire))
        // the game put something of its own there since it was drawn
        return nil;

    const float res = impl->state.res_multiplier;
    const uint32_t original_width = gxm::get_width(texture);
    const uint32_t original_height = gxm::get_height(texture);
    const uint32_t width = std::max(1u, static_cast<uint32_t>(original_width * res));
    const uint32_t height = std::max(1u, static_cast<uint32_t>(original_height * res));

    // layout of the texture in memory, as the Vulkan renderer works it out
    uint32_t stride_bytes;
    SurfaceTiling tiling = SurfaceTiling::Swizzled;
    if (texture.texture_type() == SCE_GXM_TEXTURE_LINEAR_STRIDED) {
        stride_bytes = gxm::get_stride_in_bytes(texture);
        tiling = SurfaceTiling::Linear;
    } else {
        uint32_t pixel_stride = original_width;
        switch (texture.texture_type()) {
        case SCE_GXM_TEXTURE_LINEAR:
            tiling = SurfaceTiling::Linear;
            pixel_stride = align(pixel_stride, 8);
            break;
        case SCE_GXM_TEXTURE_TILED:
            tiling = SurfaceTiling::Tiled;
            pixel_stride = align(pixel_stride, 32);
            break;
        case SCE_GXM_TEXTURE_SWIZZLED_ARBITRARY:
            pixel_stride = next_power_of_two(pixel_stride);
            break;
        default:
            break;
        }
        stride_bytes = pixel_stride * gxm::bits_per_pixel(base_format) / 8;
    }
    uint32_t total_bytes = stride_bytes * original_height;
    if (tiling == SurfaceTiling::Linear && original_height > 0)
        total_bytes = stride_bytes * (original_height - 1) + original_width * gxm::bits_per_pixel(base_format) / 8;

    if ((base_format == SCE_GXM_COLOR_BASE_FORMAT_U8U8U8 || surface.format == SCE_GXM_COLOR_BASE_FORMAT_U8U8U8
            || base_format == SCE_GXM_COLOR_BASE_FORMAT_U4U4U4U4 || surface.format == SCE_GXM_COLOR_BASE_FORMAT_U4U4U4U4)
        && base_format != surface.format)
        return nil;
    if (tiling != surface.tiling || stride_bytes != surface.stride_bytes)
        return nil;
    const bool in_range = address + total_bytes <= surface.address + surface.total_bytes + 4;
    if (surface.address != address && !in_range)
        return nil;

    const uint32_t bytes_requested = gxm::bits_per_pixel(base_format) / 8;
    const uint32_t bytes_stored = gxm::bits_per_pixel(surface.format) / 8;
    if (bytes_requested == 0 || bytes_stored == 0 || std::max(bytes_requested, bytes_stored) % std::min(bytes_requested, bytes_stored) != 0)
        return nil;

    // where the texture starts inside the surface (in the surface's pixels)
    const uint32_t delta = address - surface.address;
    uint32_t source_x = (delta % stride_bytes) / bytes_stored;
    uint32_t source_y = delta / stride_bytes;
    if (delta != 0 && tiling != SurfaceTiling::Linear) {
        const uint32_t pixel = delta / bytes_stored;
        const uint32_t row_pixels = stride_bytes / bytes_stored;
        if (tiling == SurfaceTiling::Tiled) {
            constexpr uint32_t TILE = 32;
            const uint32_t tile_row_pixels = row_pixels * TILE;
            const uint32_t in_row = pixel % tile_row_pixels;
            source_y = (pixel / tile_row_pixels) * TILE + (in_row % (TILE * TILE)) / TILE;
            source_x = (in_row / (TILE * TILE)) * TILE + (in_row % (TILE * TILE)) % TILE;
        } else {
            const uint32_t surface_width = std::max<uint32_t>(next_power_of_two(row_pixels), 1);
            const uint32_t surface_height = std::max<uint32_t>(next_power_of_two(static_cast<uint32_t>(surface.original_height)), 1);
            const uint32_t smaller = std::min(surface_width, surface_height);
            const uint32_t k = std::bit_width(smaller) - 1;
            source_x = renderer::texture::decode_morton2_x(pixel) & (smaller - 1);
            source_y = renderer::texture::decode_morton2_y(pixel) & (smaller - 1);
            const uint32_t upper = (pixel >> (2 * k)) << k;
            if (surface_width >= surface_height)
                source_x |= upper;
            else
                source_y |= upper;
        }
    }
    const uint32_t start_x = static_cast<uint32_t>(source_x * res);
    const uint32_t start_y = static_cast<uint32_t>(source_y * res);

    surface.last_used_frame = frame_now;

    if (bytes_requested != bytes_stored) {
        if (width > 16384 || height > 16384 || start_y >= surface.height)
            return nil;
        MTLPixelFormat target_format = surface_pixel_format(base_format, texture.gamma_mode != 0, impl->native_rgba4);
        // half floats taken apart are plain bits: never as signed ones (as the Vulkan renderer)
        if (surface.format == SCE_GXM_COLOR_BASE_FORMAT_F16 || surface.format == SCE_GXM_COLOR_BASE_FORMAT_F16F16 || surface.format == SCE_GXM_COLOR_BASE_FORMAT_F16F16F16F16) {
            switch (target_format) {
            case MTLPixelFormatR8Snorm: target_format = MTLPixelFormatR8Unorm; break;
            case MTLPixelFormatRG8Snorm: target_format = MTLPixelFormatRG8Unorm; break;
            case MTLPixelFormatRGBA8Snorm: target_format = MTLPixelFormatRGBA8Unorm; break;
            case MTLPixelFormatR16Snorm: target_format = MTLPixelFormatR16Unorm; break;
            case MTLPixelFormatRG16Snorm: target_format = MTLPixelFormatRG16Unorm; break;
            case MTLPixelFormatRGBA16Snorm: target_format = MTLPixelFormatRGBA16Unorm; break;
            default: break;
            }
        }
        // the surface's own channel order says nothing about pixels of another size
        const vk::ComponentMapping own = vulkan::texture::translate_swizzle(gxm::get_format(texture));
        ColorSurface::Cast wanted;
        // (a linear texture can start inside one of the surface's pixels)
        const uint32_t start_byte = tiling == SurfaceTiling::Linear ? delta % stride_bytes : source_x * bytes_stored;
        wanted.x = start_byte;
        wanted.y = source_y;
        wanted.width = width;
        wanted.height = height;
        wanted.format = base_format;
        wanted.pixel_format = target_format;
        wanted.swizzle = swizzle_key(own);
        return cast_surface(surface, wanted, start_byte, source_y, own, ctx, scene);
    }

    const MTLPixelFormat requested = surface_pixel_format(base_format, texture.gamma_mode != 0, impl->native_rgba4);
    const vk::ComponentMapping swizzle = color_to_texture_swizzle(surface.swizzle, vulkan::texture::translate_swizzle(gxm::get_format(texture)));

    const bool whole = start_x == 0 && start_y == 0 && surface.width == width && surface.height == height;
    if (whole && surface.texture != current_target)
        return view_of(surface, requested, swizzle);

    if (width > 16384 || height > 16384 || start_x >= surface.width || start_y >= surface.height)
        return nil;

    // a part of the surface, or the target being drawn: a copy of it
    const uint64_t key = (static_cast<uint64_t>(start_x) << 48) ^ (static_cast<uint64_t>(start_y) << 32) ^ (static_cast<uint64_t>(width) << 16) ^ height;
    ColorSurface::Copy *copy = nullptr;
    for (auto &existing : surface.copies) {
        if (existing.key == key && existing.x == start_x && existing.y == start_y && existing.width == width && existing.height == height) {
            copy = &existing;
            break;
        }
    }
    if (!copy) {
        if (surface.copies.size() >= 8)
            surface.copies.erase(surface.copies.begin());
        ColorSurface::Copy created{ start_x, start_y, width, height, surface.pixel_format, key, nil, 0 };
        MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:surface.pixel_format width:width height:height mipmapped:NO];
        descriptor.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
        descriptor.storageMode = MTLStorageModePrivate;
        created.texture = [impl->device newTextureWithDescriptor:descriptor];
        if (!created.texture)
            return nil;
        surface.copies.push_back(created);
        copy = &surface.copies.back();
    }

    if (copy->copied_scene != scene) {
        const uint32_t copy_w = std::min<uint32_t>(width, surface.width - start_x);
        const uint32_t copy_h = std::min<uint32_t>(height, surface.height - start_y);
        // Whole surfaces and ordinary guest textures need no GPU copy.
        if (!ctx.copy_buffer) {
            ctx.copy_buffer = [impl->queue commandBuffer];
            ctx.copy_buffer.label = @"Render targets sampled";
        }
        id<MTLBlitCommandEncoder> blit = [ctx.copy_buffer blitCommandEncoder];
        if (!blit)
            return nil;
        [blit copyFromTexture:surface.texture
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:MTLOriginMake(start_x, start_y, 0)
                   sourceSize:MTLSizeMake(copy_w, copy_h, 1)
                    toTexture:copy->texture
             destinationSlice:0
             destinationLevel:0
            destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit endEncoding];
        copy->copied_scene = scene;
    }

    if (requested == copy->format && is_identity(swizzle))
        return copy->texture;
    if (bytes_per_texel(requested) != bytes_per_texel(copy->format))
        return nil;
    // Keep the last view per subregion. Blits update its underlying texture.
    const uint64_t view_key = (static_cast<uint64_t>(requested) << 32) | swizzle_key(swizzle);
    if (copy->view && copy->view_key == view_key)
        return copy->view;
    copy->view_key = view_key;
    copy->view = [copy->texture newTextureViewWithPixelFormat:requested
                                            textureType:MTLTextureType2D
                                                 levels:NSMakeRange(0, 1)
                                                 slices:NSMakeRange(0, 1)
                                                swizzle:to_swizzle(swizzle)];
    return copy->view;
}

id<MTLTexture> SurfaceCache::retrieve_for_presentation(Address address, uint32_t pitch, uint32_t &width, uint32_t &height, uint32_t &offset_y) {
    if (!pitch || pitch > UINT32_MAX / 4)
        return nil;
    const std::lock_guard lock(color_mutex);
    ColorSurface *found = find_containing(colors, address);
    if (!found)
        return nil;
    ColorSurface &surface = *found;
    if (surface.stride_bytes != pitch * 4)
        return nil;
    const uint32_t delta = address - surface.address;
    if (delta % (pitch * 4) != 0)
        return nil;

    const uint32_t start_line = static_cast<uint32_t>((delta / (pitch * 4)) * impl->state.res_multiplier);
    if (start_line >= surface.height)
        return nil;
    height = std::min<uint32_t>(height, surface.height - start_line);
    width = std::min<uint32_t>(width, surface.width);
    offset_y = start_line;
    surface.last_used_frame = frame_now;

    // shown with its own swizzle and without gamma correction (as the Vulkan renderer does)
    const vk::ComponentMapping rgba{ vk::ComponentSwizzle::eR, vk::ComponentSwizzle::eG, vk::ComponentSwizzle::eB, vk::ComponentSwizzle::eA };
    return view_of(surface, to_linear(surface.pixel_format), color_to_texture_swizzle(surface.swizzle, rgba));
}

void SurfaceCache::new_frame(uint64_t frame) {
    const std::lock_guard lock(color_mutex);
    frame_now = frame;
}

void SurfaceCache::cleanup() {
    const std::lock_guard lock(color_mutex);
    colors.clear();
    depths.clear();
    cast_pipeline = nil;
    cast_failed = false;
}

} // namespace renderer::metal
