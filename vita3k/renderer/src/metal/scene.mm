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
#include <renderer/texture_cache.h>
#include <util/align.h>
#include <util/log.h>
#include <util/presentation.h>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace renderer::metal {

// ---------------------------------------------------------------- scene

static id<MTLTexture> make_target_texture(id<MTLDevice> device, MTLPixelFormat format, uint32_t width, uint32_t height, const char *label) {
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:std::max(1u, width) height:std::max(1u, height) mipmapped:NO];
    descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    descriptor.storageMode = MTLStorageModePrivate;
    id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor];
    texture.label = [NSString stringWithUTF8String:label];
    return texture;
}

static void set_context_impl(MetalContext &context, MemState &mem, MetalRenderTarget *rt, const FeatureState &features) {
    MetalContextImpl &ctx = *context.impl;
    MetalStateImpl &impl = ctx.impl();

    // a scene that was never closed (should not happen): close it first
    if (ctx.command_buffer)
        end_scene(context);

    impl.scene++;
    // a new scene: textures are checked for changes again (see TextureCacheInfo::hashed_epoch)
    context.state.texture_cache.hash_epoch++;

    ctx.render_target = rt;
    if (!rt)
        return;

    GxmRecordState &record = context.record;
    SceGxmColorSurface &color = record.color_surface;

    if (rt->multisample_mode && !color.downscale && color.data) {
        // MSAA without downscale: the scene is drawn at twice the size (as the Vulkan renderer does)
        rt->width *= 2;
        rt->height *= 2;
    }

    ctx.color_surface = nullptr;
    if (color.data) {
        record.color_base_format = gxm::get_base_format(color.colorFormat);
        record.is_gamma_corrected = static_cast<bool>(color.gamma);
        ColorSurface *surface = impl.surfaces.retrieve_color_for_framebuffer(color, impl.scene);
        if (surface && surface->texture) {
            ctx.color_surface = surface;
            ctx.color_texture = surface->texture;
            ctx.color_format = surface->pixel_format;
            // the same surface drawn with or without gamma correction this time: a view of it
            const MTLPixelFormat wanted = color.gamma ? to_srgb(to_linear(surface->pixel_format)) : to_linear(surface->pixel_format);
            if (wanted != surface->pixel_format) {
                const vk::ComponentMapping identity{};
                if (id<MTLTexture> view = impl.surfaces.view_of(*surface, wanted, identity)) {
                    ctx.color_texture = view;
                    ctx.color_format = wanted;
                }
            }
            ctx.color_clear = surface->needs_clear;
            surface->needs_clear = false;
        }
    }
    if (!ctx.color_surface) {
        // depth-only scene: a color attachment of its own that nothing reads
        record.color_base_format = SCE_GXM_COLOR_BASE_FORMAT_U8U8U8U8;
        record.is_gamma_corrected = false;
        record.is_maskupdate = false;
        record.color_surface.downscale = static_cast<bool>(rt->multisample_mode);
        MetalRenderTargetImpl &rt_impl = *rt->impl;
        if (!rt_impl.transient_color || rt_impl.transient_color.width < rt->width || rt_impl.transient_color.height < rt->height)
            rt_impl.transient_color = make_target_texture(impl.device, MTLPixelFormatRGBA8Unorm, rt->width, rt->height, "Depth-only color");
        ctx.color_texture = rt_impl.transient_color;
        ctx.color_format = MTLPixelFormatRGBA8Unorm;
        ctx.color_clear = true;
    }

    // depth / stencil
    const SceGxmDepthStencilSurface &ds = record.depth_stencil_surface;
    const Address ds_address = ds.depth_data ? ds.depth_data.address() : ds.stencil_data.address();
    const bool memory_backed = ds_address != 0 && (ds.force_load || ds.force_store);
    ctx.depth_surface = nullptr;
    if (memory_backed) {
        DepthSurface *surface = impl.surfaces.retrieve_depth_for_framebuffer(ds_address, rt->width, rt->height);
        ctx.depth_surface = surface;
        ctx.depth_texture = surface->texture;
        ctx.depth_load = ds.force_load && surface->initialized;
        surface->initialized = true;
    } else {
        MetalRenderTargetImpl &rt_impl = *rt->impl;
        if (!rt_impl.depth || rt_impl.depth.width < rt->width || rt_impl.depth.height < rt->height)
            rt_impl.depth = make_target_texture(impl.device, MTLPixelFormatDepth32Float_Stencil8, rt->width, rt->height, "Render target depth");
        ctx.depth_texture = rt_impl.depth;
        ctx.depth_load = false;
    }

    ctx.clear_depth = std::clamp(static_cast<double>(ds.background_depth), 0.0, 1.0);
    ctx.clear_stencil = ds.stencil;

    ctx.target_width = std::min<uint32_t>(rt->width, static_cast<uint32_t>(std::min(ctx.color_texture.width, ctx.depth_texture.width)));
    ctx.target_height = std::min<uint32_t>(rt->height, static_cast<uint32_t>(std::min(ctx.color_texture.height, ctx.depth_texture.height)));

    ctx.command_buffer = [impl.queue commandBuffer];
    ctx.command_buffer.label = @"Scene";
    ctx.passes_started = false;
    ctx.in_mask_pass = false;

    // the GXM mask starts the scene at the value of the depth/stencil surface (as on Vulkan)
    if (context.state.features.use_mask_bit) {
        MetalRenderTargetImpl &rt_impl = *rt->impl;
        if (!rt_impl.mask || rt_impl.mask.width < rt->width || rt_impl.mask.height < rt->height)
            rt_impl.mask = make_target_texture(impl.device, MTLPixelFormatRGBA8Unorm, rt->width, rt->height, "GXM mask");
        ctx.mask_texture = rt_impl.mask;
        const double initial = record.depth_stencil_surface.mask ? 1.0 : 0.0;
        MTLRenderPassDescriptor *clear = [MTLRenderPassDescriptor renderPassDescriptor];
        clear.colorAttachments[0].texture = ctx.mask_texture;
        clear.colorAttachments[0].loadAction = MTLLoadActionClear;
        clear.colorAttachments[0].clearColor = MTLClearColorMake(initial, initial, initial, initial);
        clear.colorAttachments[0].storeAction = MTLStoreActionStore;
        if (ctx.mask_texture)
            [[ctx.command_buffer renderCommandEncoderWithDescriptor:clear] endEncoding];
    } else {
        ctx.mask_texture = nil;
    }
    ctx.refresh_pipeline = true;
    ctx.current_pipeline = nil;
    ctx.bound_pipeline = nil;
    ctx.bound_depth_stencil = nil;

    // textures of an earlier scene are not kept (they may be surfaces drawn since)
    ctx.vertex_textures.fill(nil);
    ctx.vertex_samplers.fill(nil);
    ctx.fragment_textures.fill(nil);
    ctx.fragment_samplers.fill(nil);

    // the viewport and the clip region of the new target
    sync_clipping(context);
    if (record.viewport_flat)
        sync_viewport_flat(context);
}

