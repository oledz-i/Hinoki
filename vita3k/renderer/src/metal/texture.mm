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

#include <config/state.h>
#include <gxm/functions.h>
#include <mem/state.h>
#include <renderer/functions.h>
#include <util/address_space.h>
#include <util/align.h>
#include <util/log.h>

#include <algorithm>
#include <cfloat>
#include <cstring>

#include <sys/sysctl.h>

namespace renderer::metal {

MetalTextureCache::MetalTextureCache(MetalState &state)
    : state(state)
    , impl(new MetalTextureCacheImpl()) {
    // as the Vulkan renderer: a share of the phone's memory for textures
    uint64_t ram = 0;
    size_t length = sizeof(ram);
    if (sysctlbyname("hw.memsize", &ram, &length, nullptr, 0) != 0 || ram == 0)
        ram = 6ull << 30;
    memory_budget = std::clamp<uint64_t>(ram <= (8ull << 30) ? ram / 8 : ram / 6, 512ull << 20, 1536ull << 20);
    if (!address_space::extended())
        memory_budget = 384ull << 20;
}

MetalTextureCache::~MetalTextureCache() {
    delete impl;
}

bool MetalTextureCache::init(bool hashless_texture_cache, const fs::path &texture_folder, std::string_view game_id) {
    constexpr size_t max_samplers = 512;
    TextureCache::init(hashless_texture_cache, texture_folder, game_id, max_samplers);
    backend = Backend::Metal;
    impl->samplers.assign(max_samplers, nil);

    id<MTLDevice> device = state.impl->device;
    // Apple GPUs sample ASTC, ETC2 and PVRTC 1; BCn on the newer ones only
    support_astc = true;
    support_etc = true;
    support_dxt = state.impl->supports_bc;
    const char *pvrtc_env = getenv("V3K_NATIVE_PVRTC");
    support_pvrt = !(pvrtc_env && pvrtc_env[0] == '0');
    // (32-bit depth is filtered by the newest Apple GPUs only)
    support_depth_linear_filtering = false;
    if (@available(iOS 14.0, macOS 11.0, *))
        support_depth_linear_filtering = device.supports32BitFloatFiltering;
    support_e5rgb9 = true;
    support_a2rgb10 = true;
    support_x8d24 = false;
    (void)device;
    return true;
}

void MetalTextureCache::cleanup() {
    for (auto &entry : impl->textures)
        entry = TextureEntry{};
    for (auto &sampler : impl->samplers)
        sampler = nil;
    impl->current = nullptr;
}

uint64_t MetalTextureCache::texture_memory(size_t index) const {
    const TextureEntry &entry = impl->textures[index];
    return entry.texture ? entry.memory : 0;
}

void MetalTextureCache::release_texture(size_t index) {
    TextureEntry &entry = impl->textures[index];
    // the command buffers that still sample it keep it alive
    entry.texture = nil;
    entry.memory = 0;
}

void MetalTextureCache::select(size_t index, const SceGxmTexture &texture) {
    impl->current = &impl->textures[index];
    // a texture uploaded again gets a new Metal texture (see upload_texture_impl)
    impl->current->fresh = false;
}

static vk::Format linear_to_srgb(vk::Format format) {
    switch (format) {
    case vk::Format::eR8Unorm: return vk::Format::eR8Srgb;
    case vk::Format::eR8G8Unorm: return vk::Format::eR8G8Srgb;
    case vk::Format::eR8G8B8A8Unorm: return vk::Format::eR8G8B8A8Srgb;
    case vk::Format::eBc1RgbaUnormBlock: return vk::Format::eBc1RgbaSrgbBlock;
    case vk::Format::eBc2UnormBlock: return vk::Format::eBc2SrgbBlock;
    case vk::Format::eBc3UnormBlock: return vk::Format::eBc3SrgbBlock;
    case vk::Format::eBc7UnormBlock: return vk::Format::eBc7SrgbBlock;
    case vk::Format::eEtc2R8G8B8UnormBlock: return vk::Format::eEtc2R8G8B8SrgbBlock;
    default: return format;
    }
}

static vk::Format bcn_to_rgba8(vk::Format format) {
    switch (format) {
    case vk::Format::eBc4UnormBlock: return vk::Format::eR8Unorm;
    case vk::Format::eBc4SnormBlock: return vk::Format::eR8Snorm;
    case vk::Format::eBc5UnormBlock: return vk::Format::eR8G8Unorm;
    case vk::Format::eBc5SnormBlock: return vk::Format::eR8G8Snorm;
    default: return vk::Format::eR8G8B8A8Unorm;
    }
}

static id<MTLTexture> make_texture(id<MTLDevice> device, MTLPixelFormat format, uint32_t width, uint32_t height, uint16_t mips, bool cube,
    MTLTextureSwizzleChannels swizzle) {
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor new];
    descriptor.textureType = cube ? MTLTextureTypeCube : MTLTextureType2D;
    descriptor.pixelFormat = format;
    descriptor.width = std::max(1u, width);
    descriptor.height = std::max(1u, height);
    descriptor.mipmapLevelCount = std::max<uint16_t>(1, mips);
    descriptor.usage = MTLTextureUsageShaderRead;
    // written from the CPU (replaceRegion), Apple GPUs share memory with it
    descriptor.storageMode = MTLStorageModeShared;
    descriptor.swizzle = swizzle;
    return [device newTextureWithDescriptor:descriptor];
}

