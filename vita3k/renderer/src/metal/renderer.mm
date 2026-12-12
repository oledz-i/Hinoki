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
#include <display/state.h>
#include <gxm/functions.h>
#include <mem/state.h>
#include <renderer/commands.h>
#include <renderer/frame_host.h>
#include <renderer/functions.h>
#include <shader/spirv_recompiler.h>
#include <util/log.h>

#include <xxh3.h>

#include <cstdlib>

namespace renderer::metal {

bool available() {
    return MTLCreateSystemDefaultDevice() != nil;
}

// ---------------------------------------------------------------- objects

MetalState::MetalState()
    : texture_cache(*this) {
    impl = new MetalStateImpl(*this);
    impl->surfaces.impl = impl;
    impl->pipelines.impl = impl;
}

MetalState::~MetalState() {
    delete impl;
    impl = nullptr;
}

MetalContext::MetalContext(MetalState &state, MemState &mem)
    : state(state)
    , mem(mem)
    , impl(new MetalContextImpl(state)) {
}

MetalContext::~MetalContext() {
    if (impl && impl->command_buffer)
        end_scene(*this);
    delete impl;
}

MetalRenderTarget::~MetalRenderTarget() {
    delete impl;
}

bool create(std::unique_ptr<renderer::State> &state, const Config &config) {
    return dynamic_cast<MetalState &>(*state).create(config);
}

bool create(MetalState &state, std::unique_ptr<Context> &context, MemState &mem) {
    context = std::make_unique<MetalContext>(state, mem);
    return true;
}

bool create(MetalState &state, std::unique_ptr<RenderTarget> &rt, const SceGxmRenderTargetParams &params, const FeatureState &features) {
    auto target = std::make_unique<MetalRenderTarget>();
    // a tiny render target scaled below 1x would come out 0 pixels wide: at least 1 pixel
    target->width = static_cast<uint16_t>(std::max(1u, static_cast<uint32_t>(params.width * state.res_multiplier)));
    target->height = static_cast<uint16_t>(std::max(1u, static_cast<uint32_t>(params.height * state.res_multiplier)));
    target->impl = new MetalRenderTargetImpl();
    target->impl->base_width = target->width;
    target->impl->base_height = target->height;
    rt = std::move(target);
    return true;
}

void destroy(MetalState &state, std::unique_ptr<RenderTarget> &rt) {
    // the command buffers that still use its textures keep them alive
}

bool create(std::unique_ptr<VertexProgram> &vp, MetalState &state, const SceGxmProgram &program) {
    vp = std::make_unique<VertexProgram>();
    return true;
}

bool create(std::unique_ptr<FragmentProgram> &fp, MetalState &state, const SceGxmProgram &program, const SceGxmBlendInfo *blend) {
    auto result = std::make_unique<MetalFragmentProgram>();
    MetalFragmentProgram &metal = *result;

    // as the Vulkan renderer translates it (programs using native color can't use blending)
    if (blend != nullptr && !program.is_native_color()) {
        uint8_t mask = 0;
        if (blend->colorMask & SCE_GXM_COLOR_MASK_R)
            mask |= 1;
        if (blend->colorMask & SCE_GXM_COLOR_MASK_G)
            mask |= 2;
        if (blend->colorMask & SCE_GXM_COLOR_MASK_B)
            mask |= 4;
        if (blend->colorMask & SCE_GXM_COLOR_MASK_A)
            mask |= 8;
        const bool color_blended = blend->colorFunc != SCE_GXM_BLEND_FUNC_NONE;
        const bool alpha_blended = blend->alphaFunc != SCE_GXM_BLEND_FUNC_NONE;
        metal.blend_enable = color_blended || alpha_blended;
        metal.src_color = static_cast<uint8_t>(color_blended ? vulkan::translate_blend_factor(blend->colorSrc) : vk::BlendFactor::eOne);
        metal.dst_color = static_cast<uint8_t>(color_blended ? vulkan::translate_blend_factor(blend->colorDst) : vk::BlendFactor::eZero);
        metal.color_op = static_cast<uint8_t>(vulkan::translate_blend_func(blend->colorFunc));
        metal.src_alpha = static_cast<uint8_t>(alpha_blended ? vulkan::translate_blend_factor(blend->alphaSrc) : vk::BlendFactor::eOne);
        metal.dst_alpha = static_cast<uint8_t>(alpha_blended ? vulkan::translate_blend_factor(blend->alphaDst) : vk::BlendFactor::eZero);
        metal.alpha_op = static_cast<uint8_t>(vulkan::translate_blend_func(blend->alphaFunc));
        metal.write_mask = mask;
    } else {
        metal.blend_enable = false;
        metal.write_mask = 0xF;
    }

    const uint8_t key[8] = { static_cast<uint8_t>(metal.blend_enable), metal.src_color, metal.dst_color, metal.color_op,
        metal.src_alpha, metal.dst_alpha, metal.alpha_op, metal.write_mask };
    metal.blending_hash = XXH3_64bits(key, sizeof(key));

    fp = std::move(result);
    return true;
}

// ---------------------------------------------------------------- state

bool MetalState::create(const Config &config) {
    impl->device = MTLCreateSystemDefaultDevice();
    if (!impl->device) {
        LOG_ERROR("Metal: no GPU");
        return false;
    }
    impl->queue = [impl->device newCommandQueueWithMaxCommandBufferCount:128];
    impl->queue.label = @"Vita GPU";
    impl->gpu_name = impl->device.name ? impl->device.name.UTF8String : "Apple GPU";
    if (@available(iOS 16.4, macOS 11.0, *)) {
        impl->supports_bc = impl->device.supportsBCTextureCompression;
    }
    impl->support_family_apple7 = [impl->device supportsFamily:MTLGPUFamilyApple7];
    LOG_INFO("Metal renderer on {} (BC textures: {})", impl->gpu_name, impl->supports_bc ? "yes" : "no");

    impl->transient.init(impl->device);

    // the game window's layer
    void *layer = frame ? frame->metal_layer() : nullptr;
    if (!layer) {
        LOG_ERROR("Metal: the game window has no Metal layer");
        return false;
    }
    CAMetalLayer *metal_layer = (__bridge CAMetalLayer *)layer;
    metal_layer.device = impl->device;
    metal_layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    metal_layer.framebufferOnly = YES;
    metal_layer.maximumDrawableCount = 3;
    impl->presenter.layer = metal_layer;
    if (!impl->presenter.init(*impl))
        return false;
    init_overlay_font_dirs();

    // what an unset texture unit reads
    {
        MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:1 height:1 mipmapped:NO];
        descriptor.usage = MTLTextureUsageShaderRead;
        descriptor.storageMode = MTLStorageModeShared;
        impl->default_texture = [impl->device newTextureWithDescriptor:descriptor];
        const uint32_t black = 0;
        [impl->default_texture replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&black bytesPerRow:4];
        MTLSamplerDescriptor *sampler = [MTLSamplerDescriptor new];
        sampler.minFilter = MTLSamplerMinMagFilterLinear;
        sampler.magFilter = MTLSamplerMinMagFilterLinear;
        impl->default_sampler = [impl->device newSamplerStateWithDescriptor:sampler];
    }

