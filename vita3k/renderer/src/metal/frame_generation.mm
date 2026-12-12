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

// Vita Metal interpolation. Native block matching and midpoint synthesis with
// the shared SPIRV-Cross compute shaders available as a compatibility path.

#include "metal_impl.h"
#include "msl_translate.h"

#include <util/log.h>

#include <algorithm>
#include <cmath>
#include <fstream>
#include <iterator>

namespace renderer::metal {

namespace {

// the push constants of the fg_*.comp shaders
struct Params {
    int32_t src_offset[2];
    int32_t src_size[2];
    int32_t tex_size[2];
    int32_t dst_size[2];
    float p[4];
};
static_assert(sizeof(Params) == 48);

constexpr uint32_t group = 8;
constexpr uint32_t analysis_width = 240;
constexpr float coarse_radius = 8.0f;
constexpr float fine_radius = 2.0f;
constexpr float motion_cost = 0.002f;
constexpr float trust_from = 0.04f;
constexpr float trust_until = 0.12f;
constexpr double min_interval_ms = 22.0;
constexpr double max_interval_ms = 66.0;
constexpr int frames_to_start = 4;
constexpr int frames_to_stop = 20;

uint32_t blocks(uint32_t size) {
    return std::max(1u, (size + 3) / 4);
}

std::vector<uint32_t> read_spirv(const fs::path &path) {
    std::ifstream file(path, std::ios::binary);
    if (!file)
        return {};
    std::vector<char> bytes((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
    if (bytes.empty() || bytes.size() % sizeof(uint32_t))
        return {};
    std::vector<uint32_t> words(bytes.size() / sizeof(uint32_t));
    memcpy(words.data(), bytes.data(), words.size() * 4);
    return words;
}

// A workgroup covers 32x32 luma texels. Cache the older image once, including
// the 18-texel search halo and a guard for the subpixel fit. No device reads
// in the candidate loop. The translated kernels remain the fallback.
static const char *vita_motion_source = R"msl(
#include <metal_stdlib>
using namespace metal;

struct MotionParams {
    int2 origin, src, tex, dst;
    float4 p;
};

inline float score(threadgroup const half *tile, int index, thread const half4 *blockRows) {
    float sum = 0.0f;
    for (int y = 0; y < 4; ++y) {
        int i = index + 72 * y;
        half4 row = half4(tile[i], tile[i + 1], tile[i + 2], tile[i + 3]);
        sum += dot(float4(abs(row - blockRows[y])), float4(0.0625f));
    }
    return sum;
}

inline float refine(float minusCost, float centerCost, float plusCost) {
    float curve = minusCost + plusCost - 2.0f * centerCost;
    if (curve <= 0.001f || centerCost > min(minusCost, plusCost))
        return 0.0f;
    return clamp(0.5f * (minusCost - plusCost) / curve, -0.5f, 0.5f);
}

kernel void vita_match(texture2d<half, access::read> older [[texture(0)]],
                       texture2d<half, access::read> newer [[texture(1)]],
                       texture2d<half, access::read> parent [[texture(2)]],
                       texture2d<half, access::write> dst [[texture(3)]],
                       constant MotionParams &pc [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]],
                       uint2 tid [[thread_position_in_threadgroup]]) {
    threadgroup half tile[72 * 72];
    int2 base = int2(gid - tid) * 4 - 20;
    for (int i = int(tid.y * 8 + tid.x); i < 72 * 72; i += 64) {
        int2 pixel = clamp(base + int2(i % 72, i / 72), int2(0), pc.src - 1);
        tile[i] = older.read(uint2(pixel)).r;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (any(int2(gid) >= pc.dst))
        return;

    int2 origin = int2(gid) * 4;
    int home = (int(tid.y) * 4 + 20) * 72 + int(tid.x) * 4 + 20;
    half4 blockRows[4];
    for (int y = 0; y < 4; ++y) {
        half4 row;
        for (int x = 0; x < 4; ++x)
            row[x] = newer.read(uint2(min(origin + int2(x, y), pc.src - 1))).r;
        blockRows[y] = row;
    }
    float sad = score(tile, home, blockRows);
    float best = sad;
    int2 shift = int2(0);
    bool fine = pc.p.y > 0.5f;
    // Every nonzero integer displacement pays at least the one-pixel penalty.
    if (best > pc.p.z) {
        int2 centers[6];
        centers[0] = int2(0);
        int count = 1;
        if (fine) {
            int2 limit = int2(parent.get_width(), parent.get_height()) - 1;
            const int2 neighbors[5] = {int2(0), int2(1,0), int2(-1,0), int2(0,1), int2(0,-1)};
            for (int i = 0; i < 5; ++i) {
                int2 pt = clamp(int2(gid) / 2 + neighbors[i], int2(0), limit);
                int2 center = clamp(int2(round(float2(parent.read(uint2(pt)).xy) * 2.0f)), int2(-16), int2(16));
                bool seen = false;
                for (int j = 0; j < count; ++j)
                    seen = seen || all(centers[j] == center);
                if (!seen)
                    centers[count++] = center;
            }
        }
        int radius = min(int(pc.p.x), fine ? 2 : 8);
        for (int c = 0; c < count; ++c) {
            for (int y = -radius; y <= radius; ++y) {
                for (int x = -radius; x <= radius; ++x) {
                    int2 v = centers[c] + int2(x,y);
                    float penalty = pc.p.z * length(float2(v));
                    if (penalty >= best || all(v == int2(0)))
                        continue;
                    float cost = score(tile, home + v.x + 72 * v.y, blockRows);
                    if (cost + penalty < best) {
                        best = cost + penalty;
                        sad = cost;
                        shift = v;
                    }
                }
            }
        }
    }
    float2 flow = float2(shift);
    if (fine && sad > 0.001f && sad < 0.12f) {
        int i = home + shift.x + 72 * shift.y;
        flow.x += refine(score(tile, i - 1, blockRows), sad, score(tile, i + 1, blockRows));
        flow.y += refine(score(tile, i - 72, blockRows), sad, score(tile, i + 72, blockRows));
    }
    dst.write(half4(half2(flow), half(sad), 0.0h), gid);
}

// The vector field lives on the newer frame. Reproject it to the midpoint,
// rejecting unreliable matches, disocclusions and motion across fixed UI.
kernel void vita_midpoint(texture2d<float> older [[texture(0)]],
                          texture2d<float> newer [[texture(1)]],
                          texture2d<float> field [[texture(2)]],
                          texture2d<float, access::write> dst [[texture(3)]],
                          constant MotionParams &pc [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (any(int2(gid) >= pc.dst))
        return;
    constexpr sampler linearFilter(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(pc.dst);
    float3 current = newer.sample(linearFilter, uv).rgb;
    float3 m = field.sample(linearFilter, uv).xyz;
    if (m.z >= pc.p.w || dot(m.xy, m.xy) < 0.0001f) {
        dst.write(float4(current, 1.0f), gid);
        return;
    }
    float2 halfStep = 0.5f / pc.p.xy;
    float3 projected = field.sample(linearFilter, uv - m.xy * halfStep).xyz;
    float2 delta = projected.xy * halfStep;
    float2 edge = min(uv, 1.0f - uv);
    if (any(abs(delta) > edge) || projected.z >= pc.p.w) {
        dst.write(float4(current, 1.0f), gid);
        return;
    }
    float3 a = older.sample(linearFilter, uv + delta).rgb;
    float3 b = newer.sample(linearFilter, uv - delta).rgb;
    float3 previous = older.sample(linearFilter, uv).rgb;
    float agreement = 1.0f - smoothstep(0.08f, 0.30f, length(a - b));
    float trust = 1.0f - smoothstep(pc.p.z, pc.p.w, max(m.z, projected.z));
    float consistency = 1.0f - smoothstep(1.0f, 4.0f, length(m.xy - projected.xy));
    float3 midpoint = (a + b) * 0.5f;
    float fixedPixel = (1.0f - smoothstep(0.005f, 0.035f, length(previous - current)))
                     * smoothstep(0.05f, 0.20f, length(midpoint - current));
    float weight = agreement * trust * consistency * (1.0f - fixedPixel);
    dst.write(float4(mix(current, midpoint, weight), 1.0f), gid);
}
)msl";

static id<MTLComputePipelineState> native_kernel(id<MTLDevice> device, id<MTLLibrary> library, NSString *name) {
    id<MTLFunction> function = [library newFunctionWithName:name];
    if (!function)
        return nil;
    NSError *error = nil;
    id<MTLComputePipelineState> result = [device newComputePipelineStateWithFunction:function error:&error];
    if (!result || result.maxTotalThreadsPerThreadgroup < group * group) {
        LOG_WARN("Metal: unable to use {}: {}", name.UTF8String, error ? error.localizedDescription.UTF8String : "threadgroup limit");
        return nil;
    }
    return result;
}

} // namespace

id<MTLComputePipelineState> MetalFrameGenerator::make_kernel(const char *name) {
    const fs::path path = impl.state.static_assets / "shaders-builtin/vulkan" / name;
    const MslShader msl = translate_compute_to_msl(read_spirv(path));
    if (!msl.error.empty()) {
        LOG_ERROR("Frame generation (Metal): {}: {}", name, msl.error);
        return nil;
    }
    NSError *error = nil;
    id<MTLLibrary> library = [impl.device newLibraryWithSource:[NSString stringWithUTF8String:msl.source.c_str()] options:nil error:&error];
    if (!library) {
        LOG_ERROR("Frame generation (Metal): {} does not compile: {}", name, error ? error.localizedDescription.UTF8String : "");
        return nil;
    }
    id<MTLFunction> function = [library newFunctionWithName:[NSString stringWithUTF8String:msl.entry.c_str()]];
    if (!function)
        return nil;
    id<MTLComputePipelineState> pipeline = [impl.device newComputePipelineStateWithFunction:function error:&error];
    if (!pipeline)
        LOG_ERROR("Frame generation (Metal): {} pipeline failed: {}", name, error ? error.localizedDescription.UTF8String : "");
    return pipeline;
}

MetalFrameGenerator::MetalFrameGenerator(MetalStateImpl &impl)
    : impl(impl) {
    // Keep the first real frames flowing during shader translation and compilation.
    dispatch_group_async(warmup, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            this->compile_kernels();
        }
    });
}

MetalFrameGenerator::~MetalFrameGenerator() {
    dispatch_group_wait(warmup, DISPATCH_TIME_FOREVER);
}

void MetalFrameGenerator::compile_kernels() {
    NSError *error = nil;
    NSURL *compiled = [[NSBundle mainBundle] URLForResource:@"VitaMotion" withExtension:@"metallib"];
    id<MTLLibrary> library = compiled ? [impl.device newLibraryWithURL:compiled error:&error] : nil;
    if (!library)
        library = [impl.device newLibraryWithSource:[NSString stringWithUTF8String:vita_motion_source] options:nil error:&error];
    if (library) {
        motion = native_kernel(impl.device, library, @"vita_match");
        midpoint = native_kernel(impl.device, library, @"vita_midpoint");
    } else {
        LOG_WARN("Metal: using translated motion kernels: {}", error ? error.localizedDescription.UTF8String : "no library");
    }
    prepare = make_kernel("fg_prepare.comp.spv");
    luma = make_kernel("fg_luma.comp.spv");
    if (!motion)
        motion = make_kernel("fg_motion.comp.spv");
    smooth = make_kernel("fg_smooth.comp.spv");
    synth = make_kernel("fg_synth.comp.spv");
    if (!prepare || !luma || !motion || !smooth || !synth) {
        LOG_ERROR("Frame generation (Metal): stays off");
        return;
    }
    diff = make_kernel("fg_diff.comp.spv");
    if (diff)
        diff_buffer = [impl.device newBufferWithLength:16 options:MTLResourceStorageModeShared];
    if (!diff_buffer)
        diff = nil;

    MTLSamplerDescriptor *descriptor = [MTLSamplerDescriptor new];
    descriptor.minFilter = MTLSamplerMinMagFilterLinear;
    descriptor.magFilter = MTLSamplerMinMagFilterLinear;
    descriptor.sAddressMode = MTLSamplerAddressModeClampToEdge;
    descriptor.tAddressMode = MTLSamplerAddressModeClampToEdge;
    sampler = [impl.device newSamplerStateWithDescriptor:descriptor];
    ok = sampler != nil;
    LOG_INFO("Frame generation ready (Metal){}", diff ? "" : " (without still-picture detection)");
}

id<MTLTexture> MetalFrameGenerator::make_image(uint32_t w, uint32_t h, MTLPixelFormat format) {
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:std::max(1u, w) height:std::max(1u, h) mipmapped:NO];
    descriptor.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    descriptor.storageMode = MTLStorageModePrivate;
    return [impl.device newTextureWithDescriptor:descriptor];
}

void MetalFrameGenerator::create_images(uint32_t w, uint32_t h) {
    hist_w = w;
    hist_h = h;
    l1_w = std::min(w, analysis_width);
    l1_h = std::max(1u, static_cast<uint32_t>(std::lround(static_cast<double>(l1_w) * h / w)));
    l0_w = std::max(1u, (l1_w + 1) / 2);
    l0_h = std::max(1u, (l1_h + 1) / 2);
    for (auto &image : hist)
        image = make_image(w, h, MTLPixelFormatRGBA8Unorm);
    for (auto &image : luma1)
        image = make_image(l1_w, l1_h, MTLPixelFormatR16Float);
    for (auto &image : luma0)
        image = make_image(l0_w, l0_h, MTLPixelFormatR16Float);
    field0 = make_image(blocks(l0_w), blocks(l0_h), MTLPixelFormatRGBA16Float);
    field1 = make_image(blocks(l1_w), blocks(l1_h), MTLPixelFormatRGBA16Float);
    field2 = make_image(blocks(l1_w), blocks(l1_h), MTLPixelFormatRGBA16Float);
    intermediate = nil;
    intermediate_backoff = 0;
    LOG_INFO("Frame generation (Metal): {}x{} frames, motion searched at {}x{}", w, h, l1_w, l1_h);
}

void MetalFrameGenerator::release_images() {
    reset();
    hist = {};
    luma0 = {};
    luma1 = {};
    field0 = field1 = field2 = intermediate = nil;
    hist_w = hist_h = 0;
    allocation_backoff = 0;
}

void MetalFrameGenerator::reset() {
    history_valid = false;
    last_frame = {};
    interval_ms = 0.0;
    active = false;
    in_range_run = 0;
    out_of_range_run = 0;
    phases = 1;
    slot_credit = 0.0;
    previous_target = 0;
    steady_pairs = 0;
    frames_without_slots = 0;
    static_pairs = 0;
    diff_pending = false;
}

unsigned MetalFrameGenerator::new_frame(std::chrono::steady_clock::time_point now, unsigned refresh_hz, unsigned target_hz) {
    // the Vulkan renderer's FrameGenerator::new_frame
    const bool continuous = vulkan::continuous_frame_generation_enabled();
    const bool first = last_frame == std::chrono::steady_clock::time_point{};
    const double dt = first ? 0.0 : std::chrono::duration<double, std::milli>(now - last_frame).count();
    last_frame = now;
    const bool discontinuity = first || dt <= 0.0 || dt > 250.0;
    repeat_current = false;
    if (discontinuity) {
        history_valid = false;
        steady_pairs = 0;
        slot_credit = 0.0;
        static_pairs = 0;
        diff_pending = false;
        in_range_run = 0;
        out_of_range_run = 0;
        active = false;
        if (!continuous) {
            interval_ms = 0.0;
            return 0;
        }
        const bool starting = interval_ms <= 0.0;
        if (starting)
            interval_ms = 1000.0 / 30.0;
        repeat_current = true;
        if (interval_ms < 1800.0 / refresh_hz)
            return 0;
        slot_credit = 0.0;
        return starting || refresh_hz < 100 ? 1 : phases;
    }
    // A ~30 Hz game on a 60 Hz output needs one midpoint per pair. A missed
    // tick or a catch-up burst must not leak extra credit into the following pairs.
    const bool sixty = std::min(target_hz ? target_hz : refresh_hz, refresh_hz) == 60;
    const bool locked = sixty && steady_pairs >= 3;
    if (locked && (dt > 52.0 || dt < 15.0)) {
        steady_pairs = 0;
        slot_credit = 0.0;
        history_valid = false;
        static_pairs = 0;
        diff_pending = false;
        return 0;
    }
    if (sixty && dt >= 28.0 && dt <= 39.0)
        steady_pairs = std::min(steady_pairs + 1, 6u);
    else if (!sixty || dt < 22.0 || dt > 46.0)
        steady_pairs = 0;
    else if (steady_pairs)
        --steady_pairs;
    const double sample = interval_ms == 0.0 ? dt : std::clamp(dt, interval_ms * 0.5, interval_ms * 2.0);
    interval_ms = interval_ms == 0.0 ? dt : interval_ms * 0.9 + sample * 0.1;

    const double refresh_ms = 1000.0 / refresh_hz;
    if (refresh_hz < 100 || interval_ms < 2.75 * refresh_ms)
        phases = 1;
    else if (interval_ms >= 3.1 * refresh_ms)
        phases = 2;
    if (!continuous) {
        const bool pace_in_range = interval_ms >= (refresh_hz >= 100 ? 14.0 : min_interval_ms) && interval_ms <= max_interval_ms;
        if (pace_in_range) {
            out_of_range_run = 0;
            if (!active && ++in_range_run >= frames_to_start)
                active = true;
        } else {
            in_range_run = 0;
            if (active && ++out_of_range_run >= frames_to_stop)
                active = false;
        }
        if (!active || dt < interval_ms * 0.2 || interval_ms < 1.8 * refresh_ms) {
            slot_credit = 0.0;
            return 0;
        }
        if (!target_hz && steady_pairs < 3)
            return phases;
    }

    if (steady_pairs >= 3 && interval_ms >= 30.0 && interval_ms <= 37.0) {
        slot_credit = 0.0;
        return 1;
    }

    // Explicit targets use the same fractional cadence in both modes. In particular,
    // 60 to 90 Hz alternates one extra picture with none, even on a 120 Hz panel.
    const unsigned wanted = target_hz ? std::min(target_hz, refresh_hz) : refresh_hz >= 100 && phases == 2 ? 90u : refresh_hz;
    if (wanted != previous_target) {
        previous_target = wanted;
        slot_credit = 0.0;
    }
    // Carry a fractional slot across groups. A late guest frame can use the refreshed display
    // budget while a fast burst only spends the room actually needed by the target.
    double desired = std::clamp(interval_ms * wanted / 1000.0 - 1.0, 0.0,
        static_cast<double>(refresh_hz >= 100 ? max_generated : 2));
    const double nearest = std::round(desired);
    if (std::abs(desired - nearest) < 0.10)
        desired = nearest;
    slot_credit += desired;
    const auto count = static_cast<unsigned>(slot_credit + 1e-6);
    slot_credit = std::max(0.0, slot_credit - count);
    return count;
}

void MetalFrameGenerator::dispatch(id<MTLComputeCommandEncoder> encoder, id<MTLComputePipelineState> pipeline,
    std::array<id<MTLTexture>, 3> sampled, id<MTLTexture> storage, uint32_t w, uint32_t h, const void *params) {
    [encoder setComputePipelineState:pipeline];
    for (NSUInteger i = 0; i < 3; i++) {
        // a binding the pass doesn't read still needs a picture
        [encoder setTexture:sampled[i] ? sampled[i] : luma0[0] atIndex:i];
        [encoder setSamplerState:sampler atIndex:i];
    }
    [encoder setTexture:storage atIndex:3];
    [encoder setBytes:params length:sizeof(Params) atIndex:0];
    [encoder dispatchThreadgroups:MTLSizeMake((w + group - 1) / group, (h + group - 1) / group, 1) threadsPerThreadgroup:MTLSizeMake(group, group, 1)];
}

std::array<id<MTLTexture>, MetalFrameGenerator::max_generated> MetalFrameGenerator::record(id<MTLCommandBuffer> command_buffer, id<MTLTexture> source,
    uint32_t offset_y, uint32_t width, uint32_t height, unsigned generated_count, bool &interpolated) {
    std::array<id<MTLTexture>, max_generated> result{};
    if (!ok || !source || width == 0 || height == 0)
        return result;

    const bool continuous = vulkan::continuous_frame_generation_enabled();
    // Fractional cadence (60 -> 90) needs the immediately preceding source even
    // on a tick with no output slot. Stop copying once there is no sustained demand.
    if (allocation_backoff) {
        --allocation_backoff;
        return result;
    }
    if (!generated_count) {
        if (!hist_w)
            return result;
        if (++frames_without_slots > 2) {
            history_valid = false;
            if (frames_without_slots == 120 && hist_w) {
                hist = {};
                luma0 = {};
                luma1 = {};
                field0 = field1 = field2 = intermediate = nil;
                hist_w = hist_h = 0;
            }
            return result;
        }
    } else {
        frames_without_slots = 0;
    }
    generated_count = std::min(generated_count, max_generated);

    // (the GPU runs the frames' work in order on one queue: the images need no waiting)
    if (diff_pending && !diff_running->load(std::memory_order_acquire)) {
        // the last pair's count, written by the GPU
        const uint32_t changed = *static_cast<const volatile uint32_t *>(diff_buffer.contents);
        static_pairs = changed == 0 ? std::min(static_pairs + 1, 1000) : 0;
        diff_pending = false;
    }

    if (width != hist_w || height != hist_h) {
        create_images(width, height);
        history_valid = false;
        static_pairs = 0;
    }
    if (!hist[0] || !hist[1] || !luma0[0] || !luma0[1] || !luma1[0] || !luma1[1] || !field0 || !field1 || !field2) {
        release_images();
        allocation_backoff = 60;
        LOG_WARN_ONCE("Frame generation (Metal): texture allocation failed, presenting the game frame");
        return result;
    }

    const int target = 1 - newest;
    const int32_t w = static_cast<int32_t>(hist_w), h = static_cast<int32_t>(hist_h);

    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];

