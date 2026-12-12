// clang-format Language: Cpp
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

#pragma once

// The Metal side of the Metal renderer (Objective-C++ with ARC only)

#include "metal_prelude.h"
#include "msl_translate.h"

#include <renderer/metal/functions.h>
#include <renderer/metal/state.h>
#include <renderer/vulkan/gxm_to_vulkan.h>
#include <renderer/vulkan/metal_stream_layout.h>

#include <gxm/types.h>
#include <mem/ptr.h>
#include <renderer/types.h>
#include <shader/uniform_block.h>
#include <util/hash.h>

#include <array>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <overlay/controls.h>
#include <string>
#include <unordered_map>
#include <vector>

#import <dispatch/dispatch.h>

namespace overlay {
class display_manager;
}

// The frame generation switches, shared with the Vulkan renderer (renderer/vulkan/frame_generation.h,
// declared here to keep its Vulkan headers out)
namespace renderer::vulkan {
std::atomic<bool> &frame_generation_enabled();
std::atomic<bool> &frame_generation_continuous();
bool continuous_frame_generation_enabled();
std::atomic<uint64_t> &frame_generation_count();
} // namespace renderer::vulkan

namespace renderer::metal {

// ---------------------------------------------------------------- formats (formats.mm)

// The Metal format matching a Vulkan one (the Vulkan renderer's tables pick the Vulkan format;
// the matches are MoltenVK's). Invalid when Metal has none.
MTLPixelFormat to_pixel_format(vk::Format format);
MTLVertexFormat to_vertex_format(vk::Format format);
MTLTextureSwizzleChannels to_swizzle(const vk::ComponentMapping &mapping);
// what a texture with swizzle `texture` reads from a surface written with swizzle `color`
vk::ComponentMapping color_to_texture_swizzle(const vk::ComponentMapping &color, const vk::ComponentMapping &texture);
bool is_identity(const vk::ComponentMapping &mapping);
// bytes per texel of an uncompressed format, 0 for block formats
uint32_t bytes_per_texel(MTLPixelFormat format);
bool is_compressed(MTLPixelFormat format);
bool is_pvrtc(MTLPixelFormat format);
MTLPixelFormat to_srgb(MTLPixelFormat format);
MTLPixelFormat to_linear(MTLPixelFormat format);
MTLCompareFunction to_compare(vk::CompareOp op);
MTLStencilOperation to_stencil_op(vk::StencilOp op);
MTLBlendFactor to_blend_factor(vk::BlendFactor factor);
MTLBlendOperation to_blend_op(vk::BlendOp op);
MTLSamplerAddressMode to_address_mode(vk::SamplerAddressMode mode);

// ---------------------------------------------------------------- transient memory (buffers.mm)

struct Allocation {
    __unsafe_unretained id<MTLBuffer> buffer = nil;
    uint32_t offset = 0;
    uint8_t *data = nullptr;
};

// Per-draw data (vertices, indices, uniforms) is copied into a ring buffer shared with the GPU. Each
// command buffer, once the GPU is done with it, gives back the part of the ring it used (command
// buffers of one queue finish in order). When the ring is full of work that is not even committed
// yet, a buffer of its own is made for the data.
class TransientBuffers {
public:
    static constexpr uint64_t RING_SIZE = 64ull << 20;
    static constexpr NSUInteger CHUNK_SIZE = 8u << 20;

