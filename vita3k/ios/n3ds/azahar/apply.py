#!/usr/bin/env python3
"""Prepares an Azahar checkout for Hinoki's 3DS core (vita3k/ios/n3ds/azahar).

Usage: apply.py <azahar checkout>

1. Copies the Hinoki frontend (hinoki/) into src/hinoki and adds it to the build.
2. Small source edits, each checked (the build stops if Azahar changed under one):
   - oaknut: JIT code memory from Hinoki's pool on iOS (a read-execute view plus a writable alias of
     the same pages: iOS 26 never lets one mapping be both), the scheme Hinoki's own JIT uses
     (vita3k/ios/patches/0001-oaknut-ios-rwx-jit.patch, from Tsubomi by 125hz)
   - dynarmic: writes through the writable alias; spin lock in plain C (it compiled its own code)
   - ARM_Dynarmic: code cache sizes the pool holds
   - Vulkan: Hinoki's MoltenVK (one Vulkan driver per app)
   - audio: Hinoki's RemoteIO output in the sink list; no sped-up sound after a stall
   - Vulkan: a smaller texture upload ring (phone memory)
Every edit is idempotent: running it twice changes nothing more.
"""
import pathlib
import shutil
import sys

root = pathlib.Path(sys.argv[1]).resolve()
here = pathlib.Path(__file__).resolve().parent
MARK = "HINOKI"


def edit(rel, old, new, count=1):
    path = root / rel
    text = path.read_text()
    if MARK in text and new in text:
        print(f"  {rel}: already done")
        return
    found = text.count(old)
    if found != count:
        sys.exit(f"apply.py: {rel}: expected {count} match(es), found {found}:\n{old}")
    path.write_text(text.replace(old, new))
    print(f"  {rel}: done")


# ---- 1. the frontend ----
dest = root / "src" / "hinoki"
if dest.exists():
    shutil.rmtree(dest)
shutil.copytree(here / "hinoki", dest)
edit("src/CMakeLists.txt", "add_subdirectory(input_common)\n",
     "add_subdirectory(input_common)\n# HINOKI: Hinoki's 3DS core (vita3k/ios/n3ds/azahar)\nadd_subdirectory(hinoki)\n")

# ---- 2a. oaknut code memory ----
OAKNUT_HOST = r'''
#if defined(__APPLE__) && TARGET_OS_IPHONE
// HINOKI: code memory lent by Hinoki (iOS 26: regions StikDebug prepared, read-execute plus a
// writable alias). Set by azh_init; null outside Hinoki.
extern "C" {
extern bool (*hinoki_jit_take)(std::size_t, void**, void**) __attribute__((weak));
extern void (*hinoki_jit_return)(void*, void*, std::size_t) __attribute__((weak));
}
#endif

class CodeBlock {'''

for code_block in sorted(root.glob("externals/**/oaknut/include/oaknut/code_block.hpp")):
    rel = code_block.relative_to(root)
    edit(rel, "\nclass CodeBlock {", OAKNUT_HOST)
    edit(rel, """#    if TARGET_OS_IPHONE
        m_memory = (std::uint32_t*)mmap(nullptr, size, PROT_READ | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0);
#    else""", """#    if TARGET_OS_IPHONE
        // HINOKI: Hinoki's pool first; otherwise one mapping that flips between writable and
        // executable (the debugger JIT of iOS 17/18)
        void* rx = nullptr;
        void* rw = nullptr;
        if (&hinoki_jit_take != nullptr && hinoki_jit_take != nullptr && hinoki_jit_take(size, &rx, &rw)) {
            m_memory = static_cast<std::uint32_t*>(rx);
            m_write_memory = static_cast<std::uint32_t*>(rw);
            m_lent = true;
        } else {
            m_memory = (std::uint32_t*)mmap(nullptr, size, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0);
            if (m_memory == MAP_FAILED)
                throw std::bad_alloc{};
            m_write_memory = m_memory;
        }
#    else""")
    edit(rel, """#if defined(_WIN32)
        VirtualFree((void*)m_memory, 0, MEM_RELEASE);
#else
        munmap(m_memory, m_size);""", """#if defined(_WIN32)
        VirtualFree((void*)m_memory, 0, MEM_RELEASE);
#else
#    if defined(__APPLE__) && TARGET_OS_IPHONE
        // HINOKI: lent memory goes back to Hinoki's pool
        if (m_lent) {
            if (&hinoki_jit_return != nullptr && hinoki_jit_return != nullptr)
                hinoki_jit_return(m_memory, m_write_memory, m_size);
            m_memory = nullptr;
            return;
        }
#    endif
        munmap(m_memory, m_size);""")
    edit(rel, """    std::uint32_t* ptr() const
    {
        return m_memory;
    }
""", """    std::uint32_t* ptr() const
    {
        return m_memory;
    }

    // HINOKI: where to execute and where to write (the same, except with Hinoki's iOS pool)
    std::uint32_t* xptr() const
    {
        return m_memory;
    }

    std::uint32_t* wptr() const
    {
#if defined(__APPLE__) && TARGET_OS_IPHONE
        return m_write_memory;
#else
        return m_memory;
#endif
    }
""")
    edit(rel, """#if defined(__APPLE__) && !TARGET_OS_IPHONE
        pthread_jit_write_protect_np(1);
#elif""", """#if defined(__APPLE__) && !TARGET_OS_IPHONE
        pthread_jit_write_protect_np(1);
#elif defined(__APPLE__) && TARGET_OS_IPHONE
        if (m_write_memory == m_memory)  // HINOKI
            mprotect(m_memory, m_size, PROT_READ | PROT_EXEC);
#elif""")
    edit(rel, """#if defined(__APPLE__) && !TARGET_OS_IPHONE
        pthread_jit_write_protect_np(0);
#elif""", """#if defined(__APPLE__) && !TARGET_OS_IPHONE
        pthread_jit_write_protect_np(0);
#elif defined(__APPLE__) && TARGET_OS_IPHONE
        if (m_write_memory == m_memory)  // HINOKI
            mprotect(m_memory, m_size, PROT_READ | PROT_WRITE);
#elif""")
    edit(rel, """protected:
    std::uint32_t* m_memory;
""", """protected:
    std::uint32_t* m_memory;
#if defined(__APPLE__) && TARGET_OS_IPHONE
    std::uint32_t* m_write_memory = nullptr;  // HINOKI
    bool m_lent = false;
#endif
""")

# ---- 2b. dynarmic: emit through the writable alias ----
edit("externals/dynarmic/src/dynarmic/backend/arm64/address_space.cpp",
     "        , code(mem.ptr(), mem.ptr())",
     "        , code(mem.wptr(), mem.xptr())  // HINOKI")
edit("externals/dynarmic/src/dynarmic/backend/arm64/address_space.cpp",
     "        CodeGenerator c{mem.ptr(), mem.ptr()};",
     "        CodeGenerator c{mem.wptr(), mem.xptr()};  // HINOKI", count=2)

SPIN = "externals/dynarmic/src/dynarmic/common/spin_lock_arm64.cpp"
edit(SPIN, "#include <mutex>\n", "#include <mutex>\n#if defined(__APPLE__)\n#    include <TargetConditionals.h>\n#endif\n")
edit(SPIN, "\nnamespace {\n\nstruct SpinLockImpl {",
     "\n// HINOKI: on iOS the lock is plain C (it used to compile itself into JIT memory)\n#if !defined(__APPLE__) || !TARGET_OS_IPHONE\nnamespace {\n\nstruct SpinLockImpl {")
edit(SPIN, """void SpinLock::Lock() {
    std::call_once(flag, &SpinLockImpl::Initialize, impl);
    impl.lock(&storage);
}

void SpinLock::Unlock() {
    std::call_once(flag, &SpinLockImpl::Initialize, impl);
    impl.unlock(&storage);
}""", """#endif

void SpinLock::Lock() {
#if defined(__APPLE__) && TARGET_OS_IPHONE
    while (__atomic_exchange_n(&storage, 1, __ATOMIC_ACQUIRE) != 0) {
        while (__atomic_load_n(&storage, __ATOMIC_RELAXED) != 0) {
            __asm__ volatile("yield");
        }
    }
#else
    std::call_once(flag, &SpinLockImpl::Initialize, impl);
    impl.lock(&storage);
#endif
}

void SpinLock::Unlock() {
#if defined(__APPLE__) && TARGET_OS_IPHONE
    __atomic_store_n(&storage, 0, __ATOMIC_RELEASE);
#else
    std::call_once(flag, &SpinLockImpl::Initialize, impl);
    impl.unlock(&storage);
#endif
}""")

