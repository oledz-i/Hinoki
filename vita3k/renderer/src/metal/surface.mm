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

#include <gxm/functions.h>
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

ColorSurface *SurfaceCache::retrieve_color_for_framebuffer(const SceGxmColorSurface &color, uint64_t scene) {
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
    return result;
}

DepthSurface *SurfaceCache::retrieve_depth_for_framebuffer(Address address, uint32_t width, uint32_t height) {
    DepthSurface &surface = depths[address];
    surface.last_used_frame = frame_now;
    if (surface.texture && surface.width >= width && surface.height >= height)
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
    target.last_used_frame = frame_now;
    return &target;
}

id<MTLTexture> SurfaceCache::retrieve_color_as_texture(const SceGxmTexture &texture, SceGxmColorBaseFormat base_format,
    MetalContextImpl &ctx, uint64_t scene, id<MTLTexture> current_target) {
    const std::lock_guard lock(color_mutex);
    const Address address = texture.data_addr << 2;
    ColorSurface *found = find_containing(colors, address);
    if (!found)
        return nil;
    ColorSurface &surface = *found;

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
    if (bytes_requested == 0 || bytes_stored == 0 || bytes_requested != bytes_stored) {
        // a different texel size (reading an RGBA8 target as R32 and the like) needs a conversion
        // this renderer doesn't do yet: the texture is read from memory instead
        return nil;
    }

    // where the texture starts inside the surface
    const uint32_t delta = address - surface.address;
    uint32_t source_x = (delta % stride_bytes) / bytes_requested;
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
}

} // namespace renderer::metal