    if (!encoder) {
        history_valid = false;
        return result;
    }

    // keep the frame
    Params params{};
    params.src_offset[0] = 0;
    params.src_offset[1] = static_cast<int32_t>(offset_y);
    params.src_size[0] = w;
    params.src_size[1] = h;
    params.tex_size[0] = static_cast<int32_t>(source.width);
    params.tex_size[1] = static_cast<int32_t>(source.height);
    params.dst_size[0] = w;
    params.dst_size[1] = h;
    dispatch(encoder, prepare, { source, nil, nil }, hist[target], hist_w, hist_h, &params);

    // its brightness, at two sizes
    params = Params{};
    params.dst_size[0] = static_cast<int32_t>(l1_w);
    params.dst_size[1] = static_cast<int32_t>(l1_h);
    dispatch(encoder, luma, { hist[target], nil, nil }, luma1[target], l1_w, l1_h, &params);
    params = Params{};
    params.dst_size[0] = static_cast<int32_t>(l0_w);
    params.dst_size[1] = static_cast<int32_t>(l0_h);
    params.p[0] = 1;
    dispatch(encoder, luma, { luma1[target], nil, nil }, luma0[target], l0_w, l0_h, &params);

    const bool had_history = history_valid;
    const int older = newest;
    const bool still = diff && static_pairs >= 2;
    const bool make = generated_count != 0 && had_history && !still;
    if (diff && had_history && !diff_pending && !diff_running->load(std::memory_order_acquire)) {
        *static_cast<volatile uint32_t *>(diff_buffer.contents) = 0;
        params = Params{};
        params.dst_size[0] = static_cast<int32_t>(l0_w);
        params.dst_size[1] = static_cast<int32_t>(l0_h);
        params.p[0] = 1.5f / 255.0f;
        [encoder setComputePipelineState:diff];
        [encoder setTexture:luma0[older] atIndex:0];
        [encoder setTexture:luma0[target] atIndex:1];
        [encoder setSamplerState:sampler atIndex:0];
        [encoder setSamplerState:sampler atIndex:1];
        [encoder setBuffer:diff_buffer offset:0 atIndex:1];
        [encoder setBytes:&params length:sizeof(Params) atIndex:0];
        [encoder dispatchThreadgroups:MTLSizeMake((l0_w + group - 1) / group, (l0_h + group - 1) / group, 1) threadsPerThreadgroup:MTLSizeMake(group, group, 1)];
        diff_pending = true;
        diff_running->store(true, std::memory_order_release);
        auto running = diff_running;
        [command_buffer addCompletedHandler:^(id<MTLCommandBuffer>) {
            running->store(false, std::memory_order_release);
        }];
    }
    newest = target;
    history_valid = true;