id<MTLBuffer> VisibilityPool::take(id<MTLDevice> device) {
    {
        const std::lock_guard lock(mutex);
        if (!free.empty()) {
            id<MTLBuffer> buffer = free.back();
            free.pop_back();
            return buffer;
        }
    }
    return [device newBufferWithLength:MetalContextImpl::VISIBILITY_SLOTS * 8 options:MTLResourceStorageModeShared];
}

void VisibilityPool::give_back(id<MTLBuffer> buffer) {
    const std::lock_guard lock(mutex);
    if (buffer && free.size() < 8)
        free.push_back(buffer);
}

void MetalContextImpl::begin_pass(bool maskupdate) {
    if (encoder || !command_buffer || target_width == 0 || target_height == 0)
        return;

    if (maskupdate) {
        // mask updates draw into the mask alone
        if (!mask_texture)
            return;
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = mask_texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.renderTargetWidth = std::min<NSUInteger>(target_width, mask_texture.width);
        pass.renderTargetHeight = std::min<NSUInteger>(target_height, mask_texture.height);
        encoder = [command_buffer renderCommandEncoderWithDescriptor:pass];
        in_mask_pass = true;
        pass_counts_samples = false;
        [encoder setFrontFacingWinding:MTLWindingCounterClockwise];
        bound_pipeline = nil;
        bound_depth_stencil = nil;
        bound = EncoderBindings{};
        return;
    }
    in_mask_pass = false;

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    MTLRenderPassColorAttachmentDescriptor *color = pass.colorAttachments[0];
    color.texture = color_texture;
    const bool transient = color_surface == nullptr;
    if (color_clear) {
        color.loadAction = MTLLoadActionClear;
        color.clearColor = MTLClearColorMake(0, 0, 0, 0);
    } else {
        color.loadAction = transient ? MTLLoadActionDontCare : MTLLoadActionLoad;
    }
    color.storeAction = transient ? MTLStoreActionDontCare : MTLStoreActionStore;

    MTLRenderPassDepthAttachmentDescriptor *depth = pass.depthAttachment;
    depth.texture = depth_texture;
    depth.loadAction = depth_load ? MTLLoadActionLoad : MTLLoadActionClear;
    depth.clearDepth = clear_depth;
    depth.storeAction = MTLStoreActionStore;
    MTLRenderPassStencilAttachmentDescriptor *stencil = pass.stencilAttachment;
    stencil.texture = depth_texture;
    stencil.loadAction = depth_load ? MTLLoadActionLoad : MTLLoadActionClear;
    stencil.clearStencil = clear_stencil;
    stencil.storeAction = MTLStoreActionStore;

    pass.renderTargetWidth = target_width;
    pass.renderTargetHeight = target_height;
    pass_counts_samples = false;
    if (visibility_address) {
        if (!visibility_results)
            visibility_results = visibility_pool->take(impl().device);
        pass.visibilityResultBuffer = visibility_results;
        pass_counts_samples = visibility_results.contents != nullptr;
    }

    encoder = [command_buffer renderCommandEncoderWithDescriptor:pass];
    if (!encoder)
        return;
    // later passes of the same scene carry on from this one
    color_clear = false;
    depth_load = true;
    passes_started = true;

    [encoder setFrontFacingWinding:MTLWindingCounterClockwise];
    bound_pipeline = nil;
    bound_depth_stencil = nil;
    bound = EncoderBindings{};
}

void MetalContextImpl::end_pass() {
    if (!encoder)
        return;
    [encoder endEncoding];
    encoder = nil;
}