# ---- 2c. code cache sizes from Hinoki's pool ----
ARM = "src/core/arm/dynarmic/arm_dynarmic.cpp"
edit(ARM, "\nnamespace Core {\n", """
// HINOKI: the code cache size Hinoki's JIT pool holds next (set by azh_init, null elsewhere)
extern "C" std::size_t (*hinoki_jit_cache_size)(void) __attribute__((weak));

namespace Core {
""")
edit(ARM, "    config.define_unpredictable_behaviour = true;\n",
     """    config.define_unpredictable_behaviour = true;
    if (&hinoki_jit_cache_size != nullptr && hinoki_jit_cache_size != nullptr) {
        if (const std::size_t size = hinoki_jit_cache_size(); size != 0)
            config.code_cache_size = size;  // HINOKI
    }
""")

# ---- 2d. Vulkan through Hinoki's MoltenVK ----
VKP = "src/video_core/renderer_vulkan/vk_platform.cpp"
edit(VKP, "\nnamespace Vulkan {\n", """
// HINOKI: vkGetInstanceProcAddr of the MoltenVK in Hinoki (set by azh_init, null elsewhere)
extern "C" void* hinoki_vk_get_instance_proc_addr __attribute__((weak));

namespace Vulkan {
""")
edit(VKP, """    if (!library.IsLoaded()) {
        throw std::runtime_error("Failed to load Vulkan driver library");
    }

    const auto vkGetInstanceProcAddr =
        library.GetSymbol<PFN_vkGetInstanceProcAddr>("vkGetInstanceProcAddr");
    if (!vkGetInstanceProcAddr) {""", """    PFN_vkGetInstanceProcAddr vkGetInstanceProcAddr = nullptr;
    if (&hinoki_vk_get_instance_proc_addr != nullptr && hinoki_vk_get_instance_proc_addr) {
        vkGetInstanceProcAddr =  // HINOKI
            reinterpret_cast<PFN_vkGetInstanceProcAddr>(hinoki_vk_get_instance_proc_addr);
    } else {
        if (!library.IsLoaded()) {
            throw std::runtime_error("Failed to load Vulkan driver library");
        }
        vkGetInstanceProcAddr =
            library.GetSymbol<PFN_vkGetInstanceProcAddr>("vkGetInstanceProcAddr");
    }
    if (!vkGetInstanceProcAddr) {""")

# ---- 2e. audio out ----
SINK = "src/audio_core/sink_details.cpp"
edit(SINK, "namespace AudioCore {\nnamespace {\n", """namespace AudioCore {
#ifdef HAVE_HINOKI_SINK
// HINOKI: iOS RemoteIO output (src/hinoki/hinoki_sink.cpp), listed in the Cubeb slot (no cubeb on iOS)
std::unique_ptr<Sink> CreateHinokiSink(std::string_view device_id);
std::vector<std::string> ListHinokiSinkDevices();
#endif
namespace {
""")
edit(SINK, "constexpr std::array sink_details = {\n", """constexpr std::array sink_details = {
#ifdef HAVE_HINOKI_SINK
    SinkDetails{SinkType::Cubeb, "Hinoki", &CreateHinokiSink, &ListHinokiSinkDevices},
#endif
""")

# ---- 2e2. microphone: Hinoki's (src/hinoki/mic_ios.mm) in the Cubeb slot, like the audio out ----
# Bound float PCM before converting it back to int16. SoundTouch can overshoot at transients.
STRETCH = "src/audio_core/time_stretch.cpp"
edit(STRETCH,
     """        std::vector<soundtouch::SAMPLETYPE> float_in(2 * num_in);
        std::vector<soundtouch::SAMPLETYPE> float_out(2 * num_out);""",
     """        // HINOKI: reuse scratch on the audio callback thread.
        thread_local std::vector<soundtouch::SAMPLETYPE> float_in;
        thread_local std::vector<soundtouch::SAMPLETYPE> float_out;
        float_in.resize(2 * num_in);
        float_out.resize(2 * num_out);""")
edit(STRETCH,
     """        sound_touch->putSamples(float_in.data(), static_cast<u32>(num_in));""",
     """        if (num_in != 0) { // HINOKI: flush with no input without passing a null sample buffer.
            sound_touch->putSamples(float_in.data(), static_cast<u32>(num_in));
        }""")
edit(STRETCH,
     """        for (std::size_t i = 0; i < (2 * num_out); i++) {
            const s16 temp = static_cast<s16>(float_out[i] * std::numeric_limits<s16>::max());
            out[i] = temp;
        }""",
     """        // HINOKI: a peak outside the signed PCM range must saturate, never wrap or overflow.
        for (std::size_t i = 0; i < 2 * samples_received; i++) {
            const double sample = static_cast<double>(float_out[i]) * std::numeric_limits<s16>::max();
            out[i] = std::isnan(sample) ? 0 : static_cast<s16>(std::clamp(
                sample, static_cast<double>(std::numeric_limits<s16>::min()),
                static_cast<double>(std::numeric_limits<s16>::max())));
        }""")
edit(STRETCH,
     """        sound_touch->putSamples(reinterpret_cast<const soundtouch::SAMPLETYPE*>(in),
                                static_cast<u32>(num_in));""",
     """        if (num_in != 0) { // HINOKI: a flush can have no input.
            sound_touch->putSamples(reinterpret_cast<const soundtouch::SAMPLETYPE*>(in),
                                    static_cast<u32>(num_in));
        }""")

DSP = "src/audio_core/dsp_interface.cpp"
edit(DSP,
     """    sink->SetCallback(
        [this](s16* buffer, std::size_t num_frames) { OutputCallback(buffer, num_frames); });
    time_stretcher.SetOutputSampleRate(sink->GetNativeSampleRate());""",
     """    // HINOKI: prepare the stretcher before RemoteIO can invoke this callback.
    time_stretcher.SetOutputSampleRate(sink->GetNativeSampleRate());
    sink->SetCallback(
        [this](s16* buffer, std::size_t num_frames) { OutputCallback(buffer, num_frames); });""")
edit(DSP,
     """    // Hold last emitted frame; this prevents popping.
    for (std::size_t i = frames_written; i < num_frames; i++) {
        std::memcpy(buffer + 2 * i, &last_frame[0], 2 * sizeof(s16));
    }""",
     """    // HINOKI: fade a starved stream to silence over up to 5 ms to avoid a held sample and clicks.
    if (frames_written < num_frames) {
        const auto fade = std::min<std::size_t>(num_frames - frames_written, native_sample_rate / 200);
        for (std::size_t i = 0; i < fade; ++i) {
            for (std::size_t channel = 0; channel < 2; ++channel) {
                buffer[2 * (frames_written + i) + channel] = static_cast<s16>(
                    static_cast<int>(last_frame[channel]) * static_cast<int>(fade - i - 1) /
                    static_cast<int>(fade));
            }
        }
        std::fill(buffer + 2 * (frames_written + fade), buffer + 2 * num_frames, s16{0});
        last_frame[0] = last_frame[1] = 0;
    }""")

# ---- 2e3. microphone ----
INP = "src/audio_core/input_details.cpp"
edit(INP, "namespace AudioCore {\nnamespace {\n", """namespace AudioCore {
#ifdef HAVE_HINOKI_SINK
// HINOKI: the iPhone's microphone (src/hinoki/mic_ios.mm), listed in the Cubeb slot
std::unique_ptr<Input> CreateHinokiInput(Core::System& system, std::string_view device_id);
#endif
namespace {
""")
edit(INP, "constexpr std::array input_details = {\n", """constexpr std::array input_details = {
#ifdef HAVE_HINOKI_SINK
    InputDetails{InputType::Cubeb, "Hinoki microphone", true, &CreateHinokiInput,
                 [] { return std::vector<std::string>{"iPhone microphone"}; }},
#endif
""")

