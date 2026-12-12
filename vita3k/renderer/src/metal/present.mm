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

#include <display/state.h>
#include <mem/functions.h>
#include <mem/state.h>
#include <overlay/common_dialog.h>
#include <overlay/display_manager.h>
#include <renderer/display_layout.h>
#include <util/presentation.h>
#include <util/log.h>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace renderer::metal {

// Draws a part of a texture over the whole render area (a strip of 4 vertices)
static const char *present_source = R"(
#include <metal_stdlib>
using namespace metal;

struct Out {
    float4 position [[position]];
    float2 uv;
};

struct Rect {
    float4 uv; // u0 v0 u1 v1
};

vertex Out present_vs(uint vid [[vertex_id]], constant Rect &rect [[buffer(0)]]) {
    const float2 corner = float2((vid & 1) ? 1.0 : 0.0, (vid & 2) ? 1.0 : 0.0);
    Out out;
    out.position = float4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
    out.uv = mix(rect.uv.xy, rect.uv.zw, corner);
    return out;
}

fragment float4 present_fs(Out in [[stage_in]], texture2d<float> picture [[texture(0)]], sampler filter [[sampler(0)]]) {
    return float4(picture.sample(filter, in.uv).rgb, 1.0);
}
)";

static id<MTLRenderPipelineState> make_present_pipeline(id<MTLDevice> device, id<MTLLibrary> library, MTLPixelFormat format) {
    MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.vertexFunction = [library newFunctionWithName:@"present_vs"];
    descriptor.fragmentFunction = [library newFunctionWithName:@"present_fs"];
    descriptor.colorAttachments[0].pixelFormat = format;
    NSError *error = nil;
    id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    if (!pipeline)
        LOG_ERROR("Metal: could not make the presentation pipeline: {}", error ? error.localizedDescription.UTF8String : "unknown error");
    return pipeline;
}