    if (still && !repeat_current) {
        [encoder endEncoding];
        std::fill_n(result.begin(), generated_count, hist[target]);
        return result;
    }
    if (!make || repeat_current) {
        [encoder endEncoding];
        if (continuous)
            std::fill_n(result.begin(), generated_count, hist[target]);
        return result;
    }
    if (!intermediate && !intermediate_backoff)
        intermediate = make_image(hist_w, hist_h, MTLPixelFormatRGBA8Unorm);
    if (!intermediate) {
        intermediate_backoff = intermediate_backoff ? intermediate_backoff - 1 : 60;
        [encoder endEncoding];
        if (continuous)
            std::fill_n(result.begin(), generated_count, hist[target]);
        return result;
    }
    interpolated = true;
    // motion: coarse, then finer from it
    params = Params{};
    params.src_size[0] = static_cast<int32_t>(l0_w);
    params.src_size[1] = static_cast<int32_t>(l0_h);
    params.dst_size[0] = static_cast<int32_t>(blocks(l0_w));
    params.dst_size[1] = static_cast<int32_t>(blocks(l0_h));
    params.p[0] = coarse_radius;
    params.p[2] = motion_cost;
    dispatch(encoder, motion, { luma0[older], luma0[target], luma0[target] }, field0, blocks(l0_w), blocks(l0_h), &params);