# ---- 2f. common/apple_utils.mm is macOS only (Cocoa, NSScreen): iOS takes the refresh rate from UIScreen ----
edit("src/common/apple_utils.mm", """#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

namespace AppleUtils {

float GetRefreshRate() {""", """#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h> // HINOKI
#else
#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#endif
#import <Foundation/Foundation.h>

namespace AppleUtils {

#if TARGET_OS_IPHONE
float GetRefreshRate() {
    const NSInteger fps = [UIScreen mainScreen].maximumFramesPerSecond;
    return fps > 0 ? static_cast<float>(fps) : 60.f;
}
#else
float GetRefreshRate() {""")
edit("src/common/apple_utils.mm", """    return 60; // Something went wrong, so just return a generic value
}
""", """    return 60; // Something went wrong, so just return a generic value
}
#endif // HINOKI
""")

# ---- 2g. audio stretching: no sped-up sound after a stall ----
# A stall (a game loading, a level starting) left a backlog that the stretcher then played back fast
# until it drained: the music and effects raced for a second each time something new loaded. Hold the
# tempo through a stall, never play faster than the emulation runs, and drop a backlog past ~0.4 s.
TS = "src/audio_core/time_stretch.cpp"
edit(TS, '#include "common/logging/log.h"\n', '#include "common/logging/log.h"\n#include "common/settings.h" // HINOKI\n')
edit(TS, """    const double backlog_fullness = sound_touch->numSamples() / max_backlog;
    if (backlog_fullness > 4.0) {""", """    double backlog_fullness = sound_touch->numSamples() / max_backlog;
    // HINOKI: a backlog this long would be heard sped up: skip it once instead
    if (backlog_fullness > 1.5) {
        sound_touch->receiveSamples(
            static_cast<unsigned int>(sound_touch->numSamples() - max_backlog * 0.5));
        backlog_fullness = sound_touch->numSamples() / max_backlog;
    }
    // HINOKI: no samples for a while is a stall (loading), not slow emulation: keep the tempo
    static thread_local double hinoki_starved = 0.0;
    hinoki_starved = num_in == 0 ? hinoki_starved + time_delta : 0.0;
    const bool hinoki_stalled = hinoki_starved > 0.1;
    if (backlog_fullness > 4.0) {""")
edit(TS, """    stretch_ratio += lpf_gain * (current_ratio - stretch_ratio);

    // Place a lower limit of 5% speed. When a game boots up, there will be
    // many silence samples. These do not need to be timestretched.
    stretch_ratio = std::max(stretch_ratio, 0.05);""", """    if (!hinoki_stalled) { // HINOKI
        stretch_ratio += lpf_gain * (current_ratio - stretch_ratio);
    }

    // Place a lower limit of 5% speed. When a game boots up, there will be
    // many silence samples. These do not need to be timestretched.
    stretch_ratio = std::max(stretch_ratio, 0.05);
    // HINOKI: never faster than the emulation may run (full speed, or the fast forward speed)
    const double hinoki_limit = Settings::GetFrameLimit();
    stretch_ratio = std::min(stretch_ratio,
                             hinoki_limit <= 0 ? 4.0 : std::max(1.02, hinoki_limit / 100.0));""")

# ---- 2h. memory: the texture upload ring is shared memory on a phone ----
# 512 MiB of host-visible memory counts against the app's limit on iOS (unified memory); 128 MiB
# still holds the largest custom texture with its mipmaps
edit("src/video_core/renderer_vulkan/vk_texture_runtime.cpp",
     "constexpr u64 UPLOAD_BUFFER_SIZE = 512_MiB;",
     "constexpr u64 UPLOAD_BUFFER_SIZE = 128_MiB; // HINOKI: 512 MiB on desktop")

# ---- 2i. performance cores: iOS places threads by their quality of service ----
# Azahar's threads ran at the default QoS, so iOS was free to run the Vulkan worker (it records and
# submits every frame's GPU work) and the presentation thread on the efficiency cores. Named threads
# that pace the game get user-interactive (performance cores); shader builders user-initiated.
TH = "src/common/thread.cpp"
edit(TH, """#if !defined(_WIN32) || defined(_MSC_VER)
void SetCurrentThreadName(const char* name) {
#ifdef __APPLE__
    pthread_setname_np(name);""", """#if !defined(_WIN32) || defined(_MSC_VER)
void SetCurrentThreadName(const char* name) {
#ifdef __APPLE__
    pthread_setname_np(name);
    // HINOKI: the threads that pace the game on the performance cores
    {
        const std::string_view thread_name{name};
        if (thread_name == "VulkanWorker" || thread_name == "VulkanPresent" || thread_name == "Azahar") {
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        } else if (thread_name.find("Shader") != std::string_view::npos ||
                   thread_name.find("Pipeline") != std::string_view::npos ||
                   thread_name.find("Worker") != std::string_view::npos) {
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
        }
    }""")
edit(TH, """void SetCurrentThreadPriority(ThreadPriority new_priority) {
    pthread_t this_thread = pthread_self();
""", """void SetCurrentThreadPriority(ThreadPriority new_priority) {
#ifdef __APPLE__
    // HINOKI: on Apple platforms the QoS class decides the cores (and the priority)
    pthread_set_qos_class_self_np(new_priority >= ThreadPriority::High ? QOS_CLASS_USER_INTERACTIVE
                                  : new_priority == ThreadPriority::Normal ? QOS_CLASS_USER_INITIATED
                                                                           : QOS_CLASS_UTILITY,
                                  0);
    return;
#endif
    pthread_t this_thread = pthread_self();
""")
edit(TH, "#include <mach/mach.h>\n", "#include <mach/mach.h>\n#include <pthread.h>\n#include <pthread/qos.h> // HINOKI\n#include <string_view>\n")

# ---- 2j. triangle fans on the GPU ----
# Metal has no triangle fans, so MoltenVK reports none and every fan draw used to skip the GPU path:
# the CPU then ran the game's vertex shader for each vertex in the PICA interpreter, the slowest path
# Azahar has. Draw a fan as a triangle list instead (0,i,i+1), with an index buffer built here.
VKR = "src/video_core/renderer_vulkan/vk_rasterizer.cpp"
VKRH = "src/video_core/renderer_vulkan/vk_rasterizer.h"
edit(VKRH, """    /// Setup index array for AccelerateDrawBatch
    void SetupIndexArray();
""", """    /// Setup index array for AccelerateDrawBatch
    void SetupIndexArray();

    /// HINOKI: a triangle fan as a triangle list (no fans in Metal); returns the index count
    u32 HinokiSetupFanIndices(bool is_indexed);
    bool hinoki_fan_as_list = false;
""")
edit(VKR, """    pipeline_info.state.rasterization.topology.Assign(regs.pipeline.triangle_topology);
    if (regs.pipeline.triangle_topology == TriangleTopology::Fan &&
        !instance.IsTriangleFanSupported()) {
        LOG_DEBUG(Render_Vulkan,
                  "Skipping accelerated draw with unsupported triangle fan topology");
        return false;
    }
""", """    pipeline_info.state.rasterization.topology.Assign(regs.pipeline.triangle_topology);
    // HINOKI: no fans in Metal: the fan is drawn as a triangle list (HinokiSetupFanIndices)
    hinoki_fan_as_list = false;
    if (regs.pipeline.triangle_topology == TriangleTopology::Fan &&
        !instance.IsTriangleFanSupported()) {
        if (regs.pipeline.num_vertices < 3) {
            return true; // not a single triangle
        }
        hinoki_fan_as_list = true;
        pipeline_info.state.rasterization.topology.Assign(TriangleTopology::List);
    }
""")
edit(VKR, """bool RasterizerVulkan::AccelerateDrawBatchInternal(bool is_indexed) {
    if (is_indexed) {
        SetupIndexArray();
    }
""", """bool RasterizerVulkan::AccelerateDrawBatchInternal(bool is_indexed) {
    // HINOKI: a fan becomes an indexed triangle list
    u32 hinoki_count = regs.pipeline.num_vertices;
    s32 hinoki_vertex_offset = -static_cast<s32>(vertex_info.vs_input_index_min);
    if (hinoki_fan_as_list) {
        hinoki_count = HinokiSetupFanIndices(is_indexed);
        if (!is_indexed) {
            hinoki_vertex_offset = 0; // the vertex buffer starts at the fan's first vertex
        }
        is_indexed = true;
    } else if (is_indexed) {
        SetupIndexArray();
    }
""")
edit(VKR, """    const DrawParams params = {
        .vertex_count = regs.pipeline.num_vertices,
        .vertex_offset = -static_cast<s32>(vertex_info.vs_input_index_min),""", """    const DrawParams params = {
        .vertex_count = hinoki_count, // HINOKI
        .vertex_offset = hinoki_vertex_offset,""")