bool Presenter::init(MetalStateImpl &impl) {
    NSError *error = nil;
    id<MTLLibrary> library = [impl.device newLibraryWithSource:[NSString stringWithUTF8String:present_source] options:nil error:&error];
    if (!library) {
        LOG_ERROR("Metal: could not compile the presentation shader: {}", error ? error.localizedDescription.UTF8String : "unknown error");
        return false;
    }
    pipeline = make_present_pipeline(impl.device, library, layer ? layer.pixelFormat : MTLPixelFormatBGRA8Unorm);
    pipeline_rgba = make_present_pipeline(impl.device, library, MTLPixelFormatRGBA8Unorm);

    MTLSamplerDescriptor *sampler = [MTLSamplerDescriptor new];
    sampler.minFilter = MTLSamplerMinMagFilterNearest;
    sampler.magFilter = MTLSamplerMinMagFilterNearest;
    sampler.sAddressMode = MTLSamplerAddressModeClampToEdge;
    sampler.tAddressMode = MTLSamplerAddressModeClampToEdge;
    nearest = [impl.device newSamplerStateWithDescriptor:sampler];
    sampler.minFilter = MTLSamplerMinMagFilterLinear;
    sampler.magFilter = MTLSamplerMinMagFilterLinear;
    linear = [impl.device newSamplerStateWithDescriptor:sampler];

    // at most this many frames are on their way to the screen (the game waits beyond that)
    for (auto &slot : frames_in_flight)
        slot = dispatch_semaphore_create(1);
    screen_slots = std::make_shared<ScreenSlots>();
    // The worker waits for the producer and owns its slot until copy completion.
    // Do not queue the final display copy behind the next frame's guest commands.
    copy_queue = [impl.device newCommandQueueWithMaxCommandBufferCount:screen_count + 1];
    present_queue = dispatch_queue_create("Vita Metal presentation",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    return pipeline && pipeline_rgba && init_overlay_pipeline(impl, layer ? layer.pixelFormat : MTLPixelFormatBGRA8Unorm);
}

std::optional<size_t> Presenter::ScreenSlots::acquire(dispatch_time_t deadline) {
    if (dispatch_semaphore_wait(available, deadline) != 0)
        return std::nullopt;
    // Only the render thread takes slots. Completion handlers only return them.
    const unsigned bit = free_mask.load(std::memory_order_acquire);
    const unsigned index = static_cast<unsigned>(__builtin_ctz(bit));
    free_mask.fetch_and(~(1u << index), std::memory_order_acq_rel);
    return index;
}

void Presenter::ScreenSlots::release(size_t index) {
    free_mask.fetch_or(1u << index, std::memory_order_release);
    dispatch_semaphore_signal(available);
}

void Presenter::ScreenSlots::skip(size_t index, bool generated) {
    presentation::counters().skipped.fetch_add(1, std::memory_order_relaxed);
    if (!generated)
        retry_real_frame.store(true, std::memory_order_relaxed);
    release(index);
}

void Presenter::drain_presentations() {
    if (present_queue)
        dispatch_sync(present_queue, ^{});
    if (copy_queue) {
        id<MTLCommandBuffer> fence = [copy_queue commandBuffer];
        [fence commit];
        [fence waitUntilCompleted];
    }
}

void Presenter::cleanup() {
    frame_gen.reset();
    copy_queue = nil;
    screen_slots.reset();
    screens = {};
    memory_frames = {};
    overlay_vertices = {};
    scalers = {};
    overlay_images.clear();
    overlay_fonts.clear();
    overlay_resources.free_resources();
}

static void draw_picture(id<MTLRenderCommandEncoder> encoder, id<MTLRenderPipelineState> pipeline, id<MTLTexture> texture, id<MTLSamplerState> sampler,
    float u0, float v0, float u1, float v1) {
    [encoder setRenderPipelineState:pipeline];
    const float rect[4] = { u0, v0, u1, v1 };
    [encoder setVertexBytes:rect length:sizeof(rect) atIndex:0];
    [encoder setFragmentTexture:texture atIndex:0];
    [encoder setFragmentSamplerState:sampler atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}

// Shows a finished screen image from the presentation queue: waits there for a drawable, draws the
// image into it and presents it. A plain member function on purpose: the block below must only see
// its own copies (a block made inside a [&] lambda took the lambda's references to the render
// thread's stack, which were gone by the time the queue ran it: the 1-dcb952b crash at boot).
void Presenter::present_async(MetalStateImpl &impl, id<MTLCommandBuffer> producer, size_t slot, bool generated, bool synthetic, double after) {
    id<MTLTexture> screen = screens[slot];
    CAMetalLayer *target_layer = layer;
    id<MTLCommandQueue> target_queue = copy_queue ? copy_queue : impl.queue;
    id<MTLRenderPipelineState> copy_pipeline = pipeline;
    id<MTLSamplerState> copy_nearest = nearest;
    id<MTLSamplerState> copy_linear = linear;
    auto slots = screen_slots;
    dispatch_async(present_queue, ^{
        @autoreleasepool {
            id<CAMetalDrawable> drawable = target_queue && copy_pipeline && screen ? [target_layer nextDrawable] : nil;
            // A skipped drawable still has a producer using the texture. Wait here, off the render
            // thread, and never show the contents of a failed render command buffer.
            [producer waitUntilCompleted];
            if (producer.status == MTLCommandBufferStatusError) {
                LOG_WARN_ONCE("Metal: frame rendering failed (code {}), skipping the picture", producer.error.code);
            }
            id<MTLCommandBuffer> copy = drawable && producer.status == MTLCommandBufferStatusCompleted
                ? [target_queue commandBuffer] : nil;
            if (!copy) {
                slots->skip(slot, generated);
                return;
            }
            copy.label = @"Present";
            id<MTLTexture> target = drawable.texture;
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = target;
            pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> encoder = [copy renderCommandEncoderWithDescriptor:pass];
            if (!encoder) {
                slots->skip(slot, generated);
                return;
            }
            [encoder setViewport:MTLViewport{ 0, 0, static_cast<double>(target.width), static_cast<double>(target.height), 0, 1 }];
            const bool same_size = target.width == screen.width && target.height == screen.height;
            draw_picture(encoder, copy_pipeline, screen, same_size ? copy_nearest : copy_linear, 0.0f, 0.0f, 1.0f, 1.0f);
            [encoder endEncoding];
            [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
                if (shown.presentedTime <= 0)
                    return;
                presentation::counters().shown.fetch_add(1, std::memory_order_relaxed);
                if (synthetic)
                    vulkan::frame_generation_count().fetch_add(1, std::memory_order_relaxed);
                else if (generated)
                    presentation::counters().repeated.fetch_add(1, std::memory_order_relaxed);
            }];
            if (after > 0.0)
                [copy presentDrawable:drawable afterMinimumDuration:after];
            else
                [copy presentDrawable:drawable];
            [copy addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                if (completed.status == MTLCommandBufferStatusCompleted)
                    slots->release(slot);
                else
                    slots->skip(slot, generated);
            }];
            [copy commit];
        }
    });
}