    void init(id<MTLDevice> device);
    Allocation allocate(uint32_t size, uint32_t alignment = 16);
    Allocation upload(const void *data, uint32_t size, uint32_t alignment = 16);
    // what was allocated so far is used by this command buffer
    void attach(id<MTLCommandBuffer> command_buffer);
    void cleanup();

private:
    id<MTLDevice> device = nil;
    id<MTLBuffer> ring = nil;
    // bytes handed out so far, including the end of the ring skipped at each wrap
    uint64_t head = 0;
    // head at the last attach
    uint64_t committed = 0;
    // head of the last command buffer the GPU finished
    std::shared_ptr<std::atomic<uint64_t>> done = std::make_shared<std::atomic<uint64_t>>(0);
    // chunks made when the ring was full (given back with the next command buffer)
    struct SpareChunks {
        std::mutex mutex;
        std::array<id<MTLBuffer>, 4> buffers{};
        size_t count = 0;
    };
    std::shared_ptr<SpareChunks> spares;
    std::vector<id<MTLBuffer>> overflow;
    id<MTLBuffer> chunk = nil;
    uint64_t chunk_used = 0;
};

// ---------------------------------------------------------------- surfaces (surface.mm)

enum class SurfaceTiling {
    Linear,
    Swizzled,
    Tiled
};

struct ColorSurface {
    Address address = 0;
    uint32_t total_bytes = 0;
    uint32_t stride_bytes = 0;
    // size in the texture (resolution multiplier applied) and as the game sees it
    uint16_t width = 0;
    uint16_t height = 0;
    uint16_t original_width = 0;
    uint16_t original_height = 0;
    SceGxmColorBaseFormat format = SCE_GXM_COLOR_BASE_FORMAT_U8U8U8U8;
    SurfaceTiling tiling = SurfaceTiling::Linear;
    vk::ComponentMapping swizzle{};
    MTLPixelFormat pixel_format = MTLPixelFormatRGBA8Unorm;
    id<MTLTexture> texture = nil;
    // nothing drew into it yet: the first pass clears it
    bool needs_clear = true;
    uint64_t last_used_frame = 0;
    // scene in which it was last drawn to
    uint64_t written_scene = 0;
    // views with another format or swizzle (key: format << 32 | swizzle)
    std::unordered_map<uint64_t, id<MTLTexture>> views;
    // copies of a part of it, sampled as a texture of another size or position
    struct Copy {
        uint32_t x, y, width, height;
        MTLPixelFormat format;
        uint64_t key;
        id<MTLTexture> texture;
        uint64_t copied_scene = 0;
    };
    std::vector<Copy> copies;
};

struct DepthSurface {
    id<MTLTexture> texture = nil;
    uint32_t width = 0;
    uint32_t height = 0;
    bool initialized = false;
    uint64_t last_used_frame = 0;
};

struct SurfaceLookup {
    id<MTLTexture> texture = nil;
};

struct MetalStateImpl;

class SurfaceCache {
public:
    MetalStateImpl *impl = nullptr;
    std::map<Address, std::unique_ptr<ColorSurface>> colors;
    std::map<Address, DepthSurface> depths;

    // the color surface the scene draws into (created if needed)
    ColorSurface *retrieve_color_for_framebuffer(const SceGxmColorSurface &surface, uint64_t scene);
    // a depth/stencil texture for this guest depth buffer
    DepthSurface *retrieve_depth_for_framebuffer(Address address, uint32_t width, uint32_t height);
    // a texture the game samples that sits on a color surface; nil if it isn't one
    id<MTLTexture> retrieve_color_as_texture(const SceGxmTexture &texture, SceGxmColorBaseFormat base_format,
        id<MTLCommandBuffer> copy_commands, uint64_t scene, id<MTLTexture> current_target);
    // the frame to show: the surface holding it and the part of it to show
    id<MTLTexture> retrieve_for_presentation(Address address, uint32_t pitch, uint32_t &width, uint32_t &height, uint32_t &offset_y);
    void new_frame(uint64_t frame);
    void cleanup();
    // the surface with another format (sRGB or not, same texel size) and swizzle
    id<MTLTexture> view_of(ColorSurface &surface, MTLPixelFormat format, const vk::ComponentMapping &swizzle);

private:
    // Screenshots can select a surface from outside the render thread.
    std::mutex color_mutex;
    std::mutex view_mutex;
};

// ---------------------------------------------------------------- pipelines (pipeline.mm)

// Vertex buffer indices of the vertex stage: the game's streams, then the shader's uniforms, then
// extra bindings of a stream for attributes that lie past its stride (Metal doesn't allow those)
constexpr uint32_t FIRST_TRANSLATED_BINDING = 18;
constexpr uint32_t MAX_TRANSLATED_BINDINGS = 12;

struct VertexLayout {
    MTLVertexDescriptor *descriptor = nil;
    // how each stream is copied for Metal (alignment, see vulkan::metal_stream_layout)
    std::array<vulkan::MetalStreamLayout, SCE_GXM_MAX_VERTEX_STREAMS> streams;
    // streams the attributes read
    uint32_t used_streams = 0;
    struct Translated {
        uint32_t stream;
        uint32_t delta;
    };
    // FIRST_TRANSLATED_BINDING + i: stream, bound delta bytes further
    std::vector<Translated> translated;
};

class PipelineCache {
public:
    MetalStateImpl *impl = nullptr;
    bool disk_cache_enabled = true;
    void save_archive();