edit(VKR, """void RasterizerVulkan::SetupIndexArray() {
    const bool index_u8""", """u32 RasterizerVulkan::HinokiSetupFanIndices(bool is_indexed) {
    // HINOKI: fan (v0, v1, ..., vn-1) -> list (v0,v1,v2) (v0,v2,v3) ... in 32-bit indices
    const u32 count = regs.pipeline.num_vertices;
    const u32 triangles = count - 2;
    const u32 out_count = triangles * 3;
    const u32 out_size = out_count * sizeof(u32);

    const u8* index_data = nullptr;
    const bool index_u16 = regs.pipeline.index_array.format != 0;
    if (is_indexed) {
        index_data =
            memory.GetPhysicalPointer(regs.pipeline.vertex_attributes.GetPhysicalBaseAddress() +
                                      regs.pipeline.index_array.offset);
    }
    const auto source = [&](u32 i) -> u32 {
        if (!index_data) {
            return i;
        }
        if (index_u16) {
            u16 value;
            std::memcpy(&value, index_data + i * 2, sizeof(value));
            return value;
        }
        return index_data[i];
    };

    auto [index_ptr, index_offset, _] = stream_buffer.Map(out_size, 4);
    u32* out = reinterpret_cast<u32*>(index_ptr);
    const u32 first = source(0);
    for (u32 i = 0; i < triangles; i++) {
        out[i * 3 + 0] = first;
        out[i * 3 + 1] = source(i + 1);
        out[i * 3 + 2] = source(i + 2);
    }
    stream_buffer.Commit(out_size);

    scheduler.Record([this, index_offset = index_offset](vk::CommandBuffer cmdbuf) {
        cmdbuf.bindIndexBuffer(stream_buffer.Handle(), index_offset, vk::IndexType::eUint32);
    });
    return out_count;
}

void RasterizerVulkan::SetupIndexArray() {
    const bool index_u8""")

# ---- 2k. PICA shader JIT on iOS ----
# Vertex shaders the GPU can't run (geometry shader draws, immediate-mode draws) run on the CPU. On iOS
# that was always the interpreter: the shader JIT wanted memory that is writable and executable at
# once. Its code now goes into Hinoki's JIT pool (read-execute view plus a writable alias), many
# shaders to a region; if the pool can't lend any, that one shader falls back to the interpreter.
SJA = "src/video_core/shader/shader_jit_a64_compiler.cpp"
SJAH = "src/video_core/shader/shader_jit_a64_compiler.h"
edit(SJAH, """                reinterpret_cast<const std::byte*>(code_mem->ptr()) +
                    instruction_labels[offset].offset());""", """                hinoki_exec_base + instruction_labels[offset].offset()); // HINOKI""")
edit(SJAH, """    std::vector<u32> code_vec;
    std::unique_ptr<oaknut::CodeBlock> code_mem;
""", """    std::vector<u32> code_vec;
    std::unique_ptr<oaknut::CodeBlock> code_mem;
    // HINOKI: where the compiled code runs from (Hinoki's JIT pool on iOS, else code_mem)
    const std::byte* hinoki_exec_base = nullptr;
    std::shared_ptr<void> hinoki_pool_ref;
""")
edit(SJAH, "#include <optional>\n", "#include <memory> // HINOKI\n#include <optional>\n")
edit(SJA, "\nnamespace Pica::Shader {\n", r"""
// HINOKI: code memory lent by Hinoki (set by azh_init; null elsewhere)
extern "C" {
extern bool (*hinoki_jit_take)(std::size_t, void**, void**) __attribute__((weak));
extern void (*hinoki_jit_return)(void*, void*, std::size_t) __attribute__((weak));
}
#if defined(__APPLE__)
#include <libkern/OSCacheControl.h>
#endif
#include <mutex>

namespace {
// HINOKI: many compiled shaders share one 4 MiB region of Hinoki's JIT pool; the regions go back
// when the last shader using them is gone (the game ended)
struct HinokiShaderPool {
    struct Chunk {
        std::byte* rx;
        std::byte* rw;
        std::size_t size;
        std::size_t used;
    };
    std::mutex mutex;
    std::vector<Chunk> chunks;
    std::size_t live = 0;

    static bool Available() {
        return &hinoki_jit_take != nullptr && hinoki_jit_take != nullptr;
    }

    bool Take(std::size_t size, std::byte** rx, std::byte** rw) {
        std::scoped_lock lock{mutex};
        size = (size + 63) & ~std::size_t{63};
        for (auto& chunk : chunks) {
            if (chunk.size - chunk.used >= size) {
                *rx = chunk.rx + chunk.used;
                *rw = chunk.rw + chunk.used;
                chunk.used += size;
                live++;
                return true;
            }
        }
        const std::size_t chunk_size = std::max<std::size_t>(size, 4 * 1024 * 1024);
        void* x = nullptr;
        void* w = nullptr;
        if (!hinoki_jit_take(chunk_size, &x, &w)) {
            return false;
        }
        chunks.push_back({static_cast<std::byte*>(x), static_cast<std::byte*>(w), chunk_size, size});
        *rx = chunks.back().rx;
        *rw = chunks.back().rw;
        live++;
        return true;
    }

    void Release() {
        std::scoped_lock lock{mutex};
        if (live == 0 || --live != 0) {
            return;
        }
        for (const auto& chunk : chunks) {
            if (&hinoki_jit_return != nullptr && hinoki_jit_return != nullptr) {
                hinoki_jit_return(chunk.rx, chunk.rw, chunk.size);
            }
        }
        chunks.clear();
    }
};

HinokiShaderPool& GetHinokiShaderPool() {
    static HinokiShaderPool pool;
    return pool;
}
} // namespace

namespace Pica::Shader {
""")
edit(SJA, """    code_mem = std::make_unique<oaknut::CodeBlock>(code_size);
    code_mem->unprotect();

    program = reinterpret_cast<CompiledShader*>(reinterpret_cast<std::byte*>(code_mem->ptr()) +
                                                program_offset);

    // Copy to executable memory
    std::memcpy(code_mem->ptr(), code_vec.data(), code_vec.size() * sizeof(u32));

    // Memory is ready to execute
    code_mem->protect();
    code_mem->invalidate_all();
""", """    std::byte* rx = nullptr;
    std::byte* rw = nullptr;
    if (HinokiShaderPool::Available() && GetHinokiShaderPool().Take(code_size, &rx, &rw)) {
        // HINOKI: into Hinoki's JIT pool (write through the alias, run from the read-execute view)
        hinoki_pool_ref = std::shared_ptr<void>(reinterpret_cast<void*>(1),
                                                [](void*) { GetHinokiShaderPool().Release(); });
        std::memcpy(rw, code_vec.data(), code_size);
#if defined(__APPLE__)
        sys_icache_invalidate(rx, code_size);
#endif
        hinoki_exec_base = rx;
        program = reinterpret_cast<CompiledShader*>(rx + program_offset);
    } else {
    code_mem = std::make_unique<oaknut::CodeBlock>(code_size);
    code_mem->unprotect();

    program = reinterpret_cast<CompiledShader*>(reinterpret_cast<std::byte*>(code_mem->ptr()) +
                                                program_offset);

    // Copy to executable memory (HINOKI: through the writable view)
    std::memcpy(code_mem->wptr(), code_vec.data(), code_vec.size() * sizeof(u32));

    // Memory is ready to execute
    code_mem->protect();
    code_mem->invalidate_all();
    hinoki_exec_base = reinterpret_cast<const std::byte*>(code_mem->ptr()); // HINOKI
    }
""")
SJ = "src/video_core/shader/shader_jit.cpp"
edit(SJ, '#include "video_core/shader/shader_jit.h"\n', '#include "video_core/shader/shader_jit.h"\n#include "video_core/shader/shader_interpreter.h" // HINOKI\n')
edit(SJ, """        auto shader = std::make_unique<JitShader>();
        shader->Compile(&setup.GetProgramCode(), &setup.GetSwizzleData());
        setup.cached_shader = shader.get();
        cache.emplace_hint(iter, cache_key, std::move(shader));""", """        auto shader = std::make_unique<JitShader>();
        try {
            shader->Compile(&setup.GetProgramCode(), &setup.GetSwizzleData());
        } catch (const std::bad_alloc&) {
            // HINOKI: no code memory for it: this shader runs in the interpreter
            LOG_WARNING(HW_GPU, "Shader JIT: no code memory, using the interpreter for a shader");
            shader.reset();
        }
        setup.cached_shader = shader.get();
        cache.emplace_hint(iter, cache_key, std::move(shader));""")