    params = Params{};
    params.src_size[0] = static_cast<int32_t>(l1_w);
    params.src_size[1] = static_cast<int32_t>(l1_h);
    params.dst_size[0] = static_cast<int32_t>(blocks(l1_w));
    params.dst_size[1] = static_cast<int32_t>(blocks(l1_h));
    params.p[0] = fine_radius;
    params.p[1] = 1;
    params.p[2] = motion_cost;
    dispatch(encoder, motion, { luma1[older], luma1[target], field0 }, field1, blocks(l1_w), blocks(l1_h), &params);

    params = Params{};
    params.dst_size[0] = static_cast<int32_t>(blocks(l1_w));
    params.dst_size[1] = static_cast<int32_t>(blocks(l1_h));
    dispatch(encoder, smooth, { field1, nil, nil }, field2, blocks(l1_w), blocks(l1_h), &params);

    [encoder endEncoding];
    std::fill_n(result.begin(), generated_count, intermediate);
    return result;
}

// The presenter consumes each phase on the same ordered queue before the next
// write. A single full-resolution texture serves all three phases at 120 Hz.
bool MetalFrameGenerator::synthesize(id<MTLCommandBuffer> buffer, unsigned phase, unsigned count) {
    id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
    if (!encoder)
        return false;
    Params params{};
    params.src_size[0] = static_cast<int32_t>(phase + 1);
    params.src_size[1] = static_cast<int32_t>(count + 1);
    params.dst_size[0] = static_cast<int32_t>(hist_w);
    params.dst_size[1] = static_cast<int32_t>(hist_h);
    params.p[0] = static_cast<float>(l1_w);
    params.p[1] = static_cast<float>(l1_h);
    params.p[2] = trust_from;
    params.p[3] = trust_until;
    dispatch(encoder, count == 1 && midpoint ? midpoint : synth, { hist[1 - newest], hist[newest], field2 }, intermediate, hist_w, hist_h, &params);
    [encoder endEncoding];
    return true;
}

} // namespace renderer::metal