static void end_scene_impl(MetalContext &context) {
    MetalContextImpl &ctx = *context.impl;
    if (!ctx.command_buffer)
        return;
    MetalStateImpl &impl = ctx.impl();

    // A scene without draws still clears what it should (a new surface, a depth buffer the next
    // scene loads): an empty pass does it
    if (!ctx.passes_started)
        ctx.begin_pass();
    ctx.end_pass();

    if (ctx.copy_buffer) {
        // the copies the scene samples were made from earlier scenes: they go first
        [ctx.copy_buffer commit];
        ctx.copy_buffer = nil;
    }
    impl.transient.attach(ctx.command_buffer);
    if (!ctx.visibility_slots.empty()) {
        // The counts reach the game once the GPU is done with the scene, as the Vulkan renderer's
        // reduction does (increment: the samples add up; set: 1 once any is visible). Waiting for the
        // GPU here instead stalled the render thread at every scene with a query.
        __block std::vector<MetalContextImpl::VisibilitySlot> slots = std::move(ctx.visibility_slots);
        ctx.visibility_slots.clear();
        id<MTLBuffer> results = ctx.visibility_results;
        ctx.visibility_results = nil;
        std::shared_ptr<VisibilityPool> pool = ctx.visibility_pool;
        MemState *mem = &context.mem;
        [ctx.command_buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
            if (done.status == MTLCommandBufferStatusCompleted) {
                const uint64_t *counts = static_cast<const uint64_t *>(results.contents);
                std::map<Address, uint32_t> values;
                for (size_t slot = 0; slot < slots.size(); slot++) {
                    uint32_t &value = values[slots[slot].word];
                    const uint32_t samples = static_cast<uint32_t>(std::min<uint64_t>(counts[slot], UINT32_MAX));
                    if (slots[slot].increment)
                        value += samples;
                    else if (samples)
                        value = 1;
                }
                for (const auto &[word, value] : values) {
                    if (uint32_t *target = Ptr<uint32_t>(word).get(*mem))
                        *target = value;
                }
            }
            pool->give_back(results);
        }];
    }
    [ctx.command_buffer commit];
    ctx.command_buffer = nil;

    MetalRenderTarget *rt = ctx.render_target;
    if (rt && rt->multisample_mode && !context.record.color_surface.downscale && context.record.color_surface.data) {
        // revert what set_context did
        rt->width /= 2;
        rt->height /= 2;
    }
    if (ctx.color_surface)
        ctx.color_surface->written_scene = impl.scene;
}

void mid_scene_flush(MetalContext &context) {
    // a restart of the render pass works as a barrier for what the game wrote meanwhile
    context.impl->end_pass();
}

void new_frame(MetalContext &context) {
}

// ---------------------------------------------------------------- dynamic state

void sync_clipping(MetalContext &context) {
    MetalContextImpl &ctx = *context.impl;
    MetalRenderTarget *rt = ctx.render_target;
    if (!rt)
        return;
    const GxmRecordState &record = context.record;
    const float res = context.state.res_multiplier;

    int64_t x = 0, y = 0, w = rt->width, h = rt->height;
    switch (record.region_clip_mode) {
    case SCE_GXM_REGION_CLIP_NONE:
    case SCE_GXM_REGION_CLIP_INSIDE:
        break;
    case SCE_GXM_REGION_CLIP_ALL:
        w = 0;
        h = 0;
        break;
    case SCE_GXM_REGION_CLIP_OUTSIDE:
        x = static_cast<int64_t>(record.region_clip_min.x * res);
        y = static_cast<int64_t>(record.region_clip_min.y * res);
        w = static_cast<int64_t>(std::max(record.region_clip_max.x - record.region_clip_min.x + 1, 0) * res);
        h = static_cast<int64_t>(std::max(record.region_clip_max.y - record.region_clip_min.y + 1, 0) * res);
        break;
    }
    if (x < 0) {
        w += x;
        x = 0;
    }
    if (y < 0) {
        h += y;
        y = 0;
    }
    ctx.scissor = MTLScissorRect{ static_cast<NSUInteger>(x), static_cast<NSUInteger>(y),
        static_cast<NSUInteger>(std::max<int64_t>(w, 0)), static_cast<NSUInteger>(std::max<int64_t>(h, 0)) };
}

void sync_viewport_flat(MetalContext &context) {
    MetalContextImpl &ctx = *context.impl;
    if (!ctx.render_target)
        return;
    ctx.viewport = MTLViewport{ 0, 0, static_cast<double>(ctx.render_target->width), static_cast<double>(ctx.render_target->height), 0, 1 };
}

void sync_viewport_real(MetalContext &context, float xOffset, float yOffset, float zOffset, float xScale, float yScale, float zScale) {
    // as the Vulkan renderer does (the depth part of the viewport is applied in the shader)
    const float w = std::abs(2 * xScale);
    const float h = 2 * yScale;
    const float x = xOffset - std::abs(xScale);
    const float y = yOffset - yScale;
    const float res = context.state.res_multiplier;
    context.impl->viewport = MTLViewport{ x * res, y * res, w * res, h * res, 0, 1 };
}

void refresh_pipeline(MetalContext &context) {
    context.impl->refresh_pipeline = true;
}