// MetalFX spatial upscaling of the picture to the size it's shown at. nil if it can't be used.
static id<MTLTexture> upscale(MetalStateImpl &impl, id<MTLCommandBuffer> command_buffer, id<MTLTexture> source,
    uint32_t offset_y, uint32_t width, uint32_t height, uint32_t out_w, uint32_t out_h, bool generated) {
    Presenter &presenter = impl.presenter;
    SpatialScaler &entry = presenter.scalers[generated ? 1 : 0];
    if (presenter.metalfx_failed || out_w <= width || out_h <= height || out_w > 16384 || out_h > 16384)
        return nil;
    if (@available(iOS 16.0, macOS 13.0, *)) {
        if (![MTLFXSpatialScalerDescriptor supportsDevice:impl.device]) {
            presenter.metalfx_failed = true;
            LOG_INFO("Metal: MetalFX is not available on this GPU");
            return nil;
        }
        const bool same_size = entry.scaler_in_w == width && entry.scaler_in_h == height
            && entry.scaler_out_w == out_w && entry.scaler_out_h == out_h;
        if (same_size && entry.retry_after) {
            --entry.retry_after;
            return nil;
        }
        if (entry.scaler_in_w != width || entry.scaler_in_h != height
            || entry.scaler_out_w != out_w || entry.scaler_out_h != out_h || !entry.scaler) {
            entry.retry_after = 0;
            MTLFXSpatialScalerDescriptor *descriptor = [MTLFXSpatialScalerDescriptor new];
            descriptor.inputWidth = width;
            descriptor.inputHeight = height;
            descriptor.outputWidth = out_w;
            descriptor.outputHeight = out_h;
            descriptor.colorTextureFormat = MTLPixelFormatRGBA8Unorm;
            descriptor.outputTextureFormat = MTLPixelFormatRGBA8Unorm;
            descriptor.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
            entry.scaler_in_w = width;
            entry.scaler_in_h = height;
            entry.scaler_out_w = out_w;
            entry.scaler_out_h = out_h;
            entry.scaler_input = nil;
            entry.scaler_output = nil;
            entry.scaler = [descriptor newSpatialScalerWithDevice:impl.device];
            if (!entry.scaler) {
                entry.retry_after = 300;
                LOG_WARN("Metal: MetalFX refused a {}x{} to {}x{} scaler", width, height, out_w, out_h);
                return nil;
            }
            MTLTextureDescriptor *output = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:out_w height:out_h mipmapped:NO];
            output.usage = entry.scaler.outputTextureUsage | MTLTextureUsageShaderRead;
            output.storageMode = MTLStorageModePrivate;
            entry.scaler_output = [impl.device newTextureWithDescriptor:output];
            if (!entry.scaler_output) {
                entry.retry_after = 60;
                entry.scaler = nil;
                return nil;
            }
            LOG_INFO("Metal: MetalFX upscaling {}x{} to {}x{}", width, height, out_w, out_h);
        }

        if (!entry.scaler)
            return nil;

        id<MTLTexture> input = source;
        const MTLTextureUsage required = entry.scaler.colorTextureUsage;
        const MTLTextureSwizzleChannels swizzle = source.swizzle;
        const bool rgba = swizzle.red == MTLTextureSwizzleRed && swizzle.green == MTLTextureSwizzleGreen
            && swizzle.blue == MTLTextureSwizzleBlue && swizzle.alpha == MTLTextureSwizzleAlpha;
        if (offset_y || source.width != width || source.height != height || source.pixelFormat != MTLPixelFormatRGBA8Unorm
            || (source.usage & required) != required || !rgba) {
            if (!entry.scaler_input) {
                MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:width height:height mipmapped:NO];
                descriptor.usage = required | MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
                descriptor.storageMode = MTLStorageModePrivate;
                entry.scaler_input = [impl.device newTextureWithDescriptor:descriptor];
                if (!entry.scaler_input) {
                    entry.retry_after = 60;
                    return nil;
                }
            }

            // Crop or normalize the format and swizzle only when MetalFX requires it.
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = entry.scaler_input;
            pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> encoder = [command_buffer renderCommandEncoderWithDescriptor:pass];
            if (!encoder)
                return nil;
            const float tw = static_cast<float>(source.width), th = static_cast<float>(source.height);
            draw_picture(encoder, presenter.pipeline_rgba, source, presenter.nearest, 0.0f, offset_y / th, width / tw, (offset_y + height) / th);
            [encoder endEncoding];
            input = entry.scaler_input;
        }

        entry.scaler.colorTexture = input;
        entry.scaler.outputTexture = entry.scaler_output;
        entry.scaler.inputContentWidth = width;
        entry.scaler.inputContentHeight = height;
        [entry.scaler encodeToCommandBuffer:command_buffer];
        return entry.scaler_output;
    }
    return nil;
}