void MetalTextureCache::configure_texture(const SceGxmTexture &gxm_texture) {
    TextureEntry &entry = *impl->current;
    const SceGxmTextureFormat format = gxm::get_format(gxm_texture);
    const SceGxmTextureBaseFormat base_format = gxm::get_base_format(format);
    const vk::ComponentMapping swizzle = vulkan::texture::translate_swizzle(format);
    const bool is_cube = gxm_texture.texture_type() == SCE_GXM_TEXTURE_CUBE || gxm_texture.texture_type() == SCE_GXM_TEXTURE_CUBE_ARBITRARY;

    const uint32_t width = gxm::get_width(gxm_texture);
    const uint32_t height = gxm::get_height(gxm_texture);
    uint16_t mip_count = renderer::texture::get_upload_mip(gxm_texture.true_mip_count(), width, height);

    vk::Format vk_format = vulkan::texture::translate_format(base_format);
    if (gxm::is_bcn_format(base_format) && !support_dxt)
        vk_format = bcn_to_rgba8(vk_format);
    if (gxm::is_etc_format(base_format) && !support_etc)
        vk_format = vk::Format::eR8G8B8A8Unorm;
    if (native_pvrt(gxm_texture)) {
        const bool two_bpp = base_format == SCE_GXM_TEXTURE_BASE_FORMAT_PVRT2BPP;
        if (gxm_texture.gamma_mode)
            vk_format = two_bpp ? vk::Format::ePvrtc12BppSrgbBlockIMG : vk::Format::ePvrtc14BppSrgbBlockIMG;
        else
            vk_format = two_bpp ? vk::Format::ePvrtc12BppUnormBlockIMG : vk::Format::ePvrtc14BppUnormBlockIMG;
    } else if (gxm_texture.gamma_mode) {
        vk_format = linear_to_srgb(vk_format);
    }

    MTLPixelFormat pixel_format = to_pixel_format(vk_format);
    if (pixel_format == MTLPixelFormatInvalid) {
        LOG_ERROR("Metal: no pixel format for texture format {} ({})", vk::to_string(vk_format), log_hex(static_cast<uint32_t>(base_format)));
        pixel_format = MTLPixelFormatRGBA8Unorm;
    }
    if (is_compressed(pixel_format)) {
        // compressed levels smaller than a block are not uploaded by the generic code: no more levels than it uploads
        mip_count = std::max<uint16_t>(1, mip_count);
    }

    entry.format = pixel_format;
    entry.mip_count = mip_count;
    entry.is_cube = is_cube;
    entry.width = width;
    entry.height = height;
    entry.swizzle = to_swizzle(swizzle);
    entry.texture = make_texture(state.impl->device, pixel_format, width, height, mip_count, is_cube, entry.swizzle);
    entry.fresh = true;

    const uint32_t texel_bytes = bytes_per_texel(pixel_format);
    uint64_t memory = texel_bytes ? static_cast<uint64_t>(width) * height * texel_bytes : static_cast<uint64_t>(width) * height;
    if (mip_count > 1)
        memory += memory / 2;
    if (is_cube)
        memory *= 6;
    entry.memory = static_cast<uint32_t>(std::min<uint64_t>(memory, UINT32_MAX));

    if (!entry.texture)
        LOG_ERROR("Metal: could not make a {}x{} texture ({} levels)", width, height, mip_count);
}