void sync_visibility_buffer(MetalContext &context, Ptr<uint32_t> buffer, uint32_t stride) {
    MetalContextImpl &ctx = *context.impl;
    ctx.visibility_address = buffer.address();
    ctx.visibility_words = stride / sizeof(uint32_t);
    if (ctx.visibility_address && ctx.encoder && !ctx.pass_counts_samples) {
        // the render pass needs the result buffer from its start: the next pass gets it
        ctx.end_pass();
    }
}

void sync_visibility_index(MetalContext &context, bool enable, uint32_t index, bool is_increment) {
    MetalContextImpl &ctx = *context.impl;
    if (enable && ctx.visibility_words && index >= ctx.visibility_words) {
        // Killzone sets 0xDEADBEEF: a marker for "no query" (see the Vulkan renderer)
        LOG_WARN_ONCE("Using visibility index {} which is too big for the buffer: no query for these draws", index);
        enable = false;
    }
    ctx.visibility_index = enable ? static_cast<int64_t>(index) : -1;
    ctx.visibility_increment = is_increment;
}

// ---------------------------------------------------------------- uniforms

void set_uniform_buffer(MetalContext &context, MemState &mem, const ShaderProgram *program, bool vertex_shader, int block_num, int size, Ptr<uint8_t> data) {
    const uint32_t offset = program->uniform_buffer_data_offsets.at(block_num);
    if (offset == static_cast<uint32_t>(-1))
        return;

    const uint32_t bytes = std::min<uint32_t>(size, program->uniform_buffer_sizes.at(block_num) * 4);
    std::vector<uint8_t> &storage = vertex_shader ? context.impl->vertex_uniforms : context.impl->fragment_uniforms;
    const size_t needed = std::max<size_t>(program->max_total_uniform_buffer_storage * 4, offset * 4 + bytes);
    if (storage.size() < needed)
        storage.resize(needed, 0);
    const uint8_t *source = data.get(mem);
    if (source && bytes)
        memcpy(storage.data() + offset * 4, source, bytes);
}

// ---------------------------------------------------------------- draws

// Metal has no triangle fans: (v0, vk, vk+1) for each k
template <typename T>
static uint32_t expand_fan(const T *source, size_t count, std::vector<uint8_t> &out) {
    const size_t triangles = count - 2;
    out.resize(triangles * 3 * sizeof(T));
    T *dst = reinterpret_cast<T *>(out.data());
    for (size_t k = 0; k < triangles; k++) {
        dst[k * 3] = source[0];
        dst[k * 3 + 1] = source[k + 1];
        dst[k * 3 + 2] = source[k + 2];
    }
    return static_cast<uint32_t>(triangles * 3);
}

static MTLPrimitiveType to_primitive(SceGxmPrimitiveType type) {
    switch (type) {
    case SCE_GXM_PRIMITIVE_TRIANGLE_STRIP:
        return MTLPrimitiveTypeTriangleStrip;
    case SCE_GXM_PRIMITIVE_LINES:
        return MTLPrimitiveTypeLine;
    case SCE_GXM_PRIMITIVE_POINTS:
        return MTLPrimitiveTypePoint;
    default:
        return MTLPrimitiveTypeTriangle;
    }
}

static void clear_streams(GxmRecordState &record) {
    for (auto &stream : record.vertex_streams) {
        stream.data = nullptr;
        stream.size = 0;
    }
}

// The widescreen hack, as the Vulkan renderer applies it (draws into frame-shaped targets only)
static float widescreen_scale(const MetalContext &context, float screen_width, float screen_height) {
    const float scale = context.state.widescreen_x_scale;
    if (scale == 1.0f || screen_height <= 0.0f)
        return 1.0f;
    const auto screen_shaped = [](float w, float h) {
        if (h <= 0.0f || w < 256.0f)
            return false;
        const float aspect = w / h;
        return aspect >= 1.45f && aspect <= 2.1f;
    };
    const MTLViewport &viewport = context.impl->viewport;
    if (screen_shaped(screen_width, screen_height)
        || (!context.record.viewport_flat && screen_shaped(std::abs(static_cast<float>(viewport.width)), std::abs(static_cast<float>(viewport.height)))))
        return scale;
    return 1.0f;
}