    // nil if it could not be made (its draws are skipped)
    id<MTLRenderPipelineState> retrieve(MetalContext &context, SceGxmPrimitiveType type, MemState &mem);
    id<MTLDepthStencilState> retrieve_depth_stencil(const GxmRecordState &record);
    // no depth or stencil test (mask updates, drawn into the mask alone)
    id<MTLDepthStencilState> no_depth_stencil();
    const VertexLayout &vertex_layout(const SceGxmVertexProgram &program);
    void cleanup();

private:
    void init_archive();
    id<MTLRenderPipelineState> make_pipeline(MTLRenderPipelineDescriptor *descriptor, NSError **error);
    bool archive_initialized = false;
    fs::path msl_cache_path;
    dispatch_queue_t cache_writer = nil;
    dispatch_semaphore_t cache_capacity = nil;
    id<MTLFunction> retrieve_function(const SceGxmProgram &program, const Sha256Hash &hash, bool is_vertex, bool point_size,
        const shader::Hints &hints);

    std::unordered_map<uint64_t, id<MTLRenderPipelineState>> pipelines;
    std::unordered_map<uint64_t, bool> failed_pipelines;
    std::unordered_map<uint64_t, id<MTLDepthStencilState>> depth_stencils;
    std::unordered_map<uint64_t, id<MTLFunction>> functions;
    std::unordered_map<uint64_t, bool> failed_functions;
    std::unordered_map<uint64_t, VertexLayout> vertex_layouts;
    // for draws without a fragment program: only the mask test (see the Vulkan renderer)
    id<MTLFunction> mask_test = nil;
    bool mask_test_failed = false;
    id<MTLFunction> mask_test_function();
    id<MTLDepthStencilState> disabled_depth_stencil = nil;
};

// ---------------------------------------------------------------- textures (texture.mm)

struct TextureEntry {
    id<MTLTexture> texture = nil;
    uint32_t memory = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    uint16_t mip_count = 1;
    bool is_cube = false;
    // made for the upload under way (configure_texture): written directly, not made again
    bool fresh = false;
    MTLPixelFormat format = MTLPixelFormatInvalid;
    MTLTextureSwizzleChannels swizzle{};
};

struct MetalTextureCacheImpl {
    std::array<TextureEntry, TextureCacheSize> textures;
    std::vector<id<MTLSamplerState>> samplers;
    TextureEntry *current = nullptr;
    // RGB8 textures are given an alpha channel here
    std::vector<uint8_t> scratch;
};

// ---------------------------------------------------------------- frame generation (frame_generation.mm)

class MetalFrameGenerator {
public:
    explicit MetalFrameGenerator(MetalStateImpl &impl);
    ~MetalFrameGenerator();
    bool ready() const { return dispatch_group_wait(warmup, DISPATCH_TIME_NOW) == 0 && ok; }
    // notes a new game frame; how many in-between frames fit the pace (see the Vulkan renderer)
    unsigned new_frame(std::chrono::steady_clock::time_point now, unsigned refresh_hz, unsigned target_hz);
    // Keeps the frame and makes up to three in-between frames, in showing order.
    static constexpr unsigned max_generated = 3;
    std::array<id<MTLTexture>, max_generated> record(id<MTLCommandBuffer> command_buffer, id<MTLTexture> source,
        uint32_t offset_y, uint32_t width, uint32_t height, unsigned generated_count, bool &interpolated);
    bool synthesize(id<MTLCommandBuffer> buffer, unsigned phase, unsigned count);
    void release_images();
    void reset();
    uint32_t width() const { return hist_w; }
    uint32_t height() const { return hist_h; }

private:
    MetalStateImpl &impl;
    dispatch_group_t warmup = dispatch_group_create();
    void compile_kernels();
    id<MTLComputePipelineState> midpoint = nil;
    bool ok = false;
    id<MTLComputePipelineState> prepare = nil, luma = nil, motion = nil, smooth = nil, synth = nil, diff = nil;
    id<MTLSamplerState> sampler = nil;
    std::array<id<MTLTexture>, 2> hist{}, luma1{}, luma0{};
    id<MTLTexture> field0 = nil, field1 = nil, field2 = nil;
    id<MTLTexture> intermediate = nil;
    uint32_t hist_w = 0, hist_h = 0, l1_w = 0, l1_h = 0, l0_w = 0, l0_h = 0;
    int newest = 0;
    bool history_valid = false;