void MetalTextureCache::upload_texture_impl(SceGxmTextureBaseFormat base_format, uint32_t width, uint32_t height,
    uint32_t mip_index, const void *pixels, int face, uint32_t pixels_per_stride) {
    TextureEntry &entry = *impl->current;
    if (!entry.texture)
        return;

    if (!entry.fresh) {
        // The game changed the texture: earlier command buffers may still sample the old one, so the
        // new contents go into a new texture (the old one lives on while they need it)
        entry.texture = make_texture(state.impl->device, entry.format, entry.width, entry.height, entry.mip_count, entry.is_cube, entry.swizzle);
        entry.fresh = true;
        if (!entry.texture)
            return;
    }

    if (mip_index >= entry.texture.mipmapLevelCount)
        return;

    if (face > 0)
        face--;
    if (pixels_per_stride == 0)
        pixels_per_stride = width;

    const uint32_t level_width = std::max<uint32_t>(1, static_cast<uint32_t>(entry.texture.width) >> mip_index);
    const uint32_t level_height = std::max<uint32_t>(1, static_cast<uint32_t>(entry.texture.height) >> mip_index);
    width = std::min(width, level_width);
    height = std::min(height, level_height);

    const void *data = pixels;
    if (base_format == SCE_GXM_TEXTURE_BASE_FORMAT_U8U8U8 || base_format == SCE_GXM_TEXTURE_BASE_FORMAT_S8S8S8) {
        // Metal has no 3-byte formats: add an alpha channel
        std::vector<uint8_t> &out = impl->scratch;
        out.resize(static_cast<size_t>(pixels_per_stride) * height * 4);
        const uint8_t *src = static_cast<const uint8_t *>(pixels);
        uint8_t *dst = out.data();
        for (size_t i = 0; i < static_cast<size_t>(pixels_per_stride) * height; i++) {
            dst[0] = src[0];
            dst[1] = src[1];
            dst[2] = src[2];
            dst[3] = 255;
            src += 3;
            dst += 4;
        }
        data = out.data();
        base_format = base_format == SCE_GXM_TEXTURE_BASE_FORMAT_U8U8U8 ? SCE_GXM_TEXTURE_BASE_FORMAT_U8U8U8U8 : SCE_GXM_TEXTURE_BASE_FORMAT_S8S8S8S8;
    }

    const MTLRegion region = MTLRegionMake2D(0, 0, width, height);
    if (is_pvrtc(entry.format)) {
        // PVRTC: every level is at least 2x2 blocks for the GPU (16x8 texels at 2 bpp, 8x8 at 4 bpp)
        // while the game's smallest levels can be shorter: what the game has is repeated to fill it
        const bool two_bpp = base_format == SCE_GXM_TEXTURE_BASE_FORMAT_PVRT2BPP;
        const uint32_t block_w = two_bpp ? 8 : 4;
        const size_t gpu_size = (std::max(width, block_w * 2) / block_w) * (std::max(height, 8u) / 4) * 8;
        const size_t guest_size = (align(width, block_w) / block_w) * (align(height, 4u) / 4) * 8;
        std::vector<uint8_t> &out = impl->scratch;
        out.resize(gpu_size);
        const size_t copied = std::min(gpu_size, guest_size);
        memcpy(out.data(), data, copied);
        for (size_t filled = copied; filled < gpu_size && copied > 0;) {
            const size_t chunk = std::min(copied, gpu_size - filled);
            memcpy(out.data() + filled, out.data(), chunk);
            filled += chunk;
        }
        [entry.texture replaceRegion:MTLRegionMake2D(0, 0, level_width, level_height) mipmapLevel:mip_index slice:face withBytes:out.data() bytesPerRow:0 bytesPerImage:0];
        return;
    }

    NSUInteger bytes_per_row;
    if (gxm::is_bcn_format(base_format) || gxm::is_etc_format(base_format) || renderer::texture::is_astc_format(base_format)) {
        // one row of blocks
        const uint32_t block_height = gxm::get_block_size(base_format).second;
        bytes_per_row = renderer::texture::get_compressed_size(base_format, pixels_per_stride, block_height);
        if (is_compressed(entry.format)) {
            // whole blocks
            const auto [block_w, block_h] = gxm::get_block_size(base_format);
            const uint32_t region_w = std::min<uint32_t>(level_width, align(width, block_w));
            const uint32_t region_h = std::min<uint32_t>(level_height, align(height, block_h));
            [entry.texture replaceRegion:MTLRegionMake2D(0, 0, region_w, region_h) mipmapLevel:mip_index slice:face withBytes:data bytesPerRow:bytes_per_row bytesPerImage:0];
            return;
        }
    } else {
        const uint32_t bpp = gxm::bits_per_pixel(base_format);
        bytes_per_row = static_cast<NSUInteger>(pixels_per_stride) * ((bpp + 7) / 8);
    }
    [entry.texture replaceRegion:region mipmapLevel:mip_index slice:face withBytes:data bytesPerRow:bytes_per_row bytesPerImage:0];
}