static void draw_impl(MetalContext &context, SceGxmPrimitiveType type, SceGxmIndexFormat format,
    Ptr<void> indices, size_t count, uint32_t instance_count, MemState &mem, const Config &config, int32_t base_vertex) {
    MetalContextImpl &ctx = *context.impl;
    MetalStateImpl &impl = ctx.impl();
    GxmRecordState &record = context.record;

    if (!record.vertex_program || !record.fragment_program || !ctx.render_target || !ctx.command_buffer) {
        clear_streams(record);
        return;
    }

    const SceGxmFragmentProgram &gxm_fragment_program = *record.fragment_program.get(mem);
    const bool maskupdate = gxm_fragment_program.is_maskupdate;
    if (maskupdate && !ctx.mask_texture) {
        clear_streams(record);
        return;
    }

    // mask updates and the other draws go to different passes
    if (ctx.encoder && ctx.in_mask_pass != maskupdate)
        ctx.end_pass();
    if (!ctx.encoder) {
        if (maskupdate && !ctx.passes_started)
            // the scene's clears come first
            ctx.begin_pass();
        if (maskupdate && ctx.encoder)
            ctx.end_pass();
        ctx.begin_pass(maskupdate);
    }
    if (!ctx.encoder) {
        clear_streams(record);
        return;
    }

    // a draw whose color nothing observes and which leaves depth and stencil untouched has no effect
    if (!maskupdate && record.skip_color_output && !may_write_depth_stencil(record)) {
        clear_streams(record);
        return;
    }

    void *indices_ptr = indices.get(mem);
    if (!indices_ptr || count == 0 || instance_count == 0) {
        clear_streams(record);
        return;
    }

    const size_t index_size = (format == SCE_GXM_INDEX_FORMAT_U16) ? 2 : 4;
    const void *index_source = indices_ptr;
    if (type == SCE_GXM_PRIMITIVE_TRIANGLE_FAN) {
        if (count < 3) {
            clear_streams(record);
            return;
        }
        count = index_size == 2 ? expand_fan(static_cast<const uint16_t *>(indices_ptr), count, ctx.scratch_indices)
                                : expand_fan(static_cast<const uint32_t *>(indices_ptr), count, ctx.scratch_indices);
        index_source = ctx.scratch_indices.data();
        type = SCE_GXM_PRIMITIVE_TRIANGLES;
        LOG_INFO_ONCE("Metal: triangle fans are drawn as triangle lists");
    } else if (type == SCE_GXM_PRIMITIVE_TRIANGLE_EDGES) {
        type = SCE_GXM_PRIMITIVE_TRIANGLES;
    }

    // pipeline
    if (ctx.refresh_pipeline || type != ctx.last_primitive || !ctx.current_pipeline) {
        ctx.refresh_pipeline = false;
        ctx.last_primitive = type;
        ctx.current_pipeline = impl.pipelines.retrieve(context, type, mem);
    }
    if (!ctx.current_pipeline) {
        clear_streams(record);
        return;
    }

    id<MTLRenderCommandEncoder> encoder = ctx.encoder;
    if (ctx.bound_pipeline != ctx.current_pipeline) {
        [encoder setRenderPipelineState:ctx.current_pipeline];
        ctx.bound_pipeline = ctx.current_pipeline;
    }
    id<MTLDepthStencilState> depth_stencil = maskupdate ? impl.pipelines.no_depth_stencil() : impl.pipelines.retrieve_depth_stencil(record);
    if (ctx.bound_depth_stencil != depth_stencil) {
        [encoder setDepthStencilState:depth_stencil];
        ctx.bound_depth_stencil = depth_stencil;
    }

    // fixed function state (only what changed is given to the encoder)
    EncoderBindings &bound = ctx.bound;
    {
        const MTLCullMode cull = record.cull_mode == SCE_GXM_CULL_CW ? MTLCullModeBack
            : record.cull_mode == SCE_GXM_CULL_CCW                   ? MTLCullModeFront
                                                                     : MTLCullModeNone;
        if (bound.cull != static_cast<int>(cull)) {
            [encoder setCullMode:cull];
            bound.cull = static_cast<int>(cull);
        }
    }
    const bool lines = record.front_polygon_mode == SCE_GXM_POLYGON_MODE_LINE || record.front_polygon_mode == SCE_GXM_POLYGON_MODE_TRIANGLE_LINE;
    if (bound.fill != static_cast<int>(lines)) {
        [encoder setTriangleFillMode:lines ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
        bound.fill = static_cast<int>(lines);
    }
    // Perspective vertices are corrected in the shader. Flat HUDs bypass that
    // path. Remap the viewport and its clip rectangle together, leaving opaque
    // scene copies, mask passes and off-aspect render targets untouched.
    MTLViewport viewport = ctx.viewport;
    double hud_scale = 1.0;
    double hud_offset = 0.0;
    if (context.state.widescreen_x_scale < 1.0f && !maskupdate && gxm_fragment_program.renderer_data) {
        const auto mode = presentation::metal_hud_mode().load(std::memory_order_relaxed);
        const auto &fragment = *static_cast<const MetalFragmentProgram *>(gxm_fragment_program.renderer_data.get());
        const bool overlay = record.viewport_flat || (mode == 2 && record.front_depth_func == SCE_GXM_DEPTH_FUNC_ALWAYS
            && record.front_depth_write_mode != SCE_GXM_DEPTH_WRITE_ENABLED);
        const double aspect = double(ctx.target_width) / std::max(1.0, double(ctx.target_height));
        // Extended mode also handles widgets drawn in local viewports. Transform
        // viewport and scissor from attachment coordinates about the same centre.
        const bool full_width = viewport.width == ctx.target_width && viewport.originX == 0.0;
        const bool local = mode == 2 && viewport.originX >= 0.0 && viewport.width > 0.0
            && viewport.originX + viewport.width <= ctx.target_width;
        if (mode != 1 && overlay && fragment.blend_enable && aspect >= 1.60 && aspect <= 1.90
            && ctx.target_width >= 480 && (full_width || local)) {
            hud_scale = context.state.widescreen_x_scale;
            hud_offset = ctx.target_width * (1.0 - hud_scale) * 0.5;
            viewport.originX = hud_offset + viewport.originX * hud_scale;
            viewport.width *= hud_scale;
        }
    }
    if (!bound.has_viewport || std::memcmp(&bound.viewport, &viewport, sizeof(MTLViewport)) != 0) {
        [encoder setViewport:viewport];
        bound.viewport = viewport;
        bound.has_viewport = true;
    }
    {
        // Metal wants the scissor inside the attachments
        MTLScissorRect scissor = ctx.scissor;
        if (hud_scale < 1.0 && scissor.width) {
            const double left = hud_offset + hud_scale * scissor.x;
            const double right = left + hud_scale * scissor.width;
            scissor.x = static_cast<NSUInteger>(std::floor(left));
            scissor.width = static_cast<NSUInteger>(std::ceil(right)) - scissor.x;
        }
        scissor.x = std::min<NSUInteger>(scissor.x, ctx.target_width);
        scissor.y = std::min<NSUInteger>(scissor.y, ctx.target_height);
        scissor.width = std::min<NSUInteger>(scissor.width, ctx.target_width - scissor.x);
        scissor.height = std::min<NSUInteger>(scissor.height, ctx.target_height - scissor.y);
        if (scissor.width == 0 || scissor.height == 0) {
            // nothing of it can be seen
            clear_streams(record);
            return;
        }
        if (!bound.has_scissor || std::memcmp(&bound.scissor, &scissor, sizeof(MTLScissorRect)) != 0) {
            [encoder setScissorRect:scissor];
            bound.scissor = scissor;
            bound.has_scissor = true;
        }
    }
    if (!maskupdate) {
        const float bias_unit = static_cast<float>(record.depth_bias_unit);
        const float bias_slope = static_cast<float>(record.depth_bias_slope) * context.state.res_multiplier;
        if (!bound.has_bias || bound.bias[0] != bias_unit || bound.bias[1] != bias_slope) {
            [encoder setDepthBias:bias_unit slopeScale:bias_slope clamp:0.0f];
            bound.bias[0] = bias_unit;
            bound.bias[1] = bias_slope;
            bound.has_bias = true;
        }
    }
    {
        // GXM gives its front two-sided state to clockwise triangles (see retrieve_depth_stencil)
        const bool two_sided = record.two_sided == SCE_GXM_TWO_SIDED_ENABLED;
        const int64_t front = two_sided ? record.back_stencil_state_values.ref : record.front_stencil_state_values.ref;
        const int64_t back = record.front_stencil_state_values.ref;
        if (bound.stencil_front != front || bound.stencil_back != back) {
            [encoder setStencilFrontReferenceValue:static_cast<uint32_t>(front) backReferenceValue:static_cast<uint32_t>(back)];
            bound.stencil_front = front;
            bound.stencil_back = back;
        }
    }

    // the renderer's own uniform blocks
    const SceGxmVertexProgram &vertex_program = *record.vertex_program.get(mem);
    {
        auto &vert = ctx.vert_ublock.base_block;
        vert.viewport_flip = record.viewport_flip;
        vert.viewport_flag = record.viewport_flat ? 0.0f : 1.0f;
        vert.z_offset = record.z_offset;
        vert.z_scale = record.z_scale;
        vert.screen_width = ctx.render_target->width / context.state.res_multiplier;
        vert.screen_height = ctx.render_target->height / context.state.res_multiplier;
        vert.wide_x_scale = hud_scale < 1.0 ? 1.0f : widescreen_scale(context, vert.screen_width, vert.screen_height);
        vert.wide_attr_shift = 0.0f;

        auto &frag = ctx.frag_ublock.base_block;
        frag.writing_mask = record.writing_mask;
        frag.res_multiplier = context.state.res_multiplier;
        frag.surface_lod = 0.0f;
        frag.surface_mask = 0;
        const bool has_msaa = ctx.render_target->multisample_mode;
        const bool has_downscale = record.color_surface.downscale;
        if (has_msaa && !has_downscale)
            frag.res_multiplier *= 2;
        else if (!has_msaa && has_downscale)
            frag.res_multiplier /= 2;

        uint8_t block[std::max(shader::RenderVertUniformBlockExtended::get_max_size(), shader::RenderFragUniformBlockExtended::get_max_size())];
        const uint32_t vert_size = ctx.vert_ublock.get_size();
        ctx.vert_ublock.copy_to(block);
        [encoder setVertexBytes:block length:vert_size atIndex:VERTEX_INFO_BUFFER];
        const uint32_t frag_size = ctx.frag_ublock.get_size();
        ctx.frag_ublock.copy_to(block);
        [encoder setFragmentBytes:block length:frag_size atIndex:FRAGMENT_INFO_BUFFER];
    }

    // the game's uniform buffers
    const auto bind_uniforms = [&](std::vector<uint8_t> &storage, bool vertex) {
        static const uint8_t zeros[16] = {};
        const void *data = storage.empty() ? zeros : storage.data();
        const uint32_t size = storage.empty() ? 16 : static_cast<uint32_t>(storage.size());
        if (size <= 4096) {
            if (vertex)
                [encoder setVertexBytes:data length:size atIndex:VERTEX_UNIFORM_BUFFER];
            else
                [encoder setFragmentBytes:data length:size atIndex:FRAGMENT_UNIFORM_BUFFER];
        } else {
            const Allocation allocation = impl.transient.upload(data, size);
            if (vertex)
                [encoder setVertexBuffer:allocation.buffer offset:allocation.offset atIndex:VERTEX_UNIFORM_BUFFER];
            else
                [encoder setFragmentBuffer:allocation.buffer offset:allocation.offset atIndex:FRAGMENT_UNIFORM_BUFFER];
        }
    };
    bind_uniforms(ctx.vertex_uniforms, true);
    bind_uniforms(ctx.fragment_uniforms, false);

    // textures
    {
        const uint16_t vertex_textures = vertex_program.renderer_data->texture_count;
        const uint16_t fragment_textures = gxm_fragment_program.renderer_data->texture_count;
        for (uint16_t i = 0; i < vertex_textures && i < 16; i++) {
            id<MTLTexture> texture = ctx.vertex_textures[i] ? ctx.vertex_textures[i] : impl.default_texture;
            id<MTLSamplerState> sampler = ctx.vertex_samplers[i] ? ctx.vertex_samplers[i] : impl.default_sampler;
            if (bound.vertex_textures[i] != (__bridge const void *)texture) {
                [encoder setVertexTexture:texture atIndex:i];
                bound.vertex_textures[i] = (__bridge const void *)texture;
            }
            if (bound.vertex_samplers[i] != (__bridge const void *)sampler) {
                [encoder setVertexSamplerState:sampler atIndex:i];
                bound.vertex_samplers[i] = (__bridge const void *)sampler;
            }
        }
        for (uint16_t i = 0; i < fragment_textures && i < 16; i++) {
            id<MTLTexture> texture = ctx.fragment_textures[i] ? ctx.fragment_textures[i] : impl.default_texture;
            id<MTLSamplerState> sampler = ctx.fragment_samplers[i] ? ctx.fragment_samplers[i] : impl.default_sampler;
            if (bound.fragment_textures[i] != (__bridge const void *)texture) {
                [encoder setFragmentTexture:texture atIndex:i];
                bound.fragment_textures[i] = (__bridge const void *)texture;
            }
            if (bound.fragment_samplers[i] != (__bridge const void *)sampler) {
                [encoder setFragmentSamplerState:sampler atIndex:i];
                bound.fragment_samplers[i] = (__bridge const void *)sampler;
            }
        }
        // the mask the fragment programs test (mask updates draw into it instead)
        if (!maskupdate && ctx.mask_texture && bound.mask != (__bridge const void *)ctx.mask_texture) {
            [encoder setFragmentTexture:ctx.mask_texture atIndex:FRAGMENT_MASK_TEXTURE];
            bound.mask = (__bridge const void *)ctx.mask_texture;
        }
    }

    // indices: only the vertex range the draw uses is copied, the indices are rebased on its first
    // vertex (upstream ab107e3a), unless the shader reads the index itself or with instancing
    uint32_t min_index = 0;
    const bool index_used = vertex_program.program.get(mem)->program_flags & SCE_GXM_PROGRAM_FLAG_INDEX_USED;
    if (instance_count == 1 && !index_used) {
        min_index = UINT32_MAX;
        if (index_size == 2) {
            const uint16_t *data = static_cast<const uint16_t *>(index_source);
            for (size_t i = 0; i < count; i++)
                min_index = std::min<uint32_t>(min_index, data[i]);
        } else {
            const uint32_t *data = static_cast<const uint32_t *>(index_source);
            for (size_t i = 0; i < count; i++)
                min_index = std::min<uint32_t>(min_index, data[i]);
        }
        if (min_index == UINT32_MAX)
            min_index = 0;
    }
    const uint32_t index_bytes = static_cast<uint32_t>(count * index_size);
    Allocation index_allocation = impl.transient.allocate(index_bytes, 4);
    if (!index_allocation.data) {
        clear_streams(record);
        return;
    }
    if (min_index != 0) {
        if (index_size == 2) {
            const uint16_t *data = static_cast<const uint16_t *>(index_source);
            uint16_t *out = reinterpret_cast<uint16_t *>(index_allocation.data);
            for (size_t i = 0; i < count; i++)
                out[i] = static_cast<uint16_t>(data[i] - min_index);
        } else {
            const uint32_t *data = static_cast<const uint32_t *>(index_source);
            uint32_t *out = reinterpret_cast<uint32_t *>(index_allocation.data);
            for (size_t i = 0; i < count; i++)
                out[i] = data[i] - min_index;
        }
    } else {
        memcpy(index_allocation.data, index_source, index_bytes);
    }

    // vertex streams (copied: the game's memory is not mapped for the GPU in this renderer)
    const VertexLayout &layout = impl.pipelines.vertex_layout(vertex_program);
    std::array<id<MTLBuffer>, SCE_GXM_MAX_VERTEX_STREAMS> stream_buffers{};
    std::array<uint32_t, SCE_GXM_MAX_VERTEX_STREAMS> stream_offsets{};
    std::array<uint32_t, SCE_GXM_MAX_VERTEX_STREAMS> stream_sizes{};
    for (uint32_t i = 0; i < SCE_GXM_MAX_VERTEX_STREAMS; i++) {
        if (!(layout.used_streams & (1u << i)))
            continue;
        GXMStreamInfo &info = record.vertex_streams[i];
        const uint8_t *stream = info.data ? info.data.get(mem) : nullptr;
        uint32_t stream_size = static_cast<uint32_t>(info.size);
        if (!stream || stream_size == 0) {
            const Allocation empty = impl.transient.allocate(64);
            stream_buffers[i] = empty.buffer;
            stream_offsets[i] = empty.offset;
            stream_sizes[i] = 64;
            continue;
        }
        if (min_index != 0 && i < vertex_program.streams.size()
            && !gxm::is_stream_instancing(static_cast<SceGxmIndexSource>(vertex_program.streams[i].indexSource))) {
            const uint32_t skip = static_cast<uint32_t>(std::min<uint64_t>(static_cast<uint64_t>(min_index) * vertex_program.streams[i].stride, stream_size));
            stream += skip;
            stream_size -= skip;
        }

        const vulkan::MetalStreamLayout &stream_layout = layout.streams[i];
        Allocation allocation;
        if (stream_layout.repack) {
            const std::vector<uint8_t> repacked = vulkan::metal_repack_stream(stream_layout, stream, stream_size);
            allocation = impl.transient.upload(repacked.data(), static_cast<uint32_t>(repacked.size()));
            stream_size = static_cast<uint32_t>(repacked.size());
        } else if (stream_layout.src_stride % 4 != 0 && stream_layout.src_stride != 0) {
            // odd stride: each vertex goes to a stride rounded up to 4
            const uint32_t src_stride = stream_layout.src_stride;
            const uint32_t dst_stride = stream_layout.stride;
            const uint32_t vertices = (stream_size + src_stride - 1) / src_stride;
            allocation = impl.transient.allocate(vertices * dst_stride);
            if (allocation.data) {
                for (uint32_t v = 0; v < vertices; v++) {
                    const uint32_t bytes = std::min(src_stride, stream_size - src_stride * v);
                    memcpy(allocation.data + static_cast<size_t>(v) * dst_stride, stream + static_cast<size_t>(v) * src_stride, bytes);
                }
            }
            stream_size = vertices * dst_stride;
        } else {
            allocation = impl.transient.upload(stream, stream_size);
        }
        stream_buffers[i] = allocation.buffer;
        stream_offsets[i] = allocation.offset;
        stream_sizes[i] = stream_size;

        info.data = nullptr;
        info.size = 0;
    }
    // the same buffer at another offset (the ring, mostly) only needs the offset changed
    const auto bind_vertex_buffer = [&](id<MTLBuffer> buffer, NSUInteger offset, NSUInteger index) {
        if (index < bound.vertex_buffers.size() && bound.vertex_buffers[index] == (__bridge const void *)buffer) {
            if (bound.vertex_offsets[index] != offset) {
                [encoder setVertexBufferOffset:offset atIndex:index];
                bound.vertex_offsets[index] = offset;
            }
            return;
        }
        [encoder setVertexBuffer:buffer offset:offset atIndex:index];
        if (index < bound.vertex_buffers.size()) {
            bound.vertex_buffers[index] = (__bridge const void *)buffer;
            bound.vertex_offsets[index] = offset;
        }
    };
    for (uint32_t i = 0; i < SCE_GXM_MAX_VERTEX_STREAMS; i++) {
        if (stream_buffers[i])
            bind_vertex_buffer(stream_buffers[i], stream_offsets[i], i);
    }
    for (size_t t = 0; t < layout.translated.size(); t++) {
        const VertexLayout::Translated &translated = layout.translated[t];
        const uint32_t s = translated.stream;
        if (stream_buffers[s] && translated.delta < stream_sizes[s]) {
            bind_vertex_buffer(stream_buffers[s], stream_offsets[s] + translated.delta, FIRST_TRANSLATED_BINDING + t);
        } else {
            const Allocation empty = impl.transient.allocate(64);
            bind_vertex_buffer(empty.buffer, empty.offset, FIRST_TRANSLATED_BINDING + t);
        }
    }

    // visibility query: this draw counts its samples into a slot of its own
    if (ctx.pass_counts_samples && ctx.visibility_address && ctx.visibility_index >= 0
        && ctx.visibility_slots.size() < MetalContextImpl::VISIBILITY_SLOTS) {
        const size_t slot = ctx.visibility_slots.size();
        static_cast<uint64_t *>(ctx.visibility_results.contents)[slot] = 0;
        ctx.visibility_slots.push_back({ static_cast<Address>(ctx.visibility_address + ctx.visibility_index * 4), ctx.visibility_increment });
        [encoder setVisibilityResultMode:MTLVisibilityResultModeCounting offset:slot * 8];
    } else if (ctx.pass_counts_samples) {
        [encoder setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0];
    }

    [encoder drawIndexedPrimitives:to_primitive(type)
                        indexCount:count
                         indexType:index_size == 2 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32
                       indexBuffer:index_allocation.buffer
                 indexBufferOffset:index_allocation.offset
                     instanceCount:instance_count
                        baseVertex:base_vertex
                      baseInstance:0];
    clear_streams(record);
}

void set_context(MetalContext &context, MemState &mem, MetalRenderTarget *rt, const FeatureState &features) {
    // the render thread has no autorelease pool of its own: one per call, or Metal's objects pile up
    @autoreleasepool {
        set_context_impl(context, mem, rt, features);
    }
}

void end_scene(MetalContext &context) {
    // the render thread has no autorelease pool of its own: one per call, or Metal's objects pile up
    @autoreleasepool {
        end_scene_impl(context);
    }
}

void draw(MetalContext &context, SceGxmPrimitiveType type, SceGxmIndexFormat format,
    Ptr<void> indices, size_t count, uint32_t instance_count, MemState &mem, const Config &config, int32_t base_vertex) {
    // the render thread has no autorelease pool of its own: one per call, or Metal's objects pile up
    @autoreleasepool {
        draw_impl(context, type, format, indices, count, instance_count, mem, config, base_vertex);
    }
}

} // namespace renderer::metal