    id<MTLBuffer> diff_buffer = nil;
    bool diff_pending = false;
    std::shared_ptr<std::atomic<bool>> diff_running = std::make_shared<std::atomic<bool>>(false);
    int static_pairs = 0;

    std::chrono::steady_clock::time_point last_frame{};
    double interval_ms = 0.0;
    bool repeat_current = false;
    unsigned phases = 1;
    double slot_credit = 0.0;
    unsigned previous_target = 0;
    unsigned steady_pairs = 0;
    unsigned frames_without_slots = 0;
    unsigned allocation_backoff = 0;
    unsigned intermediate_backoff = 0;
    bool active = false;
    int in_range_run = 0;
    int out_of_range_run = 0;

    id<MTLComputePipelineState> make_kernel(const char *name);
    id<MTLTexture> make_image(uint32_t w, uint32_t h, MTLPixelFormat format);
    void create_images(uint32_t w, uint32_t h);
    void dispatch(id<MTLComputeCommandEncoder> encoder, id<MTLComputePipelineState> pipeline,
        std::array<id<MTLTexture>, 3> sampled, id<MTLTexture> storage, uint32_t w, uint32_t h, const void *params);
};

// ---------------------------------------------------------------- presentation (present.mm)

struct SpatialScaler {
    unsigned retry_after = 0;
    id<MTLFXSpatialScaler> scaler = nil;
    id<MTLTexture> scaler_input = nil;
    id<MTLTexture> scaler_output = nil;
    uint32_t scaler_in_w = 0, scaler_in_h = 0, scaler_out_w = 0, scaler_out_h = 0;
};

struct Presenter {
    CAMetalLayer *layer = nil;
    // drawing into the screen (its own format) and into RGBA8 textures
    id<MTLRenderPipelineState> pipeline = nil;
    id<MTLRenderPipelineState> pipeline_rgba = nil;
    id<MTLSamplerState> nearest = nil;
    id<MTLSamplerState> linear = nil;
    id<MTLRenderPipelineState> overlay_pipeline = nil;
    id<MTLTexture> overlay_empty_image = nil;
    id<MTLTexture> overlay_empty_font = nil;
    overlay::resource_config overlay_resources;
    bool overlay_resources_loaded = false;
    struct OverlayImage {
        id<MTLTexture> texture = nil;
        const uint8_t *pixels = nullptr;
        uint64_t frame = 0;
    };
    std::unordered_map<const overlay::image_info_base *, OverlayImage> overlay_images;
    std::unordered_map<const overlay::font *, id<MTLTexture>> overlay_fonts;

    // The completion semaphore bounds the number of uploads still read by the GPU.
    static constexpr size_t max_in_flight = 3;
    std::array<dispatch_semaphore_t, max_in_flight> frames_in_flight{};
    std::array<id<MTLTexture>, max_in_flight> memory_frames{};
    // Overlay draws can run between guest scenes. Keep their uploads out of the guest draw ring.
    struct OverlayVertices {
        id<MTLBuffer> buffer = nil;
        NSUInteger used = 0;
    };
    std::array<OverlayVertices, max_in_flight> overlay_vertices{};
    size_t next_upload = 0;