static const uint32_t *guest_picture(const DisplayFrameInfo &frame, MemState &mem) {
    if (!frame.base || frame.image_size.x <= 0 || frame.image_size.y <= 0
        || frame.pixelformat != SCE_DISPLAY_PIXELFORMAT_A8B8G8R8 || frame.pitch < static_cast<uint32_t>(frame.image_size.x))
        return nullptr;
    const uint64_t bytes = (uint64_t(frame.pitch) * (frame.image_size.y - 1) + frame.image_size.x) * sizeof(uint32_t);
    if (!is_valid_addr_range_size(mem, frame.base.address(), bytes))
        return nullptr;
    return static_cast<const uint32_t *>(frame.base.get(mem));
}

static void present_frame_impl(MetalState &state, DisplayState &display, MemState &mem) {
    MetalStateImpl &impl = *state.impl;
    Presenter &presenter = impl.presenter;
    if (!presenter.layer || !presenter.pipeline || !presenter.screen_slots || !presenter.present_queue)
        return;

    DisplayFrameInfo frame;
    // when the game's frame was handed over (frame generation paces itself on these)
    std::chrono::steady_clock::time_point source_time{};
    {
        std::lock_guard<std::mutex> guard(display.display_info_mutex);
        frame = display.next_rendered_frame;
        if (state.should_display.exchange(false, std::memory_order_relaxed))
            source_time = display.frame_ready_at;
    }
    state.update_overlays();
    bool has_overlays = false;
    bool dialog_visible = false;
    if (state.overlay_manager) {
        const std::shared_lock lock(*state.overlay_manager);
        has_overlays = state.overlay_manager->has_visible();
        dialog_visible = has_overlays && state.overlay_manager->get<overlay::common_dialog_overlay>() != nullptr;
    }
    if (!frame.base && !has_overlays && !presenter.drew_overlay)
        return;

    // the picture fills the drawable of the game's window
    const int drawable_w = state.frame ? state.frame->drawable_width() : 0;
    const int drawable_h = state.frame ? state.frame->drawable_height() : 0;
    if (drawable_w <= 0 || drawable_h <= 0)
        return;
    const CGSize size = presenter.layer.drawableSize;
    const bool resized = static_cast<int>(size.width) != drawable_w || static_cast<int>(size.height) != drawable_h;
    if (resized)
        presenter.layer.drawableSize = CGSizeMake(drawable_w, drawable_h);
    const auto now = std::chrono::steady_clock::now();
    const bool new_source = source_time != std::chrono::steady_clock::time_point{};
    const bool retry = presenter.screen_slots->retry_real_frame.load(std::memory_order_relaxed);
    const auto redraw_interval = std::chrono::milliseconds(has_overlays || !state.context || retry ? 16 : 250);
    if (!new_source && !resized && !presenter.needs_redraw && has_overlays == presenter.drew_overlay
        && now - presenter.last_present < redraw_interval)
        return;
    // Keep the new image eligible if a resize or an unavailable layer interrupts presentation.
    presenter.screen_slots->retry_real_frame.exchange(false, std::memory_order_relaxed);
    presenter.needs_redraw = true;

    // where the picture goes (and where touches land), as the Vulkan renderer places it
    const float fb_w = static_cast<float>(drawable_w);
    const float fb_h = static_cast<float>(drawable_h);
    display.viewport_drawable_w = drawable_w;
    display.viewport_drawable_h = drawable_h;
    {
        const float window_aspect = fb_w / fb_h;
        constexpr float vita_aspect = static_cast<float>(DEFAULT_RES_WIDTH) / DEFAULT_RES_HEIGHT;
        const bool pixel_perfect = state.fullscreen_hd_res_pixel_perfect && state.fullscreen
            && !(drawable_w % DEFAULT_RES_WIDTH) && !(drawable_h % (DEFAULT_RES_HEIGHT - 4));
        state.widescreen_x_scale = (state.widescreen_hack && !pixel_perfect && window_aspect > vita_aspect) ? vita_aspect / window_aspect : 1.0f;
        if ((state.stretch_the_display_area || state.widescreen_x_scale < 1.0f) && !pixel_perfect && can_stretch(fb_w, fb_h)) {
            display.viewport_x = 0.0f;
            display.viewport_y = 0.0f;
            display.viewport_w = fb_w;
            display.viewport_h = fb_h;
        } else if (window_aspect > vita_aspect && !pixel_perfect) {
            display.viewport_w = fb_h * vita_aspect;
            display.viewport_h = fb_h;
            display.viewport_x = (fb_w - display.viewport_w) / 2.0f;
            display.viewport_y = 0.0f;
        } else {
            display.viewport_w = fb_w;
            display.viewport_h = fb_w / vita_aspect;
            display.viewport_x = 0.0f;
            display.viewport_y = tall_window_y(fb_h, display.viewport_h);
        }
    }

    // not too far ahead of the screen
    dispatch_semaphore_t semaphore = presenter.frames_in_flight[presenter.next_upload];
    const auto upload_wait_start = std::chrono::steady_clock::now();
    const long upload_timed_out = dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC));
    presentation::counters().wait_ns.fetch_add(
        std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now() - upload_wait_start).count(), std::memory_order_relaxed);
    if (upload_timed_out) {
        presentation::counters().skipped.fetch_add(1, std::memory_order_relaxed);
        LOG_WARN_ONCE("Metal: the screen did not take a frame for 250 ms, skipping one");
        return;
    }
    presenter.overlay_vertices[presenter.next_upload].used = 0;

    id<MTLCommandBuffer> command_buffer = [impl.queue commandBuffer];
    if (!command_buffer) {
        dispatch_semaphore_signal(semaphore);
        return;
    }
    command_buffer.label = @"Present";

    // the picture: a surface the GPU drew, or the frame in guest memory
    uint32_t width = static_cast<uint32_t>(frame.image_size.x * state.res_multiplier);
    uint32_t height = static_cast<uint32_t>(frame.image_size.y * state.res_multiplier);
    uint32_t offset_y = 0;
    id<MTLTexture> source = frame.base
        ? impl.surfaces.retrieve_for_presentation(frame.base.address(), frame.pitch, width, height, offset_y) : nil;
    if (const uint32_t *pixels = source ? nullptr : guest_picture(frame, mem)) {
        width = static_cast<uint32_t>(frame.image_size.x);
        height = static_cast<uint32_t>(frame.image_size.y);
        offset_y = 0;
        auto &upload = presenter.memory_frames[presenter.next_upload];
        if (!upload || upload.width != width || upload.height != height) {
            MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:width height:height mipmapped:NO];
            descriptor.usage = MTLTextureUsageShaderRead;
            descriptor.storageMode = MTLStorageModeShared;
            upload = [impl.device newTextureWithDescriptor:descriptor];
        }
        if (upload) {
            [upload replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:pixels bytesPerRow:static_cast<NSUInteger>(frame.pitch) * 4];
            source = upload;
        }
    }
    if (!source && !has_overlays && !presenter.drew_overlay) {
        dispatch_semaphore_signal(semaphore);
        return;
    }
    // Reserve a picture for the game before spending any queue space on generated frames.
    const auto wait_start = std::chrono::steady_clock::now();
    const auto real_slot = presenter.screen_slots->acquire(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC));
    presentation::counters().wait_ns.fetch_add(
        std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now() - wait_start).count(), std::memory_order_relaxed);
    if (!real_slot) {
        dispatch_semaphore_signal(semaphore);
        presentation::counters().skipped.fetch_add(1, std::memory_order_relaxed);
        return;
    }

    // Some games boot through short-lived software and render-target sizes. Show those frames
    // directly and allow the expensive scaler and interpolation histories to follow a settled size.
    if (source && (width != presenter.source_width || height != presenter.source_height)) {
        presenter.source_width = width;
        presenter.source_height = height;
        presenter.source_frames = 0;
        if (presenter.frame_gen)
            presenter.frame_gen->reset();
    }
    if (source && new_source && presenter.source_frames < 3)
        ++presenter.source_frames;
    const bool source_settled = presenter.source_frames >= 3;

    const uint32_t out_w = static_cast<uint32_t>(std::lround(display.viewport_w));
    const uint32_t out_h = static_cast<uint32_t>(std::lround(display.viewport_h));
    const bool smooth = presenter.filter != "Nearest";
    // During rotation or interactive resizing, use the normal sampler until the
    // viewport settles instead of constructing a new MetalFX scaler every frame.
    if (presenter.output_width != out_w || presenter.output_height != out_h) {
        presenter.output_width = out_w;
        presenter.output_height = out_h;
        presenter.output_frames = 0;
    }
    if (presenter.output_frames < 3)
        ++presenter.output_frames;
    const bool booting = presenter.boot_frames_remaining != 0;
    if (booting && source && new_source)
        --presenter.boot_frames_remaining;
    const bool metalfx = !booting && source_settled && presenter.output_frames >= 3 && presenter.filter == "MetalFX";
    if (presenter.output_frames == 3 && (out_w <= width || out_h <= height) && source_settled && source && presenter.scalers[0].scaler)
        presenter.scalers = {};

    // Frame generation: in-between frames made from the last two, shown before this one
    std::array<id<MTLTexture>, MetalFrameGenerator::max_generated> between{};
    unsigned slots = 0;
    bool interpolated = false;
    const unsigned refresh_hz = std::clamp(presentation::refresh_hz().load(std::memory_order_relaxed), 60u, 120u);
    const unsigned target_hz = presentation::metal_target_hz().load(std::memory_order_relaxed);
    // Keep interactive dialog redraws independent from the game's motion history.
    const bool generation_enabled = vulkan::frame_generation_enabled().load(std::memory_order_relaxed)
        && !presentation::low_latency().load(std::memory_order_relaxed);
    const bool generation_on = !booting && !dialog_visible && generation_enabled;
    const bool sixty_output = std::min(target_hz ? target_hz : refresh_hz, refresh_hz) == 60;
    const bool allowed = source_time != std::chrono::steady_clock::time_point{} && source_time > presenter.last_source_time;
    if (source && generation_on && !presenter.frame_gen)
        presenter.frame_gen = std::make_unique<MetalFrameGenerator>(impl);
    if (source && source_settled && generation_on && allowed) {
        if (presenter.frame_gen->ready()) {
            presenter.last_source_time = source_time;
            slots = presenter.frame_gen->new_frame(source_time, refresh_hz, target_hz);
            between = presenter.frame_gen->record(command_buffer, source, offset_y, width, height, slots, interpolated);
        }
    } else if (presenter.frame_gen && (!generation_on || allowed)) {
        if (!generation_enabled)
            presenter.frame_gen->release_images();
        else
            presenter.frame_gen->reset();
    }

    // Use at most one physical refresh for pacing. Basing this delay on a stalled guest feeds the
    // renderer's own back pressure back into the next guest frame and can settle at half speed.
    const double phase_duration = 0.92 / (target_hz == 60 ? 60 : refresh_hz);
    bool submitted_extra = false;
    id<MTLTexture> previous_generated = nil;
    id<MTLTexture> previous_upscaled = nil;
    // Each picture is drawn into a screen-sized image of the presenter's own; the presentation queue
    // then waits for a drawable, copies the image into it and presents it. Waiting for drawables on
    // the render thread held up the game's draws for most of each frame (the log's "waited 950 ms/s").
    struct PendingPresent {
        size_t slot;
        bool generated;
        bool synthetic;
    };
    std::optional<PendingPresent> pending;
    const auto show = [&](id<MTLTexture> texture, uint32_t part_y, uint32_t part_w, uint32_t part_h, bool generated, unsigned phase = 0) {
        // Never delay the reserved game picture for an optional interpolation phase.
        const auto slot = generated ? presenter.screen_slots->acquire(DISPATCH_TIME_NOW) : real_slot;
        if (!slot)
            return false;
        __strong id<MTLTexture> &screen = presenter.screens[*slot];
        if (!screen || screen.width != static_cast<NSUInteger>(drawable_w) || screen.height != static_cast<NSUInteger>(drawable_h)) {
            MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:presenter.layer.pixelFormat
                                                                                                  width:drawable_w
                                                                                                 height:drawable_h
                                                                                              mipmapped:NO];
            descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            descriptor.storageMode = MTLStorageModePrivate;
            screen = [impl.device newTextureWithDescriptor:descriptor];
        }
        if (!screen) {
            presenter.screen_slots->release(*slot);
            presentation::counters().skipped.fetch_add(1, std::memory_order_relaxed);
            return false;
        }

        if (generated && interpolated && !presenter.frame_gen->synthesize(command_buffer, phase, slots)) {
            presenter.screen_slots->release(*slot);
            return false;
        }
        id<MTLTexture> picture = texture;
        float u0 = 0.0f, v0 = 0.0f, u1 = 1.0f, v1 = 1.0f;
        if (texture) {
            v0 = static_cast<float>(part_y) / texture.height;
            u1 = static_cast<float>(part_w) / texture.width;
            v1 = static_cast<float>(part_y + part_h) / texture.height;
        }
        // Keep MetalFX on the guest frames. On the 60 Hz path, sample synthetic
        // midpoints directly rather than running a second full-display scaler.
        if (texture && metalfx && !(generated && interpolated && sixty_output)) {
            const bool different_size = generated && (part_w != width || part_h != height);
            // A repeated frame is the unmodified current history image. Reuse its
            // MetalFX result for the real frame on the same ordered render queue.
            const bool current_history = !generated && previous_generated && part_w == previous_generated.width && part_h == previous_generated.height;
            const bool reuse = !interpolated && previous_upscaled && (texture == previous_generated || current_history);
            id<MTLTexture> upscaled = reuse ? previous_upscaled
                : upscale(impl, command_buffer, texture, part_y, part_w, part_h, out_w, out_h, different_size);
            if (generated) {
                previous_generated = texture;
                previous_upscaled = upscaled;
            }
            if (upscaled) {
                picture = upscaled;
                u0 = 0.0f;
                v0 = 0.0f;
                u1 = 1.0f;
                v1 = 1.0f;
            }
        }

        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = screen;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> encoder = [command_buffer renderCommandEncoderWithDescriptor:pass];
        if (!encoder) {
            presenter.screen_slots->release(*slot);
            presentation::counters().skipped.fetch_add(1, std::memory_order_relaxed);
            return false;
        }
        [encoder setViewport:MTLViewport{ display.viewport_x, display.viewport_y, display.viewport_w, display.viewport_h, 0, 1 }];
        if (picture)
            draw_picture(encoder, presenter.pipeline, picture, smooth ? presenter.linear : presenter.nearest, u0, v0, u1, v1);
        if (state.overlay_manager && (has_overlays || presenter.drew_overlay))
            draw_overlays(impl, encoder, *state.overlay_manager, display);
        [encoder endEncoding];

        pending = PendingPresent{ *slot, generated, generated && interpolated };
        return true;
    };

    // Commits the pictures' command buffer, then hands them to the presentation queue (in this
    // order: the queue's copy runs after the picture on the GPU)
    const auto submit = [&](id<MTLCommandBuffer> buffer) {
        [buffer commit];
        if (pending)
            presenter.present_async(impl, buffer, pending->slot, pending->generated, pending->synthetic, (pending->generated || submitted_extra) ? phase_duration : 0.0);
        pending.reset();
    };

    for (unsigned i = 0; i < slots; ++i) {
        if (!between[i])
            break;
        id<MTLCommandBuffer> next = [impl.queue commandBuffer];
        if (!next)
            break;
        bool shown;
        @autoreleasepool {
            shown = show(between[i], 0, presenter.frame_gen->width(), presenter.frame_gen->height(), true, i);
        }
        if (!shown)
            break;
        // Submit before the next picture so a full pool of screens can make progress
        submit(command_buffer);
        submitted_extra = true;
        command_buffer = next;
    }
    @autoreleasepool {
        if (show(source, offset_y, width, height, false)) {
            presenter.needs_redraw = false;
            presenter.drew_overlay = has_overlays;
            presenter.last_present = now;
            if (!has_overlays)
                presenter.overlay_images.clear();
        }
    }
    presenter.next_upload = (presenter.next_upload + 1) % Presenter::max_in_flight;

    [command_buffer addCompletedHandler:^(id<MTLCommandBuffer>) {
        dispatch_semaphore_signal(semaphore);
    }];
    submit(command_buffer);
}