    return init();
}

bool MetalState::init() {
    shader_version = fmt::format("mtl{}", shader::CURRENT_VERSION);

    // the shaders are translated as for Vulkan, with what this renderer does (see metal_impl.h)
    features.direct_fragcolor = true; // Metal framebuffer fetch, read as a subpass input
    features.support_shader_interlock = false;
    features.support_texture_barrier = false;
    // the GXM mask: a texture mask updates draw into, read by the fragment programs (as on Vulkan)
    features.use_mask_bit = true;
    features.spirv_shader = false;
    features.support_unknown_format = false;
    features.preserve_f16_nan_as_u16 = false;
    features.support_rgb_attributes = true;
    // Metal has no "scaled" vertex formats: integers reach the shader as integers
    features.support_scaled_attribute_formats = false;
    features.enable_memory_mapping = false;
    features.use_texture_viewport = false;
    features.split_vertex_stores = true;
    const char *clip_env = getenv("V3K_CLIP_PLANES");
    features.support_gxm_clip_planes = !(clip_env && clip_env[0] == '0');

    // only "disabled": the game's memory is copied for each draw
    supported_mapping_methods_mask = 1 << static_cast<int>(MappingMethod::Disabled);
    mapping_method = MappingMethod::Disabled;
    return true;
}

void MetalState::late_init(const Config &cfg, const std::string_view game_id, MemState &mem) {
    this->mem = &mem;
    // Use the original presentation queue for Gravity Rush and let its opening
    // frames finish before enabling post-processing on this Metal session.
    if (game_id == "PCSA00011" || game_id == "PCSF00024") {
        impl->presenter.copy_queue = nil;
        impl->presenter.boot_frames_remaining = 60;
        LOG_INFO("Metal: using Gravity Rush startup compatibility");
    }
    mapping_method = MappingMethod::Disabled;
    features.enable_memory_mapping = false;
    if (cfg.current_config.memory_mapping != "disabled")
        LOG_INFO("Metal renderer: GPU memory mapping is not supported yet, the game's data is copied for each draw");
    texture_cache.init(true, texture_folder(), game_id);
    impl->pipelines.disk_cache_enabled = cfg.current_config.shader_cache;
    LOG_INFO("Using the Metal renderer (experimental)");
}