    // A drawable can be skipped while an earlier picture is still on the GPU. Track ownership
    // by texture so an out-of-order release cannot make an in-flight texture available again.
    static constexpr size_t screen_count = 4;
    struct ScreenSlots {
        dispatch_semaphore_t available = dispatch_semaphore_create(screen_count);
        std::atomic<unsigned> free_mask{ (1u << screen_count) - 1 };
        std::atomic<bool> retry_real_frame{ false };

        std::optional<size_t> acquire(dispatch_time_t deadline);
        void release(size_t index);
        void skip(size_t index, bool generated);
    };
    std::array<id<MTLTexture>, screen_count> screens{};
    std::shared_ptr<ScreenSlots> screen_slots;
    dispatch_queue_t present_queue = nil;
    id<MTLCommandQueue> copy_queue = nil;
    void present_async(MetalStateImpl &impl, id<MTLCommandBuffer> producer, size_t slot, bool generated, bool synthetic, double after);
    void drain_presentations();

    std::string filter = "Bilinear";
    unsigned boot_frames_remaining = 0;
    // Interpolated and guest images can have different source resolutions.
    std::array<SpatialScaler, 2> scalers{};
    bool metalfx_failed = false;

    // frame generation (made the first time it is on)
    std::unique_ptr<MetalFrameGenerator> frame_gen;
    std::chrono::steady_clock::time_point last_source_time{};
    std::chrono::steady_clock::time_point last_present{};
    uint32_t source_width = 0, source_height = 0;
    unsigned source_frames = 0;
    uint32_t output_width = 0, output_height = 0;
    unsigned output_frames = 0;
    bool drew_overlay = false;
    bool needs_redraw = true;

    bool init(MetalStateImpl &impl);
    void cleanup();
};

bool init_overlay_pipeline(MetalStateImpl &impl, MTLPixelFormat format);
void draw_overlays(MetalStateImpl &impl, id<MTLRenderCommandEncoder> encoder,
    overlay::display_manager &manager, const DisplayState &display);

struct MetalStateImpl;
// render_frame: the game's frame to the screen
void present_frame(MetalState &state, DisplayState &display, MemState &mem);
// the frame being shown, as RGBA8 (screenshots)
std::vector<uint32_t> dump_picture(MetalState &state, DisplayState &display, uint32_t &width, uint32_t &height);

// ---------------------------------------------------------------- state

struct MetalStateImpl {
    MetalState &state;
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    std::string gpu_name;

    TransientBuffers transient;
    SurfaceCache surfaces;
    PipelineCache pipelines;
    Presenter presenter;

    id<MTLTexture> default_texture = nil;
    id<MTLSamplerState> default_sampler = nil;

    uint64_t frame = 1;
    uint64_t scene = 1;
    bool supports_bc = false;
    bool support_family_apple7 = false;

    explicit MetalStateImpl(MetalState &state)
        : state(state) {}
};

struct MetalRenderTargetImpl {
    // drawn into when a scene has no color surface (depth-only passes)
    id<MTLTexture> transient_color = nil;
    // depth/stencil for scenes whose depth buffer is not kept in guest memory
    id<MTLTexture> depth = nil;
    // the GXM mask (RGBA8, 0 where fragments are rejected)
    id<MTLTexture> mask = nil;
    uint32_t base_width = 0;
    uint32_t base_height = 0;
};

// Result buffers of visibility queries: one per scene that counts samples, back here once the
// counts are read (on Metal's completion thread)
struct VisibilityPool {
    std::mutex mutex;
    std::vector<id<MTLBuffer>> free;
    id<MTLBuffer> take(id<MTLDevice> device);
    void give_back(id<MTLBuffer> buffer);
};

// What the render command encoder was given, to skip setting it again (reset with each encoder).
// Objects are compared by address: the command buffer keeps what it was given alive, so an address
// can't be reused by another object while the encoder lives.
struct EncoderBindings {
    int cull = -1;
    int fill = -1;
    bool has_viewport = false;
    MTLViewport viewport{};
    bool has_scissor = false;
    MTLScissorRect scissor{};
    bool has_bias = false;
    float bias[2]{};
    int64_t stencil_front = -1;
    int64_t stencil_back = -1;
    std::array<const void *, 16> vertex_textures{};
    std::array<const void *, 16> vertex_samplers{};
    std::array<const void *, 16> fragment_textures{};
    std::array<const void *, 16> fragment_samplers{};
    const void *mask = nullptr;
    std::array<const void *, 32> vertex_buffers{};
    std::array<NSUInteger, 32> vertex_offsets{};
};

struct MetalContextImpl {
    MetalState &state;
    EncoderBindings bound;