edit(SJ, """    ASSERT(setup.cached_shader != nullptr);

    MICROPROFILE_SCOPE(GPU_Shader);
""", """    if (setup.cached_shader == nullptr) { // HINOKI: compiled without code memory
        static const InterpreterEngine interpreter;
        interpreter.Run(setup, state);
        return;
    }

    MICROPROFILE_SCOPE(GPU_Shader);
""")

# ---- 2k2. audio stretching never goes NaN ----
# RemoteIO sometimes asks for 0 frames. Process() then divided by zero: the stretch ratio became NaN
# (0 * inf in the low-pass filter) and stayed NaN, and SoundTouch looped forever on the audio thread.
# The next AudioOutputUnitStop (pause, quit, the game menu) waited for that thread on the main thread
# until iOS killed the app (0x8BADF00D). An empty request returns at once, and a ratio that isn't
# finite starts again from 1.
TS = "src/audio_core/time_stretch.cpp"
edit(TS, """                                   std::size_t num_out) {
    const double time_delta = static_cast<double>(num_out) / native_sample_rate; // seconds""", """                                   std::size_t num_out) {
    if (num_out == 0) { // HINOKI: nothing asked for (and no division by zero below)
        return 0;
    }
    const double time_delta = static_cast<double>(num_out) / native_sample_rate; // seconds""")
edit(TS, """                             hinoki_limit <= 0 ? 4.0 : std::max(1.02, hinoki_limit / 100.0));
    sound_touch->setTempo(stretch_ratio);""", """                             hinoki_limit <= 0 ? 4.0 : std::max(1.02, hinoki_limit / 100.0));
    if (!std::isfinite(stretch_ratio)) { // HINOKI: SoundTouch loops forever on a NaN tempo
        stretch_ratio = 1.0;
    }
    sound_touch->setTempo(stretch_ratio);""")

# ---- 2l. frame pacing that matches the screen ----
# The 3DS draws 59.83 frames a second and the phone's screen refreshes 60 (or 120) times. The 0.3%
# difference made a frame show twice every ~6 seconds: a small, regular hitch. Running 0.28% faster
# (inaudible; audio stretching absorbs it) gives every refresh a new frame. Hinoki turns it on and off.
PS = "src/core/perf_stats.cpp"
edit(PS, "\nnamespace Core {\n", """
// HINOKI: speed factor that matches the screen's refresh (set by Hinoki; null elsewhere)
extern "C" double (*hinoki_pace_scale)(void) __attribute__((weak));

namespace Core {
""")
edit(PS, """    double sleep_scale = Settings::GetFrameLimit() / 100.0;
""", """    double sleep_scale = Settings::GetFrameLimit() / 100.0;
    if (Settings::GetFrameLimit() == 100 && &hinoki_pace_scale != nullptr && hinoki_pace_scale) {
        sleep_scale *= hinoki_pace_scale(); // HINOKI
    }
""")

# ---- 2l2. the frame limiter wakes up in step with the display (display sync, Metal renderer) ----
# With the renderer's display link running, each frame's deadline is moved to just after the
# nearest refresh (Metal::SnapDeadlineToDisplay), so a frame is made right after a refresh and is
# ready well before the next one, instead of drifting through the refresh and missing it now and then.
edit(PS, """// HINOKI: speed factor that matches the screen's refresh (set by Hinoki; null elsewhere)
""", """// HINOKI: speed factor that matches the screen's refresh (set by Hinoki; null elsewhere)
namespace Hinoki {
extern std::chrono::steady_clock::time_point (*snap_deadline)(std::chrono::steady_clock::time_point) __attribute__((weak));
}
""")
edit(PS, """    if (frame_limiting_delta_err > microseconds::zero()) {
        if (wait_callback) {
            wait_callback(std::chrono::steady_clock::now() + frame_limiting_delta_err);
        } else {
            std::this_thread::sleep_for(frame_limiting_delta_err);
        }""", """    if (frame_limiting_delta_err > microseconds::zero()) {
        auto deadline = std::chrono::steady_clock::now() + frame_limiting_delta_err;
        if (&Hinoki::snap_deadline != nullptr && Hinoki::snap_deadline) { // HINOKI: display sync
            deadline = Hinoki::snap_deadline(deadline);
        }
        if (wait_callback) {
            wait_callback(deadline);
        } else {
            std::this_thread::sleep_until(deadline);
        }""")

# ---- 2m. MoltenVK settings are 32-bit booleans ----
# The settings were passed as pointers to C++ bools (1 byte) where MoltenVK reads 4: the other three
# bytes were whatever followed on the stack
VKP2 = "src/video_core/renderer_vulkan/vk_platform.cpp"
edit(VKP2, """    const auto synchronous_queue_submits = Settings::values.async_presentation.GetValue();
    // If the device is lost, make an attempt to resume if possible to avoid crashes.
    constexpr auto resume_lost_device = true;
    // Maximize concurrency to improve shader compilation performance.
    constexpr auto maximize_concurrent_compilation = true;""", """    const VkBool32 synchronous_queue_submits =
        Settings::values.async_presentation.GetValue() ? VK_TRUE : VK_FALSE; // HINOKI: VkBool32
    // If the device is lost, make an attempt to resume if possible to avoid crashes.
    const VkBool32 resume_lost_device = VK_TRUE;
    // Maximize concurrency to improve shader compilation performance.
    const VkBool32 maximize_concurrent_compilation = VK_TRUE;""")


# ---- 2n. caches and logs that survive iOS closing the app ----
# Azahar saves the driver pipeline cache only when a game shuts down cleanly, and writes its log
# file only on errors or at exit. On a phone the app is usually swiped away or killed in the
# background instead: every session compiled its pipelines again (hitches in the first minutes),
# and the last minutes of the log (the Perf lines) were lost.
BH = "src/common/logging/backend.h"
edit(BH, """/// Explictily stops the logger thread and flushes the buffers
void Stop();
""", """/// Explictily stops the logger thread and flushes the buffers
void Stop();

/// HINOKI: writes what the backends hold to disk now (the app may be killed without Stop)
void Flush();
""")
# HINOKI rewind: a save state in two halves, so the emulation thread only pays for copying the state
# out between two frames, and the compression runs on another thread
edit("src/core/core.h", """    bool LoadStateBuffer(std::vector<u8> buffer);
""", """    bool LoadStateBuffer(std::vector<u8> buffer);

    /// HINOKI: the state, not compressed (between two frames, like SaveState). size_hint: about how big
    /// the last one was, to grow the buffer once
    std::vector<u8> SaveStateRaw(std::size_t size_hint = 0) const;

    /// HINOKI: a state from SaveStateRaw made into what LoadStateBuffer takes. Any thread.
    std::vector<u8> PackStateBuffer(const std::vector<u8>& raw, int compression_level) const;
""")
edit("src/core/savestate.cpp", """bool System::LoadStateBuffer(std::vector<u8> buffer) {
""", """namespace {
// HINOKI: an output stream straight into a vector (an ostringstream keeps a second copy of the state)
class VectorStreamBuf final : public std::streambuf {
public:
    explicit VectorStreamBuf(std::vector<u8>& out_) : out{out_} {}

protected:
    int_type overflow(int_type c) override {
        if (c != traits_type::eof())
            out.push_back(static_cast<u8>(c));
        return c;
    }
    std::streamsize xsputn(const char* s, std::streamsize n) override {
        out.insert(out.end(), reinterpret_cast<const u8*>(s), reinterpret_cast<const u8*>(s) + n);
        return n;
    }

private:
    std::vector<u8>& out;
};
} // namespace

std::vector<u8> System::SaveStateRaw(std::size_t size_hint) const { // HINOKI
    if (app_loader && !app_loader->SupportsSaveStates()) {
        throw std::runtime_error("Savestates are not supported by the current application loader.");
    }
    std::vector<u8> raw;
    raw.reserve(size_hint + size_hint / 8);
    {
        VectorStreamBuf buffer{raw};
        std::ostream stream{&buffer};
        oarchive oa{stream};
        oa&* this;
    }
    return raw;
}

std::vector<u8> System::PackStateBuffer(const std::vector<u8>& raw, int compression_level) const { // HINOKI
    const auto data = std::span<const u8>{raw.data(), raw.size()};
    auto buffer = Common::Compression::CompressDataZSTD(data, compression_level);

    CSTHeader header{};
    header.filetype = header_magic_bytes;
    header.program_id = title_id;
    std::string rev_bytes;
    CryptoPP::StringSource ss(Common::g_scm_rev, true,
                              new CryptoPP::HexDecoder(new CryptoPP::StringSink(rev_bytes)));
    std::memcpy(header.revision.data(), rev_bytes.data(), sizeof(header.revision));
    header.time = std::chrono::duration_cast<std::chrono::seconds>(
                      std::chrono::system_clock::now().time_since_epoch())
                      .count();
    const std::string build_fullname = Common::g_build_fullname;
    std::memset(header.build_name.data(), 0, sizeof(header.build_name));
    std::memcpy(header.build_name.data(), build_fullname.c_str(),
                std::min(build_fullname.length(), sizeof(header.build_name) - 1));
    const std::string build_version = Common::g_build_version;
    std::memset(header.build_version.data(), 0, sizeof(header.build_version));
    std::memcpy(header.build_version.data(), build_version.c_str(),
                std::min(build_version.length(), sizeof(header.build_version) - 1));

    std::vector<u8> result(sizeof(header) + buffer.size());
    std::memcpy(result.data(), &header, sizeof(header));
    std::memcpy(result.data() + sizeof(header), buffer.data(), buffer.size());
    return result;
}

bool System::LoadStateBuffer(std::vector<u8> buffer) {
""")