void MetalState::cleanup() {
    // No new presentation commands may be submitted once the GPU fence is queued.
    impl->presenter.drain_presentations();
    if (impl->queue) {
        // wait for what is still on the GPU
        id<MTLCommandBuffer> last = [impl->queue commandBuffer];
        [last commit];
        [last waitUntilCompleted];
    }
    context = nullptr;
    impl->pipelines.cleanup();
    impl->surfaces.cleanup();
    texture_cache.cleanup();
    impl->presenter.cleanup();
    impl->transient.cleanup();
}

void MetalState::render_frame(DisplayState &display, const GxmState &gxm, MemState &mem) {
    impl->frame++;
    impl->surfaces.new_frame(impl->frame);
    texture_cache.current_frame = impl->frame;
    present_frame(*this, display, mem);
}

void MetalState::swap_window() {
    // render_frame already handed the frame to the screen
}

std::vector<uint32_t> MetalState::dump_frame(DisplayState &display, uint32_t &width, uint32_t &height) {
    return dump_picture(*this, display, width, height);
}

uint32_t MetalState::get_features_mask() {
    // what changes the shaders: the clip planes (the rest is fixed for this renderer)
    return features.support_gxm_clip_planes ? 1u : 0u;
}

int MetalState::get_supported_filters() {
    return static_cast<int>(Filter::NEAREST) | static_cast<int>(Filter::BILINEAR);
}

void MetalState::set_screen_filter(const std::string_view &filter) {
    renderer::send_single_command(*this, nullptr, renderer::CommandOpcode::SetScreenFilter, false, new std::string(filter));
}

void MetalState::apply_screen_filter(const std::string_view &filter) {
    impl->presenter.filter = std::string(filter);
    impl->presenter.metalfx_failed = false;
    impl->presenter.scalers = {};
    impl->presenter.needs_redraw = true;
    LOG_INFO("Metal renderer screen filter: {}", filter.empty() ? "Bilinear" : std::string(filter));
}

int MetalState::get_max_anisotropic_filtering() {
    return 16;
}

void MetalState::set_anisotropic_filtering(int anisotropic_filtering) {
    texture_cache.anisotropic_filtering = anisotropic_filtering;
}

int MetalState::get_max_2d_texture_width() {
    return 16384;
}

std::string_view MetalState::get_gpu_name() {
    return impl->gpu_name;
}

void MetalState::precompile_shader(const ShadersHash &hash) {
    // shaders are made when a draw first needs them
}

void MetalState::preclose_action() {
    save_caches();
}

void MetalState::save_caches() {
    impl->pipelines.save_archive();
}

} // namespace renderer::metal