    MetalRenderTarget *render_target = nullptr;

    id<MTLCommandBuffer> command_buffer = nil;
    id<MTLRenderCommandEncoder> encoder = nil;
    // copies a scene needs before it draws (render targets sampled as textures)
    id<MTLCommandBuffer> copy_buffer = nil;

    // what the scene draws into
    id<MTLTexture> color_texture = nil;
    id<MTLTexture> depth_texture = nil;
    ColorSurface *color_surface = nullptr;
    DepthSurface *depth_surface = nullptr;
    MTLPixelFormat color_format = MTLPixelFormatRGBA8Unorm;
    uint32_t target_width = 0;
    uint32_t target_height = 0;
    bool color_clear = false;
    // the mask of the render target, and whether the pass under way draws into it (mask updates)
    id<MTLTexture> mask_texture = nil;
    bool in_mask_pass = false;
    double clear_depth = 1.0;
    uint32_t clear_stencil = 0;
    bool depth_load = false;
    bool depth_store = true;
    bool passes_started = false;

    MTLViewport viewport{ 0, 0, 960, 544, 0, 1 };
    MTLScissorRect scissor{ 0, 0, 960, 544 };

    // state given to the encoder, to skip what did not change
    __unsafe_unretained id<MTLRenderPipelineState> bound_pipeline = nil;
    __unsafe_unretained id<MTLDepthStencilState> bound_depth_stencil = nil;
    bool refresh_pipeline = true;
    SceGxmPrimitiveType last_primitive = SCE_GXM_PRIMITIVE_TRIANGLES;
    id<MTLRenderPipelineState> current_pipeline = nil;

    std::array<id<MTLTexture>, 16> vertex_textures{};
    std::array<id<MTLSamplerState>, 16> vertex_samplers{};
    std::array<id<MTLTexture>, 16> fragment_textures{};
    std::array<id<MTLSamplerState>, 16> fragment_samplers{};

    // the GXM uniform buffers of the current programs, laid out as the shaders read them
    std::vector<uint8_t> vertex_uniforms;
    std::vector<uint8_t> fragment_uniforms;

    shader::RenderVertUniformBlockExtended vert_ublock;
    shader::RenderFragUniformBlockExtended frag_ublock;

    std::vector<uint8_t> scratch_indices;
    std::vector<uint8_t> scratch_stream;

    // visibility queries: the game's buffer (and its size in words), the query in use
    Address visibility_address = 0;
    uint32_t visibility_words = 0;
    int64_t visibility_index = -1;
    bool visibility_increment = true;
    // one slot of 8 bytes per draw that counts samples, in the scene's order
    static constexpr uint32_t VISIBILITY_SLOTS = 8192;
    id<MTLBuffer> visibility_results = nil;
    std::shared_ptr<VisibilityPool> visibility_pool = std::make_shared<VisibilityPool>();
    struct VisibilitySlot {
        Address word;
        bool increment;
    };
    std::vector<VisibilitySlot> visibility_slots;
    // the render pass under way has the result buffer
    bool pass_counts_samples = false;

    explicit MetalContextImpl(MetalState &state)
        : state(state) {}

    MetalStateImpl &impl() { return *state.impl; }
    void begin_pass(bool maskupdate = false);
    void end_pass();
    void apply_dynamic_state();
};

} // namespace renderer::metal