static std::vector<uint32_t> dump_picture_impl(MetalState &state, DisplayState &display, uint32_t &width, uint32_t &height) {
    MetalStateImpl &impl = *state.impl;
    DisplayFrameInfo frame;
    {
        std::lock_guard<std::mutex> guard(display.display_info_mutex);
        frame = display.next_rendered_frame;
    }
    width = height = 0;
    if (!frame.base || frame.image_size.x <= 0 || frame.image_size.y <= 0 || frame.pitch < static_cast<uint32_t>(frame.image_size.x))
        return {};
    width = static_cast<uint32_t>(frame.image_size.x * state.res_multiplier);
    height = static_cast<uint32_t>(frame.image_size.y * state.res_multiplier);
    uint32_t offset_y = 0;
    id<MTLTexture> source = impl.surfaces.retrieve_for_presentation(frame.base.address(), frame.pitch, width, height, offset_y);
    if (!source) {
        // Software display buffers and the first picture after a restore live in guest RAM.
        const uint32_t *guest = state.mem ? guest_picture(frame, *state.mem) : nullptr;
        if (!guest)
            return {};
        const uint32_t native_w = frame.image_size.x, native_h = frame.image_size.y;
        std::vector<uint32_t> pixels(static_cast<size_t>(native_w) * native_h);
        for (uint32_t y = 0; y < native_h; ++y)
            std::memcpy(pixels.data() + static_cast<size_t>(y) * native_w, guest + static_cast<size_t>(y) * frame.pitch, native_w * sizeof(uint32_t));
        width = native_w;
        height = native_h;
        return pixels;
    }
    if (!impl.presenter.pipeline_rgba || width == 0 || height == 0)
        return {};

    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:width height:height mipmapped:NO];
    descriptor.usage = MTLTextureUsageRenderTarget;
    descriptor.storageMode = MTLStorageModeShared;
    id<MTLTexture> target = [impl.device newTextureWithDescriptor:descriptor];
    if (!target)
        return {};

    id<MTLCommandBuffer> command_buffer = [impl.queue commandBuffer];
    if (!command_buffer)
        return {};
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [command_buffer renderCommandEncoderWithDescriptor:pass];
    if (!encoder)
        return {};
    const float tw = static_cast<float>(source.width), th = static_cast<float>(source.height);
    draw_picture(encoder, impl.presenter.pipeline_rgba, source, impl.presenter.nearest, 0.0f, offset_y / th, width / tw, (offset_y + height) / th);
    [encoder endEncoding];
    [command_buffer commit];
    [command_buffer waitUntilCompleted];
    if (command_buffer.status != MTLCommandBufferStatusCompleted)
        return {};

    std::vector<uint32_t> pixels(static_cast<size_t>(width) * height);
    [target getBytes:pixels.data() bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
    return pixels;
}

void present_frame(MetalState &state, DisplayState &display, MemState &mem) {
    // the render thread has no autorelease pool of its own: one per call, or Metal's objects pile up
    @autoreleasepool {
        present_frame_impl(state, display, mem);
    }
}

std::vector<uint32_t> dump_picture(MetalState &state, DisplayState &display, uint32_t &width, uint32_t &height) {
    // the render thread has no autorelease pool of its own: one per call, or Metal's objects pile up
    @autoreleasepool {
        return dump_picture_impl(state, display, width, height);
    }
}

} // namespace renderer::metal