# HINOKI TV mode: the second window (a TV) exists from the start but has no layer until a TV connects,
# so it is made at the first frame that needs it, and made anew when its layer changes
RV = "src/video_core/renderer_vulkan/renderer_vulkan.cpp"
edit(RV, """    if (secondary_window) {
        secondary_present_window_ptr = std::make_unique<PresentWindow>(
            *secondary_window, instance, scheduler, IsLowRefreshRate());
    }
}
""", """    if (secondary_window && secondary_window->GetWindowInfo().render_surface) { // HINOKI
        secondary_present_window_ptr = std::make_unique<PresentWindow>(
            *secondary_window, instance, scheduler, IsLowRefreshRate());
    }
}
""")
edit(RV, """    if (is_second_window) {
        if (secondary_present_window_ptr) {
            secondary_present_window_ptr->NotifySurfaceChanged();
        }
    } else {""", """    if (is_second_window) {
        if (secondary_present_window_ptr) {
#ifdef ANDROID
            secondary_present_window_ptr->NotifySurfaceChanged();
#else
            // HINOKI: a TV connected again (or went away): its window is made anew at the next frame
            // that shows it, once the last frame given to the old one has been presented
            secondary_present_window_ptr->WaitPresent();
            secondary_present_window_ptr.reset();
#endif
        }
    } else {""")
edit(RV, """    if (Settings::values.layout_option.GetValue() == Settings::LayoutOption::SeparateWindows) {
        ASSERT(secondary_window);
        const auto& secondary_layout = secondary_window->GetFramebufferLayout();
        if (!secondary_present_window_ptr) {""", """    if (Settings::values.layout_option.GetValue() == Settings::LayoutOption::SeparateWindows &&
        secondary_window->GetWindowInfo().render_surface) { // HINOKI: no TV layer, nothing to show it on
        ASSERT(secondary_window);
        const auto& secondary_layout = secondary_window->GetFramebufferLayout();
        if (!secondary_present_window_ptr) {""")
BC = "src/common/logging/backend.cpp"
# HINOKI: the 3DS log stops at 32 MiB (Azahar's own limit is 100 MiB): on a phone the log is for
# reports, and a flood that size only fills the storage
edit(BC, """        const auto write_limit = 100_MiB;
""", """        const auto write_limit = 32_MiB; // HINOKI
""")
edit(BC, """    static void Stop() {
        instance->StopBackendThread();
    }
""", """    static void Stop() {
        instance->StopBackendThread();
    }

    static void FlushBackends() { // HINOKI
        if (instance) {
            instance->ForEachBackend([](Backend& backend) { backend.Flush(); });
        }
    }
""")
edit(BC, """void Stop() {
    if (logging_initialized) {
        Impl::Stop();
    }
}
""", """void Stop() {
    if (logging_initialized) {
        Impl::Stop();
    }
}

void Flush() { // HINOKI
    if (logging_initialized) {
        Impl::FlushBackends();
    }
}
""")
RI = "src/video_core/rasterizer_interface.h"
edit(RI, """    virtual void SwitchDiskResources([[maybe_unused]] u64 title_id) {}
""", """    virtual void SwitchDiskResources([[maybe_unused]] u64 title_id) {}

    /// HINOKI: saves what is only written at shutdown (the Vulkan driver's pipeline cache)
    virtual void SaveDiskResources() {}
""")
VRH = "src/video_core/renderer_vulkan/vk_rasterizer.h"
edit(VRH, """    void SwitchDiskResources(u64 title_id) override;
""", """    void SwitchDiskResources(u64 title_id) override;
    void SaveDiskResources() override { pipeline_cache.HinokiSaveDriverCache(); } // HINOKI
""")
VPH = "src/video_core/renderer_vulkan/vk_pipeline_cache.h"
edit(VPH, """    void SaveDriverPipelineDiskCache();
""", """    void SaveDriverPipelineDiskCache();

public:
    /// HINOKI: once the compiles in flight are done (called while the game is paused)
    void HinokiSaveDriverCache() {
        pipeline_workers.WaitForRequests();
        shader_workers.WaitForRequests();
        SaveDriverPipelineDiskCache();
    }

private:
""")

print("Azahar prepared for Hinoki")

# ---- 2o. no IR self-check on every compiled block ----
# Dynarmic checks every IR block it compiles (argument types, use counts through a std::map) even in
# release builds: pure overhead on each compile, felt as hitches when a game reaches new code (a
# course loading, a menu opening). Debug builds keep it; Hinoki's own Dynarmic skips it the same way
# (vita3k/ios/patches/0008-dynarmic-no-ir-verification-in-release.patch)
edit("externals/dynarmic/src/dynarmic/ir/opt/verification_pass.cpp",
     "void VerificationPass(const IR::Block& block) {\n",
     "void VerificationPass(const IR::Block& block) {\n#ifdef NDEBUG\n    // HINOKI: release builds skip the self-check\n    (void)block;\n    return;\n#endif\n")

# ---- compressed 3DS files: a stronger zstd level when Hinoki's Compress button packs a game ----
# (zstd unpacks every level at the same speed; only packing takes longer, so CIA installs keep the
# default and the game page's Compress raises it while it runs)
edit("src/common/file_derived.cpp", "namespace FileUtil {\n",
     "namespace FileUtil {\n\n// HINOKI: the zstd level new compressed files get (Hinoki raises it for its Compress button)\n"
     "extern \"C\" int hinoki_z3ds_level;\nint hinoki_z3ds_level = ZSTD_CLEVEL_DEFAULT;\n", count=1)
edit("src/common/file_derived.cpp",
     "size_t init_result = ZSTD_seekable_initCStream(cstream, ZSTD_CLEVEL_DEFAULT, 0,",
     "size_t init_result = ZSTD_seekable_initCStream(cstream, hinoki_z3ds_level /* HINOKI */, 0,")

# ---- 3. the native Metal renderer (Neroli by JMillz269, GPLv3+; see metal/README.md) ----
# Built with -DENABLE_METAL=ON next to the Vulkan renderer; the 3DS setting graphics_api picks it.
metal = here / "metal" / "src"
for source in metal.rglob("*"):
    if source.is_file():
        target = root / "src" / source.relative_to(metal)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
print("  Metal renderer: copied")