void MetalTextureCache::upload_done() {
}

void MetalTextureCache::configure_sampler(size_t index, const SceGxmTexture &texture, bool no_linear, bool has_mipmaps) {
    const bool is_linear_strided = texture.texture_type() == SCE_GXM_TEXTURE_LINEAR_STRIDED;
    SceGxmTextureFilter mag_filter = static_cast<SceGxmTextureFilter>(texture.mag_filter);
    SceGxmTextureFilter min_filter = is_linear_strided ? mag_filter : static_cast<SceGxmTextureFilter>(texture.min_filter);
    if (no_linear) {
        min_filter = SCE_GXM_TEXTURE_FILTER_POINT;
        mag_filter = SCE_GXM_TEXTURE_FILTER_POINT;
    }

    const auto filter = [](SceGxmTextureFilter gxm_filter) {
        return vulkan::texture::translate_filter(gxm_filter) == vk::Filter::eNearest ? MTLSamplerMinMagFilterNearest : MTLSamplerMinMagFilterLinear;
    };

    MTLSamplerDescriptor *descriptor = [MTLSamplerDescriptor new];
    descriptor.magFilter = filter(mag_filter);
    descriptor.minFilter = filter(min_filter);
    // Strided textures use the mip and LOD bits to encode their row pitch.
    const bool mipmapped = has_mipmaps && !is_linear_strided;
    descriptor.mipFilter = !mipmapped ? MTLSamplerMipFilterNotMipmapped : texture.mip_filter ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest;
    descriptor.sAddressMode = to_address_mode(vulkan::texture::translate_address_mode(static_cast<SceGxmTextureAddrMode>(texture.uaddr_mode)));
    descriptor.tAddressMode = to_address_mode(vulkan::texture::translate_address_mode(static_cast<SceGxmTextureAddrMode>(texture.vaddr_mode)));
    descriptor.rAddressMode = MTLSamplerAddressModeRepeat;
    descriptor.lodMinClamp = mipmapped ? static_cast<float>(texture.true_lod_min()) : 0.f;
    descriptor.lodMaxClamp = mipmapped ? FLT_MAX : 0.f;
    const bool both_nearest = descriptor.magFilter == MTLSamplerMinMagFilterNearest && descriptor.minFilter == MTLSamplerMinMagFilterNearest;
    descriptor.maxAnisotropy = mipmapped && !both_nearest ? std::clamp<int>(anisotropic_filtering, 1, 16) : 1;
    descriptor.normalizedCoordinates = YES;

    impl->samplers[index] = [state.impl->device newSamplerStateWithDescriptor:descriptor];
}