edit("src/CMakeLists.txt", "if(ENABLE_VULKAN)\n    add_compile_definitions(ENABLE_VULKAN)\nendif()\n",
     "if(ENABLE_VULKAN)\n    add_compile_definitions(ENABLE_VULKAN)\nendif()\n"
     "# HINOKI: the native Metal renderer (from Neroli)\nif(ENABLE_METAL)\n    add_compile_definitions(ENABLE_METAL)\nendif()\n")

edit("src/common/settings.h", "    Vulkan = 2,\n", "    Vulkan = 2,\n    Metal = 3, // HINOKI\n")
edit("src/common/settings.h", "        GraphicsAPI::Software, GraphicsAPI::Vulkan, Keys::graphics_api};",
     "        GraphicsAPI::Software, GraphicsAPI::Metal /* HINOKI */, Keys::graphics_api};")
edit("src/common/settings.cpp", "    case GraphicsAPI::Vulkan:\n        return \"Vulkan\";\n",
     "    case GraphicsAPI::Vulkan:\n        return \"Vulkan\";\n    case GraphicsAPI::Metal: // HINOKI\n        return \"Metal\";\n")

edit("src/video_core/shader/generator/profile.h", "    u8 is_vulkan{};\n",
     "    u8 is_vulkan{};\n    u8 is_metal{}; // HINOKI\n")
edit("src/video_core/shader/generator/pica_fs_config.cpp", "    } else if (profile.is_vulkan) {\n",
     "    } else if (profile.is_vulkan || profile.is_metal) { // HINOKI: Metal's min/max ignore factors too\n")

edit("src/video_core/video_core.cpp",
     "#include \"video_core/renderer_vulkan/renderer_vulkan.h\"\n#endif\n",
     "#include \"video_core/renderer_vulkan/renderer_vulkan.h\"\n#endif\n"
     "#ifdef ENABLE_METAL // HINOKI\n#include \"video_core/renderer_metal/renderer_metal.h\"\n#endif\n")
edit("src/video_core/video_core.cpp",
     "    case Settings::GraphicsAPI::OpenGL:\n        return std::make_unique<OpenGL::RendererOpenGL>(system, pica, emu_window, secondary_window);\n#endif\n",
     "    case Settings::GraphicsAPI::OpenGL:\n        return std::make_unique<OpenGL::RendererOpenGL>(system, pica, emu_window, secondary_window);\n#endif\n"
     "#ifdef ENABLE_METAL // HINOKI\n    case Settings::GraphicsAPI::Metal:\n"
     "        return Metal::CreateRenderer(system, pica, emu_window, secondary_window);\n#endif\n")

edit("src/video_core/CMakeLists.txt", "    shader/generator/glsl_shader_decompiler.h\n",
     "    shader/generator/glsl_shader_decompiler.h\n"
     "    # HINOKI: the Metal Shading Language generators (Neroli)\n"
     "    shader/generator/msl_shader_decompiler.cpp\n    shader/generator/msl_shader_decompiler.h\n"
     "    shader/generator/msl_shader_gen.cpp\n    shader/generator/msl_shader_gen.h\n")
METAL_CMAKE = r'''# HINOKI: the native Metal renderer (Neroli, GPLv3+)
if (ENABLE_METAL)
    set(METAL_OBJCXX_SOURCES
        renderer_metal/mtl_instance.mm
        renderer_metal/mtl_pipeline_cache.mm
        renderer_metal/mtl_rasterizer.mm
        renderer_metal/mtl_rasterizer_cache.mm
        renderer_metal/mtl_scheduler.mm
        renderer_metal/mtl_stream_buffer.mm
        renderer_metal/mtl_texture_runtime.mm
        renderer_metal/renderer_metal.mm
    )
    target_sources(video_core PRIVATE
        ${METAL_OBJCXX_SOURCES}
        renderer_metal/mtl_common.h
        renderer_metal/mtl_instance.h
        renderer_metal/mtl_pipeline_cache.h
        renderer_metal/mtl_rasterizer.h
        renderer_metal/mtl_scheduler.h
        renderer_metal/mtl_stream_buffer.h
        renderer_metal/mtl_texture_runtime.h
        renderer_metal/mtl_utility_shaders.h
        renderer_metal/pica_to_mtl.h
        renderer_metal/renderer_metal.h
    )
    # The shader cache keeps generated MSL: a hash of what generates it marks the cache, so a build
    # that doesn't change the generators keeps every game's shaders
    file(GLOB METAL_SHADER_CACHE_INPUTS
        ${CMAKE_CURRENT_SOURCE_DIR}/shader/generator/*.cpp
        ${CMAKE_CURRENT_SOURCE_DIR}/shader/generator/*.h
        ${CMAKE_CURRENT_SOURCE_DIR}/shader/shader.h
        ${CMAKE_CURRENT_SOURCE_DIR}/pica/regs_*.h
        ${CMAKE_CURRENT_SOURCE_DIR}/pica/shader_setup.cpp
        ${CMAKE_CURRENT_SOURCE_DIR}/pica/shader_setup.h
        ${CMAKE_CURRENT_SOURCE_DIR}/renderer_metal/mtl_pipeline_cache.h
        ${CMAKE_CURRENT_SOURCE_DIR}/renderer_metal/mtl_pipeline_cache.mm)
    list(SORT METAL_SHADER_CACHE_INPUTS)
    set(METAL_SHADER_INPUT_HASHES "")
    foreach(METAL_SHADER_INPUT IN LISTS METAL_SHADER_CACHE_INPUTS)
        file(SHA256 ${METAL_SHADER_INPUT} METAL_SHADER_INPUT_HASH)
        string(APPEND METAL_SHADER_INPUT_HASHES ${METAL_SHADER_INPUT_HASH})
    endforeach()
    string(SHA256 METAL_SHADER_SOURCE_HASH "${METAL_SHADER_INPUT_HASHES}")
    string(SUBSTRING ${METAL_SHADER_SOURCE_HASH} 0 16 METAL_SHADER_SOURCE_HASH)
    set_property(SOURCE renderer_metal/mtl_pipeline_cache.mm APPEND PROPERTY
        COMPILE_DEFINITIONS METAL_SHADER_SOURCE_HASH=0x${METAL_SHADER_SOURCE_HASH}ULL)
    # Objective-C++ with ARC; precompiled headers are C++ only
    set_source_files_properties(${METAL_OBJCXX_SOURCES} PROPERTIES
        COMPILE_OPTIONS "-fobjc-arc"
        SKIP_PRECOMPILE_HEADERS ON)
    # MetalFX is weakly linked: it exists from iOS 16
    target_link_libraries(video_core PRIVATE "-framework Metal" "-framework QuartzCore"
                                             "-framework Foundation" "-weak_framework MetalFX")
endif()

if(ENABLE_SDL2)
'''
edit("src/video_core/CMakeLists.txt", "if(ENABLE_SDL2)\n", METAL_CMAKE)
print("Metal renderer ready")

# Recheck descriptor retirement using the refreshed GPU tick before allocating more pools.
RP = "src/video_core/renderer_vulkan/vk_resource_pool.cpp"
edit(RP, "#include <optional>\n", "#include <optional>\n#include <stdexcept> // HINOKI\n")
edit(RP, "[this, gpu_tick](std::size_t begin,", "[this, &gpu_tick](std::size_t begin, // HINOKI")
old = """    u32 current_pool = 0;
    vk::DescriptorSetAllocateInfo alloc_info = {
        .descriptorPool = *pools[current_pool],"""
new = """    // HINOKI: used descriptor sets are recycled; completed pools won't have space for a new batch.
    bool appended = false;
    vk::DescriptorSetAllocateInfo alloc_info = {
        .descriptorPool = *pools.back(),"""
edit(RP, old, new)
edit(RP, """        if (result == vk::Result::eErrorOutOfPoolMemory ||
            result == vk::Result::eErrorFragmentedPool) {
            current_pool++;
            if (current_pool == pools.size()) {
                LOG_INFO(Render_Vulkan, "Run out of pools, creating new one!");
                AppendDescriptorPool();
            }
            alloc_info.descriptorPool = *pools[current_pool];
        }""", """        // HINOKI: avoid spinning if the driver refuses a batch even in a fresh pool.
        if (appended || (result != vk::Result::eErrorOutOfPoolMemory &&
                         result != vk::Result::eErrorFragmentedPool)) {
            throw std::runtime_error("Descriptor allocation failed: " + vk::to_string(result));
        }
        LOG_INFO(Render_Vulkan, "Allocating another descriptor pool");
        AppendDescriptorPool();
        alloc_info.descriptorPool = *pools.back();
        appended = true;""")