void MetalTextureCache::import_configure_impl(SceGxmTextureBaseFormat base_format, uint32_t width, uint32_t height, bool is_srgb,
    uint16_t nb_components, uint16_t mipcount, bool swap_rb) {
    TextureEntry &entry = *impl->current;
    const bool is_cube = current_info->texture.texture_type() == SCE_GXM_TEXTURE_CUBE || current_info->texture.texture_type() == SCE_GXM_TEXTURE_CUBE_ARBITRARY;

    vk::Format vk_format = vulkan::texture::translate_format(base_format);
    if (is_srgb)
        vk_format = linear_to_srgb(vk_format);
    MTLPixelFormat pixel_format = to_pixel_format(vk_format);
    if (pixel_format == MTLPixelFormatInvalid)
        pixel_format = MTLPixelFormatRGBA8Unorm;

    vk::ComponentMapping swizzle{ vk::ComponentSwizzle::eR, vk::ComponentSwizzle::eG, vk::ComponentSwizzle::eB, vk::ComponentSwizzle::eA };
    if (nb_components == 3)
        swizzle.a = vk::ComponentSwizzle::eOne;
    else if (nb_components <= 2)
        swizzle = vulkan::texture::translate_swizzle(gxm::get_format(current_info->texture));
    if (base_format == SCE_GXM_TEXTURE_BASE_FORMAT_U5U6U5)
        swap_rb = !swap_rb;
    if (base_format == SCE_GXM_TEXTURE_BASE_FORMAT_U4U4U4U4) {
        std::swap(swizzle.r, swizzle.a);
        std::swap(swizzle.g, swizzle.b);
    }
    if (swap_rb)
        std::swap(swizzle.r, swizzle.b);

    entry.format = pixel_format;
    entry.mip_count = std::max<uint16_t>(1, mipcount);
    entry.is_cube = is_cube;
    entry.width = width;
    entry.height = height;
    entry.swizzle = to_swizzle(swizzle);
    entry.texture = make_texture(state.impl->device, pixel_format, width, height, entry.mip_count, is_cube, entry.swizzle);
    entry.fresh = true;
    const uint32_t texel_bytes = std::max(1u, bytes_per_texel(pixel_format));
    entry.memory = width * height * texel_bytes * (is_cube ? 6 : 1);
}

// ---------------------------------------------------------------- binding

static void sync_texture_impl(MetalContext &context, MemState &mem, std::size_t index, SceGxmTexture texture, const Config &config) {
    MetalContextImpl &ctx = *context.impl;
    MetalStateImpl &impl = ctx.impl();
    MetalTextureCache &cache = context.state.texture_cache;

    const bool is_vertex = index >= SCE_GXM_MAX_TEXTURE_UNITS;
    const size_t unit = is_vertex ? index - SCE_GXM_MAX_TEXTURE_UNITS : index;
    if (unit >= 16)
        return;

    const SceGxmTextureFormat format = gxm::get_format(texture);
    const SceGxmTextureBaseFormat base_format = gxm::get_base_format(format);
    if (gxm::is_paletted_format(base_format) && texture.palette_addr == 0) {
        LOG_WARN_ONCE("Ignoring null palette texture");
        return;
    }

    if (is_vertex)
        context.shader_hints.vertex_textures[unit] = format;
    else
        context.shader_hints.fragment_textures[unit] = format;

    id<MTLTexture> view = nil;
    id<MTLSamplerState> sampler = nil;

    // a render target the game samples: taken from the GPU (cube textures never are, see the Vulkan renderer)
    const bool is_cube = texture.texture_type() == SCE_GXM_TEXTURE_CUBE || texture.texture_type() == SCE_GXM_TEXTURE_CUBE_ARBITRARY;
    SceGxmColorBaseFormat color_format;
    if (!is_cube && renderer::texture::convert_base_texture_format_to_base_color_format(base_format, color_format)) {
        view = impl.surfaces.retrieve_color_as_texture(texture, color_format, ctx, impl.scene, ctx.color_texture);
    }
    bool is_depth = false;
    if (!view && !is_cube) {
        view = impl.surfaces.retrieve_depth_as_texture(texture, ctx, impl.scene);
        is_depth = view != nil;
    }

    if (view) {
        cache.cache_and_bind_sampler(texture, is_depth, false);
    } else {
        cache.cache_and_bind_texture(texture, mem);
        if (cache.impl->current)
            view = cache.impl->current->texture;
    }
    sampler = cache.impl->samplers[cache.last_bound_sampler_index];

    if (is_vertex) {
        ctx.vertex_textures[unit] = view;
        ctx.vertex_samplers[unit] = sampler;
    } else {
        ctx.fragment_textures[unit] = view;
        ctx.fragment_samplers[unit] = sampler;
    }
}

void sync_texture(MetalContext &context, MemState &mem, std::size_t index, SceGxmTexture texture, const Config &config) {
    // the render thread has no autorelease pool of its own: one per call, or Metal's objects pile up
    @autoreleasepool {
        sync_texture_impl(context, mem, index, texture, config);
    }
}

} // namespace renderer::metal