# ---- 2p. vertices shaded on the CPU, on several cores, and measured ----
# Draws the GPU can't take (geometry shaders, immediate-mode vertices, a primitive assembler with
# vertices left over) run the PICA vertex shader on the CPU, one vertex after another on the
# emulation thread. Pilotwings Resort spent about 16 ms of every frame in the 3DS GPU's commands with
# nothing else to show for it (speed 58%). The vertex shader is the same function for every vertex
# of a draw, so the distinct vertices of a big draw are shaded on worker threads first, then handed
# to the primitive assembler / geometry shader in the draw's order, exactly as before (the results
# are the same: the old 64-entry cache only saved re-running it). Small draws keep the old loop.
# The time and the draws on this path are counted for the Perf line (Pica::hinoki_cpu_draws...).
PC = "src/video_core/pica/pica_core.cpp"
edit(PC, '#include "video_core/shader/shader.h"\n', r'''#include "video_core/shader/shader.h"
// HINOKI: parallel CPU vertex shading
#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <functional>
#include <mutex>
#include <thread>
#include <vector>
#if defined(__APPLE__)
#include <pthread.h>
#include <sys/qos.h>
#endif
''')
edit(PC, "\nnamespace Pica {\n", r'''
namespace Pica {

// HINOKI: what the CPU vertex path cost, read (and reset) by Hinoki's Perf line
std::atomic<uint64_t> hinoki_cpu_draws{0};
std::atomic<uint64_t> hinoki_cpu_vertices{0};
std::atomic<uint64_t> hinoki_cpu_ns{0};
std::atomic<uint64_t> hinoki_cpu_gs_draws{0};
std::atomic<uint64_t> hinoki_cpu_parallel_draws{0};

namespace {
// HINOKI: a few long-lived workers for CPU vertex shading. Run() hands out the items in chunks to
// the workers and the calling thread, and returns once every item is done.
class HinokiVertexPool {
public:
    static HinokiVertexPool& Get() {
        static HinokiVertexPool* pool = new HinokiVertexPool; // never destroyed: workers sleep at exit
        return *pool;
    }
    std::size_t Workers() const {
        return workers;
    }
    void Run(u32 count, const std::function<void(u32, u32)>& fn) {
        {
            std::scoped_lock lock{mutex};
            job = &fn;
            total = count;
            next.store(0, std::memory_order_relaxed);
            pending = workers;
            generation++;
        }
        wake.notify_all();
        Work();
        std::unique_lock lock{mutex};
        done.wait(lock, [this] { return pending == 0; });
        job = nullptr;
    }

private:
    static constexpr u32 CHUNK = 64;
    HinokiVertexPool() {
        const unsigned cores = std::max(2u, std::thread::hardware_concurrency());
        workers = std::min<std::size_t>(3, cores - 1);
        for (std::size_t i = 0; i < workers; i++) {
            std::thread([this] { Loop(); }).detach();
        }
    }
    void Work() {
        for (;;) {
            const u32 begin = next.fetch_add(CHUNK, std::memory_order_relaxed);
            if (begin >= total) {
                return;
            }
            (*job)(begin, std::min(begin + CHUNK, total));
        }
    }
    void Loop() {
#if defined(__APPLE__)
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        pthread_setname_np("Hinoki PICA vertices");
#endif
        u64 seen = 0;
        std::unique_lock lock{mutex};
        for (;;) {
            wake.wait(lock, [&] { return generation != seen; });
            seen = generation;
            lock.unlock();
            Work();
            lock.lock();
            if (--pending == 0) {
                done.notify_one();
            }
        }
    }
    std::mutex mutex;
    std::condition_variable wake;
    std::condition_variable done;
    const std::function<void(u32, u32)>* job = nullptr;
    u32 total = 0;
    std::atomic<u32> next{0};
    std::size_t pending = 0;
    std::size_t workers = 0;
    u64 generation = 0;
};

struct HinokiVertexScratch {
    std::vector<u32> stamp = std::vector<u32>(65536, 0);
    std::vector<u32> slot = std::vector<u32>(65536, 0);
    u32 stamp_now = 0;
    std::vector<u32> vertex_ids;
    std::vector<u32> first_index;
    std::vector<AttributeBuffer> outputs;
};
} // namespace
''')
edit(PC, """    // We cannot accelerate the draw, so load and execute the vertex shader for each vertex.
    LoadVertices(is_indexed);

    // Draw emitted triangles.
    rasterizer->DrawTriangles();
""", """    // We cannot accelerate the draw, so load and execute the vertex shader for each vertex.
    const auto hinoki_start = std::chrono::steady_clock::now(); // HINOKI: measured
    LoadVertices(is_indexed);

    // Draw emitted triangles.
    rasterizer->DrawTriangles();
    hinoki_cpu_ns.fetch_add(static_cast<u64>(std::chrono::duration_cast<std::chrono::nanoseconds>(
                                                 std::chrono::steady_clock::now() - hinoki_start)
                                                 .count()),
                            std::memory_order_relaxed);
    hinoki_cpu_draws.fetch_add(1, std::memory_order_relaxed);
    hinoki_cpu_vertices.fetch_add(regs.internal.pipeline.num_vertices, std::memory_order_relaxed);
    if (regs.internal.pipeline.use_gs == PipelineRegs::UseGS::Yes) {
        hinoki_cpu_gs_draws.fetch_add(1, std::memory_order_relaxed);
    }
""")
edit(PC, """    geometry_pipeline.Reconfigure();
    geometry_pipeline.Setup(shader_engine.get());
    ASSERT(!geometry_pipeline.NeedIndexInput() || is_indexed);
""", """    geometry_pipeline.Reconfigure();
    geometry_pipeline.Setup(shader_engine.get());
    ASSERT(!geometry_pipeline.NeedIndexInput() || is_indexed);

    // HINOKI: a big draw's distinct vertices are shaded on several cores first, then handed on in
    // the draw's order (same results as the loop below, which keeps the small draws)
    if (!debug_context && pipeline.num_vertices >= 192 && !geometry_pipeline.NeedIndexInput() &&
        HinokiVertexPool::Get().Workers() > 0) {
        static HinokiVertexScratch scratch;
        const u32 count = pipeline.num_vertices;
        scratch.vertex_ids.clear();
        scratch.first_index.clear();
        if (++scratch.stamp_now == 0) {
            std::fill(scratch.stamp.begin(), scratch.stamp.end(), 0u);
            scratch.stamp_now = 1;
        }
        for (u32 index = 0; index < count; ++index) {
            const u32 vertex = is_indexed
                                   ? (index_u16 ? index_address_16[index] : index_address_8[index])
                                   : (index + pipeline.vertex_offset);
            if (is_indexed) {
                if (scratch.stamp[vertex] == scratch.stamp_now) {
                    continue;
                }
                scratch.stamp[vertex] = scratch.stamp_now;
                scratch.slot[vertex] = static_cast<u32>(scratch.vertex_ids.size());
            }
            scratch.vertex_ids.push_back(vertex);
            scratch.first_index.push_back(index);
        }
        const u32 unique = static_cast<u32>(scratch.vertex_ids.size());
        if (scratch.outputs.size() < unique) {
            scratch.outputs.resize(unique);
        }
        const std::function<void(u32, u32)> shade = [&](u32 begin, u32 end) {
            ShaderUnit unit;
            AttributeBuffer input;
            for (u32 k = begin; k < end; ++k) {
                loader.LoadVertex(base_address, scratch.first_index[k], scratch.vertex_ids[k], input,
                                  input_default_attributes);
                unit.LoadInput(regs.internal.vs, input);
                shader_engine->Run(vs_setup, unit);
                unit.WriteOutput(regs.internal.vs, scratch.outputs[k]);
            }
        };
        HinokiVertexPool::Get().Run(unique, shade);
        hinoki_cpu_parallel_draws.fetch_add(1, std::memory_order_relaxed);
        for (u32 index = 0; index < count; ++index) {
            u32 k = index;
            if (is_indexed) {
                const u32 vertex = index_u16 ? index_address_16[index] : index_address_8[index];
                k = scratch.slot[vertex];
            }
            geometry_pipeline.SubmitVertex(scratch.outputs[k]);
        }
        return;
    }
""")
