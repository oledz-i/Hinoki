// Hinoki: Azahar's core behind a small C API (hinoki_azahar.h). Modelled on Azahar's Android
// frontend (src/android/app/src/main/jni): the same core calls, with a CAMetalLayer as the window.

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <deque>

#ifdef __APPLE__
#include <os/proc.h>
#endif
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <tuple>
#include <utility>
#include <vector>

#include <fmt/format.h>

#include "audio_core/dsp_interface.h"
#include "audio_core/sink_details.h"
#include "common/common_paths.h"
#include "common/file_derived.h"
#include "common/file_util.h"
#include "common/logging/backend.h"
#include "common/logging/filter.h"
#include "common/logging/log.h"
#include "common/scm_rev.h"
#include "common/settings.h"
#include "common/string_util.h"
#include "common/thread.h"
#include "common/vector_math.h"
#include "common/zstd_compression.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/file_sys/ncch_container.h"
#include "core/frontend/applets/default_applets.h"
#include "core/frontend/applets/swkbd.h"
#include "core/frontend/emu_window.h"
#include "core/frontend/input.h"
#include "core/hle/service/am/am.h"
#include "core/hle/service/cfg/cfg.h"
#include "core/hw/unique_data.h"
#include "core/hle/service/fs/archive.h"
#include "core/hle/service/service.h"
#include "core/loader/loader.h"
#include "core/loader/smdh.h"
#include "core/savestate.h"
#include "core/hle/kernel/kernel.h"
#include "network/network.h"
#include "network/room_member.h"
#include "input_common/main.h"
#include "video_core/gpu.h"
#include "video_core/rasterizer_interface.h"
#include "camera_ios.h"
#include "frame_generator.h"
#ifdef ENABLE_METAL
#include "video_core/renderer_metal/renderer_metal.h"
#endif

// The frame limiter's deadline moved onto the display's refresh grid (patched perf_stats.cpp,
// apply.py 2l2): set while the Metal renderer's display sync is on
namespace Hinoki {
std::chrono::steady_clock::time_point (*snap_deadline)(std::chrono::steady_clock::time_point) = nullptr;
}

extern "C" int hinoki_thermal_state(void); // camera_ios.mm


namespace Pica { // counted by the CPU vertex path (apply.py 2p)
extern std::atomic<uint64_t> hinoki_cpu_draws;
extern std::atomic<uint64_t> hinoki_cpu_vertices;
extern std::atomic<uint64_t> hinoki_cpu_ns;
extern std::atomic<uint64_t> hinoki_cpu_gs_draws;
extern std::atomic<uint64_t> hinoki_cpu_parallel_draws;
} // namespace Pica

namespace {
#ifdef ENABLE_METAL
// The native Metal renderer's speed options, as Neroli ships them (its defaults): faster shader math
// and lighting, hidden surface removal, reused vertices and textures, and display sync (frames made
// in step with the display, a steady 30 for games that run at 30). "metal_fast" off keeps the exact
// shader math for a game that draws wrong with it.
bool g_metal_fast = true;
bool g_display_sync = true;

void ApplyMetalQuality() {
    Metal::QualityOptions options = Metal::GetQualityOptions();
    options.fast_math = g_metal_fast;
    options.fast_lighting = g_metal_fast;
    options.lut_textures = g_metal_fast;
    options.fast_color = g_metal_fast;
    options.fast_functions = g_metal_fast;
    options.half_interpolants = g_metal_fast;
    options.vertex_fast_functions = g_metal_fast;
    // fast math in vertex shaders assumes no NaN: only without the accurate multiplication
    options.vertex_fast_math = g_metal_fast && !Settings::values.shaders_accurate_mul.GetValue();
    options.untracked_buffers = true;
    options.vertex_reuse = true;
    options.texture_pool = true;
    options.vertex_depth = true;
    options.conservative_w_depth = true;
    options.draw_optimizations = true;
    options.wait_for_gpu = true;
    options.async_depth_readback = true;
    options.hold_frames_for_shaders = true;
    options.shader_wait_us = 2000;
    options.max_anisotropy = 1;
    options.display_sync = g_display_sync;
    options.steady_thirty = g_display_sync;
    options.present_every_refresh = g_display_sync;
    options.frame_generation_display_paced = g_display_sync;
    Metal::SetQualityOptions(options);
    Hinoki::snap_deadline = g_display_sync ? &Metal::SnapDeadlineToDisplay : nullptr;
}
#endif
} // namespace
#include "video_core/renderer_base.h"

#include "hinoki_azahar.h"

// The 3DS system language for the next game (Service::CFG::SystemLanguage, -1 for the default)
static std::atomic<int> g_system_language{ -1 };

// ---- What Hinoki lends the core (read by the patched oaknut, dynarmic setup and Vulkan loader) ----
extern "C" {
bool (*hinoki_jit_take)(std::size_t, void**, void**) = nullptr;
void (*hinoki_jit_return)(void*, void*, std::size_t) = nullptr;
std::size_t (*hinoki_jit_cache_size)(void) = nullptr;
void* hinoki_vk_get_instance_proc_addr = nullptr;
double (*hinoki_pace_scale)(void) = nullptr;
}

namespace {
// Frame pacing that matches the screen (core/perf_stats.cpp): the 3DS refreshes at
// 268111856 / 4481136 = 59.83 Hz, a phone at 60 or 120 Hz. Running 0.28% faster gives every refresh
// a new frame instead of showing one twice every ~6 seconds.
std::atomic<bool> g_match_display{true};
double PaceScale() {
    constexpr double kThreeDSRefresh = 268111856.0 / 4481136.0;
    return g_match_display.load(std::memory_order_relaxed) ? 60.0 / kThreeDSRefresh : 1.0;
}
} // namespace

namespace {

azh_host g_host{};

char* dup(const std::string& text) {
    char* out = static_cast<char*>(std::malloc(text.size() + 1));
    std::memcpy(out, text.c_str(), text.size() + 1);
    return out;
}

std::string json_escape(const std::string& in) {
    std::string out;
    out.reserve(in.size() + 8);
    for (const unsigned char c : in) {
        switch (c) {
        case '"':
            out += "\\\"";
            break;
        case '\\':
            out += "\\\\";
            break;
        case '\n':
            out += "\\n";
            break;
        case '\r':
        case '\t':
            out += ' ';
            break;
        default:
            if (c < 0x20)
                out += fmt::format("\\u{:04x}", c);
            else
                out += static_cast<char>(c);
        }
    }
    return out;
}

// ---- Input: state set by Hinoki, read by the core through "engine:hinoki" devices ----
std::atomic<uint32_t> g_buttons{0};
// Turbo (accessibility): these buttons press and release by themselves about 12 times a second while held
std::atomic<uint32_t> g_turbo{0};
std::array<std::atomic<float>, 4> g_sticks{}; // circle x, y, c-stick x, y
std::array<std::atomic<float>, 6> g_motion{}; // gyro xyz, accel xyz
// When the game last read the motion sensors (steady clock, ns). The core reads them only while the game
// has the accelerometer or gyroscope switched on, so the app runs the phone's sensors only then.
std::atomic<int64_t> g_motion_read_ns{0};

class HinokiButton final : public Input::ButtonDevice {
public:
    explicit HinokiButton(uint32_t bit_) : bit(bit_) {}
    bool GetStatus() const override {
        if ((g_buttons.load(std::memory_order_relaxed) & bit) == 0)
            return false;
        if ((g_turbo.load(std::memory_order_relaxed) & bit) == 0)
            return true;
        const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                            std::chrono::steady_clock::now().time_since_epoch())
                            .count();
        return ((ms / 40) & 1) == 0;
    }

private:
    uint32_t bit;
};

class HinokiStick final : public Input::AnalogDevice {
public:
    explicit HinokiStick(int index_) : index(index_) {}
    std::tuple<float, float> GetStatus() const override {
        return {g_sticks[index * 2].load(std::memory_order_relaxed),
                g_sticks[index * 2 + 1].load(std::memory_order_relaxed)};
    }

private:
    int index;
};

class HinokiMotion final : public Input::MotionDevice {
public:
    std::tuple<Common::Vec3<float>, Common::Vec3<float>> GetStatus() const override {
        g_motion_read_ns.store(std::chrono::steady_clock::now().time_since_epoch().count(), std::memory_order_relaxed);
        const Common::Vec3<float> gyro{g_motion[0].load(), g_motion[1].load(), g_motion[2].load()};
        const Common::Vec3<float> accel{g_motion[3].load(), g_motion[4].load(), g_motion[5].load()};
        return {accel, gyro};
    }
};

class ButtonFactory final : public Input::Factory<Input::ButtonDevice> {
public:
    std::unique_ptr<Input::ButtonDevice> Create(const Common::ParamPackage& params) override {
        return std::make_unique<HinokiButton>(static_cast<uint32_t>(params.Get("bit", 0)));
    }
};

class StickFactory final : public Input::Factory<Input::AnalogDevice> {
public:
    std::unique_ptr<Input::AnalogDevice> Create(const Common::ParamPackage& params) override {
        return std::make_unique<HinokiStick>(std::clamp(params.Get("stick", 0), 0, 1));
    }
};

class MotionFactory final : public Input::Factory<Input::MotionDevice> {
public:
    std::unique_ptr<Input::MotionDevice> Create(const Common::ParamPackage&) override {
        return std::make_unique<HinokiMotion>();
    }
};

void SetUpInputProfile() {
    using namespace Settings::NativeButton;
    const std::array<std::pair<Values, uint32_t>, 15> map{{
        {A, AZH_A},
        {B, AZH_B},
        {X, AZH_X},
        {Y, AZH_Y},
        {Up, AZH_UP},
        {Down, AZH_DOWN},
        {Left, AZH_LEFT},
        {Right, AZH_RIGHT},
        {L, AZH_L},
        {R, AZH_R},
        {Start, AZH_START},
        {Select, AZH_SELECT},
        {ZL, AZH_ZL},
        {ZR, AZH_ZR},
        {Home, AZH_HOME},
    }};
    auto& profile = Settings::values.current_input_profile;
    for (auto& button : profile.buttons)
        button.clear();
    for (const auto& [button, bit] : map)
        profile.buttons[button] = fmt::format("engine:hinoki,bit:{}", bit);
    profile.analogs[Settings::NativeAnalog::CirclePad] = "engine:hinoki,stick:0";
    profile.analogs[Settings::NativeAnalog::CStick] = "engine:hinoki,stick:1";
    profile.motion_device = "engine:hinoki";
    profile.touch_device = "engine:emu_window";
    profile.use_touch_from_button = false;
    profile.use_touchpad = false;
}

// ---- The 3DS software keyboard: the game asks for text, Hinoki shows iOS's own keyboard ----
// The core calls Execute on the emulation thread when a game opens its keyboard (naming a Mii, a save
// file, a message). It tells Hinoki (AZH_EVENT_KEYBOARD, the request as JSON) and returns at once: the
// game keeps running behind the prompt. The answer comes back through azh_keyboard_result on any
// thread; the emulation thread gives it to the applet between two frames, so the applet's state is
// only ever touched there.
std::mutex g_keyboard_mutex;
azh_event_fn g_keyboard_events = nullptr;
void* g_keyboard_context = nullptr;
struct KeyboardAnswer {
    std::string text;
    int button = 0;
};
std::optional<KeyboardAnswer> g_keyboard_answer;
std::atomic<bool> g_keyboard_answered{false};

std::string KeyboardErrorText(Frontend::ValidationError error, unsigned max_length) {
    using Frontend::ValidationError;
    switch (error) {
    case ValidationError::MaxDigitsExceeded:
        return "There are too many digits.";
    case ValidationError::AtSignNotAllowed:
        return "The @ sign can't be used here.";
    case ValidationError::PercentNotAllowed:
        return "The % sign can't be used here.";
    case ValidationError::BackslashNotAllowed:
        return "The \\ sign can't be used here.";
    case ValidationError::ProfanityNotAllowed:
    case ValidationError::CallbackFailed:
        return "The game doesn't accept that text.";
    case ValidationError::FixedLengthRequired:
        return fmt::format("Enter exactly {} characters.", max_length);
    case ValidationError::MaxLengthExceeded:
        return fmt::format("That is too long (up to {} characters).", max_length);
    case ValidationError::BlankInputNotAllowed:
        return "The text can't be blank.";
    case ValidationError::EmptyInputNotAllowed:
        return "Enter some text first.";
    default:
        return "The game doesn't accept that.";
    }
}

class HinokiKeyboard final : public Frontend::SoftwareKeyboard {
public:
    void Execute(const Frontend::KeyboardConfig& config_) override {
        Frontend::SoftwareKeyboard::Execute(config_);
        Show({}, std::exchange(pending_error, {}));
    }

    // The game's own check refused the text. It opens the keyboard again right after (Execute), and
    // that request carries this message.
    void ShowError(const std::string& error) override {
        LOG_INFO(Frontend, "Keyboard: the game refused the text: {}", error);
        pending_error = error.empty() ? std::string{"The game doesn't accept that text."} : error;
    }

    // The player's answer (emulation thread). Text the game won't take opens the keyboard again with
    // what they typed and why.
    void Answer(const std::string& text, int button) {
        const auto error = Finalize(text, static_cast<u8>(std::clamp(button, 0, 2)));
        if (error != Frontend::ValidationError::None)
            Show(text, KeyboardErrorText(error, config.max_text_length));
    }

private:
    void Show(const std::string& text, const std::string& message) {
        using Frontend::ButtonConfig;
        // button_text holds the game's own labels: left, middle, right
        const auto label = [&](std::size_t index, const char* fallback) {
            return json_escape(index < config.button_text.size() && !config.button_text[index].empty()
                                   ? config.button_text[index]
                                   : std::string{fallback});
        };
        std::string buttons;
        switch (config.button_config) {
        case ButtonConfig::Triple:
            buttons = fmt::format(R"(["{}","{}","{}"])", label(0, Frontend::SWKBD_BUTTON_CANCEL),
                                  label(1, Frontend::SWKBD_BUTTON_FORGOT),
                                  label(2, Frontend::SWKBD_BUTTON_OKAY));
            break;
        case ButtonConfig::Dual:
            buttons = fmt::format(R"(["{}","{}"])", label(0, Frontend::SWKBD_BUTTON_CANCEL),
                                  label(2, Frontend::SWKBD_BUTTON_OKAY));
            break;
        default: // one button, or none: Ok
            buttons = fmt::format(R"(["{}"])", label(2, Frontend::SWKBD_BUTTON_OKAY));
            break;
        }
        const char* type = "normal";
        switch (config.type) {
        case Frontend::KeyboardType::QWERTY:
            type = "qwerty";
            break;
        case Frontend::KeyboardType::NumPad:
            type = "numpad";
            break;
        case Frontend::KeyboardType::Western:
            type = "western";
            break;
        default:
            break;
        }
        const char* accept = "anything";
        switch (config.accept_mode) {
        case Frontend::AcceptedInput::NotEmpty:
            accept = "notEmpty";
            break;
        case Frontend::AcceptedInput::NotEmptyAndNotBlank:
            accept = "notEmptyNotBlank";
            break;
        case Frontend::AcceptedInput::NotBlank:
            accept = "notBlank";
            break;
        case Frontend::AcceptedInput::FixedLength:
            accept = "fixed";
            break;
        default:
            break;
        }
        const std::string json = fmt::format(
            R"({{"type":"{}","buttons":{},"hint":"{}","text":"{}","error":"{}","max":{},"digits":{},)"
            R"("multiline":{},"accept":"{}","noAt":{},"noPercent":{},"noBackslash":{}}})",
            type, buttons, json_escape(config.hint_text), json_escape(text), json_escape(message),
            config.max_text_length, config.filters.prevent_digit ? static_cast<int>(config.max_digits) : -1,
            config.multiline_mode, accept, config.filters.prevent_at, config.filters.prevent_percent,
            config.filters.prevent_backslash);
        std::scoped_lock lock{g_keyboard_mutex};
        if (g_keyboard_events) {
            g_keyboard_events(g_keyboard_context, AZH_EVENT_KEYBOARD, 0, 0, json.c_str());
        } else {
            // Nobody to ask (the session is ending): answer with nothing so the game can go on
            LOG_WARNING(Frontend, "Keyboard: no one to ask");
            Finalize({}, 0);
        }
    }

    std::string pending_error;
};

std::shared_ptr<HinokiKeyboard> g_keyboard; // the emulation thread's

// Emulation thread, between two frames: the player's answer to the game
void PumpKeyboard() {
    if (!g_keyboard_answered.load(std::memory_order_acquire))
        return;
    std::optional<KeyboardAnswer> answer;
    {
        std::scoped_lock lock{g_keyboard_mutex};
        answer = std::move(g_keyboard_answer);
        g_keyboard_answer.reset();
        g_keyboard_answered = false;
    }
    if (answer && g_keyboard)
        g_keyboard->Answer(answer->text, answer->button);
}

// The session ends: nobody is listening any more
void ReleaseKeyboard() {
    std::scoped_lock lock{g_keyboard_mutex};
    g_keyboard_events = nullptr;
    g_keyboard_context = nullptr;
    g_keyboard_answer.reset();
    g_keyboard_answered = false;
    g_keyboard.reset();
}

// TV mode: the top screen on a TV, the bottom (touch) screen on the phone. While it is on, the layout
// is Azahar's separate windows (whatever the player picked comes back after) and nothing is upright.
std::atomic<bool> g_tv_active{false};

// ---- The window: a CAMetalLayer the renderer presents to ----
// The game's own window is the phone's; a second one (secondary) is made with it for a TV and has no
// layer until one connects (azh_set_tv).
class EmuWindow_Hinoki final : public Frontend::EmuWindow {
public:
    EmuWindow_Hinoki(void* layer, int width_, int height_, float scale, bool portrait_, bool secondary = false)
        : Frontend::EmuWindow(secondary), width(width_), height(height_), portrait(portrait_) {
        window_info.type = Frontend::WindowSystemType::MacOS;
        window_info.render_surface = layer;
        window_info.render_surface_scale = scale;
        UpdateCurrentFramebufferLayout(width, height, Portrait());
    }

    void SetSurface(void* layer) {
        window_info.render_surface = layer;
    }

    /// The layout again, for the current settings
    void Refresh() {
        UpdateCurrentFramebufferLayout(width, height, Portrait());
    }

    void PollEvents() override {}

    std::unique_ptr<Frontend::GraphicsContext> CreateSharedContext() const override {
        return std::make_unique<Frontend::GraphicsContext>();
    }

    void Resize(int width_, int height_, float scale, bool portrait_) {
        width = width_;
        height = height_;
        portrait = portrait_;
        window_info.render_surface_scale = scale;
        UpdateCurrentFramebufferLayout(width, height, Portrait());
    }

    /// Upright layouts don't apply while the screens are split between the phone and a TV
    bool Portrait() const {
        return portrait && !g_tv_active.load(std::memory_order_relaxed);
    }

private:
    int width;
    int height;
    bool portrait;
};

// ---- The running game ----
std::mutex g_session_mutex; // boot and stop
std::thread g_emu_thread;
std::unique_ptr<EmuWindow_Hinoki> g_window;
std::unique_ptr<EmuWindow_Hinoki> g_tv_window; // the second window (a TV), made with g_window
std::mutex g_window_mutex; // the windows between the UI thread and the emulation thread
struct TVChange {
    void* layer; // nullptr: the TV went away
    int width;
    int height;
    float scale;
};
std::optional<TVChange> g_tv_change;
// The player's layout while TV mode replaces it (written under g_window_mutex)
Settings::LayoutOption g_tv_saved_layout = Settings::LayoutOption::LargeScreen;
bool g_tv_saved_swap = false;
struct SurfaceChange {
    int width;
    int height;
    float scale;
    bool portrait;
};
std::optional<SurfaceChange> g_surface_change;
bool g_layout_update = false;
std::atomic<bool> g_window_update_pending{false};
std::atomic<bool> g_stop{false};
std::atomic<bool> g_running{false};
std::atomic<bool> g_paused{false};
std::mutex g_pause_mutex;
std::condition_variable g_pause_cv;
std::atomic<double> g_fps{0.0};
std::atomic<double> g_speed{0.0};
std::atomic<u64> g_program_id{0};
// A save state asked for by the player: 0 none, 1 save, 2 load (done by the emulation thread)
// Zero is idle. The low bits hold the operation; the rest hold the slot.
std::atomic<unsigned> g_state_request{0};

const char* StatusText(Core::System::ResultStatus status, const std::string& details) {
    using Status = Core::System::ResultStatus;
    static thread_local std::string text;
    switch (status) {
    case Status::ErrorGetLoader:
        text = "This file is not a 3DS game Hinoki can open.";
        break;
    case Status::ErrorLoader_ErrorEncrypted:
        text = "This game is still encrypted. Import it again with your keys added (Settings › 3DS › "
               "Keys) so Hinoki can decrypt it.";
        break;
    case Status::ErrorLoader_ErrorInvalidFormat:
        text = "The file is damaged or not a supported format.";
        break;
    case Status::ErrorLoader_ErrorGbaTitle:
        text = "GBA Virtual Console titles are not supported.";
        break;
    case Status::ErrorSystemFiles:
        text = "This game needs 3DS system files that are missing: " + details;
        break;
    case Status::ErrorN3DSApplication:
        text = "This game needs a New 3DS: turn on New 3DS mode in Settings › 3DS.";
        break;
    case Status::ErrorCoreExceptionRaised:
        text = "The game crashed: " + details;
        break;
    case Status::ErrorArticDisconnected:
        text = "Lost the connection to your 3DS (Artic Base). Check that Artic Base is still running and "
               "both are on the same Wi-Fi, then open the game again." +
               (details.empty() ? std::string() : " (" + details + ")");
        break;
    case Status::ErrorShaderCacheCrash:
        text = "The shader cache of this game was being built when the app last closed. If the game "
               "closes again, clear the 3DS shader cache in Settings › 3DS.";
        break;
    default:
        text = details.empty() ? fmt::format("The game could not run (error {}).",
                                              static_cast<int>(status))
                               : details;
        break;
    }
    return text.c_str();
}

// ---- Rewind: the game kept a few seconds apart in memory, to go back to one of them ----
// The emulation thread only copies the state out between two frames (a few milliseconds); another
// thread compresses it. Kept in memory, at most kRewindPoints of them and kRewindBytes together, so
// a minute or two back. Off unless the player turns it on (rewind_interval, seconds).
constexpr std::size_t kRewindPoints = 6;
constexpr std::size_t kRewindBytes = 192ull * 1024 * 1024;
struct RewindPoint {
    std::chrono::steady_clock::time_point taken;
    std::vector<u8> state; // as LoadStateBuffer takes it
};
std::mutex g_rewind_mutex;
std::deque<RewindPoint> g_rewind; // oldest first
std::atomic<int> g_rewind_interval{0};
std::atomic<int> g_rewind_request{-1}; // which point to go back to (0 the newest), -1 none
std::atomic<bool> g_rewind_packing{false};
std::atomic<unsigned> g_rewind_generation{0}; // a new session: packs still running are for the old one
std::chrono::steady_clock::time_point g_rewind_last{}; // emulation thread
std::size_t g_rewind_raw_size = 0;                      // emulation thread
unsigned g_rewind_logged = 0;                           // emulation thread

bool InRoom() {
    auto member = Network::GetRoomMember().lock();
    return member && member->IsConnected();
}

// Any thread: forgets the moments kept (and those still being compressed)
void ClearRewindPoints() {
    ++g_rewind_generation;
    std::scoped_lock lock{g_rewind_mutex};
    g_rewind.clear();
    g_rewind_request = -1;
}

// A session starts or ends (the emulation thread, or before it runs)
void ClearRewind() {
    ClearRewindPoints();
    g_rewind_last = {};
}

void MaybeTakeRewindPoint(Core::System& system) {
    const int interval = g_rewind_interval.load(std::memory_order_relaxed);
    if (interval <= 0)
        return;
    const auto now = std::chrono::steady_clock::now();
    if (g_rewind_last == std::chrono::steady_clock::time_point{}) {
        g_rewind_last = now; // the first one an interval after the game starts
        return;
    }
    if (now - g_rewind_last < std::chrono::seconds(interval) || g_rewind_packing.load())
        return;
    // a game reading or writing its files can't be saved this frame; an online room can't load one
    if (system.Kernel().AreAsyncOperationsPending() || InRoom())
        return;
    // Not when memory is short: the raw state (128 or 256 MB) is held until it is compressed
    const std::size_t needed = std::max<std::size_t>(g_rewind_raw_size, 160ull * 1024 * 1024) * 2 + 512ull * 1024 * 1024;
    if (os_proc_available_memory() < needed) {
        g_rewind_last = now;
        return;
    }
    g_rewind_last = now;
    const auto start = std::chrono::steady_clock::now();
    std::vector<u8> raw;
    try {
        raw = system.SaveStateRaw(g_rewind_raw_size);
    } catch (const std::exception& e) {
        LOG_WARNING(Frontend, "Rewind: the state could not be taken ({}), rewind is off for this game", e.what());
        g_rewind_interval = 0;
        return;
    }
    g_rewind_raw_size = raw.size();
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
    if (g_rewind_logged < 3 || ms > 50.0) {
        g_rewind_logged++;
        LOG_INFO(Frontend, "Rewind: state copied in {:.1f} ms ({} MiB)", ms, raw.size() >> 20);
    }
    g_rewind_packing = true;
    const unsigned generation = g_rewind_generation.load();
    std::thread([&system, raw = std::move(raw), generation, now]() mutable {
        Common::SetCurrentThreadName("HinokiRewind");
        std::vector<u8> packed;
        try {
            packed = system.PackStateBuffer(raw, 1);
        } catch (const std::exception& e) {
            LOG_WARNING(Frontend, "Rewind: the state could not be compressed ({})", e.what());
        }
        raw = {}; // let go of the big one before keeping the small one
        if (!packed.empty() && generation == g_rewind_generation.load()) {
            std::scoped_lock lock{g_rewind_mutex};
            g_rewind.push_back({now, std::move(packed)});
            std::size_t total = 0;
            for (const auto& point : g_rewind)
                total += point.state.size();
            while (!g_rewind.empty() && (g_rewind.size() > kRewindPoints || total > kRewindBytes)) {
                total -= g_rewind.front().state.size();
                g_rewind.pop_front();
            }
        }
        g_rewind_packing = false;
    }).detach();
}

void HandleRewind(Core::System& system, azh_event_fn events, void* context) {
    const int index = g_rewind_request.exchange(-1);
    if (index < 0)
        return;
    const auto send = [&](const char* text) {
        if (events)
            events(context, AZH_EVENT_STATE, 2, index, text);
    };
    if (InRoom()) {
        send("Rewind is off while you are in an online room.");
        return;
    }
    if (system.Kernel().AreAsyncOperationsPending()) {
        send("The game was busy (reading or saving). Try again in a moment.");
        return;
    }
    std::vector<u8> state;
    {
        std::scoped_lock lock{g_rewind_mutex};
        if (index >= static_cast<int>(g_rewind.size())) {
            send("That moment is no longer kept.");
            return;
        }
        // newest first for the player; what came after the chosen moment goes (it didn't happen now)
        const std::size_t at = g_rewind.size() - 1 - static_cast<std::size_t>(index);
        state = g_rewind[at].state;
        g_rewind.erase(g_rewind.begin() + static_cast<std::ptrdiff_t>(at) + 1, g_rewind.end());
    }
    try {
        LOG_INFO(Frontend, "Rewind: back {} step(s)", index + 1);
        if (!system.LoadStateBuffer(std::move(state))) {
            send("That moment could not be loaded.");
            return;
        }
        g_rewind_last = std::chrono::steady_clock::now();
        send(nullptr);
    } catch (const std::exception& e) {
        LOG_ERROR(Frontend, "Rewind: {}", e.what());
        send("That moment could not be loaded.");
    }
}

// A save state between two frames: what RunLoop does with Signal::Save/Load, done here so it also
// works while the game is paused and Hinoki hears how it went
void HandleStateRequest(Core::System& system, azh_event_fn events, void* context,
                        std::chrono::steady_clock::time_point& waiting_since) {
    const unsigned request = g_state_request.load();
    if (request == 0) {
        waiting_since = {};
        return;
    }
    const auto now = std::chrono::steady_clock::now();
    if (waiting_since == std::chrono::steady_clock::time_point{})
        waiting_since = now;
    const int slot = static_cast<int>(request >> 2);
    const int kind = (request & 3) == 1 ? 0 : 1;
    const auto send = [&](const char* text) {
        if (events)
            events(context, AZH_EVENT_STATE, kind, slot, text);
    };
    if (system.Kernel().AreAsyncOperationsPending()) {
        if (now - waiting_since < std::chrono::seconds(5))
            return; // the game is reading or writing: in a frame or two
        g_state_request = 0;
        waiting_since = {};
        send("The game was busy (reading or saving). Try again in a moment.");
        return;
    }
    struct RequestCompletion {
        ~RequestCompletion() { g_state_request = 0; }
    } completion;
    waiting_since = {};
    try {
        if (kind == 0) {
            LOG_INFO(Frontend, "Saving state to slot {}", slot);
            system.SaveState(static_cast<u32>(slot));
        } else {
            const auto info = Core::GetSaveStateInfo(g_program_id.load(), 0, static_cast<u32>(slot));
            if (info.slot == std::numeric_limits<u32>::max() || info.slot != static_cast<u32>(slot)) {
                send("That save state is empty or damaged.");
                return;
            }
            if (info.status == Core::SaveStateInfo::ValidationStatus::BuildMismatch) {
                send("That save state was made by a different version of the 3DS core and can't be "
                     "loaded.");
                return;
            }
            LOG_INFO(Frontend, "Loading state from slot {}", slot);
            system.LoadState(static_cast<u32>(slot));
        }
        send(nullptr);
    } catch (const std::exception& e) {
        LOG_ERROR(Frontend, "Save state {}: {}", slot, e.what());
        static thread_local std::string text;
        text = kind == 0 ? fmt::format("The state could not be saved: {}", e.what())
                            : fmt::format("The state could not be loaded: {}", e.what());
        send(text.c_str());
    }
}

void UpdateGameWindow(Core::System& system) {
    if (!g_window_update_pending.exchange(false))
        return;
    std::scoped_lock lock{g_window_mutex};
    if (g_tv_change && g_tv_window) {
        const auto change = *g_tv_change;
        g_tv_change.reset();
        auto& v = Settings::values;
        const bool on = change.layer != nullptr;
        if (on && !g_tv_active) {
            g_tv_saved_layout = v.layout_option.GetValue();
            g_tv_saved_swap = v.swap_screen.GetValue();
        }
        if (on) {
            // separate windows: the phone's window gets the bottom screen, the TV's the top one (the
            // player's swapped screens put the bottom one on the TV)
            v.layout_option = Settings::LayoutOption::SeparateWindows;
            v.swap_screen = !g_tv_saved_swap;
        } else if (g_tv_active) {
            v.layout_option = g_tv_saved_layout;
            v.swap_screen = g_tv_saved_swap;
        }
        g_tv_active = on;
        g_tv_window->SetSurface(change.layer);
        if (on)
            g_tv_window->Resize(change.width, change.height, change.scale, false);
        if (system.IsPoweredOn())
            system.GPU().Renderer().NotifySurfaceChanged(true); // the TV's layer is taken up (or let go)
        g_window->Refresh(); // upright or not changed with it
        g_layout_update = true;
        LOG_INFO(Frontend, "TV: {}", on ? fmt::format("the top screen on a {}x{} display, the bottom screen on the phone",
                                                      change.width, change.height)
                                        : std::string("the TV went away, both screens on the phone"));
    }
    if (g_surface_change) {
        const auto change = *g_surface_change;
        g_window->Resize(change.width, change.height, change.scale, change.portrait);
        g_surface_change.reset();
    }
    if (g_layout_update) {
        g_layout_update = false;
        if (system.IsPoweredOn())
            system.GPU().Renderer().UpdateCurrentFramebufferLayout(g_window->Portrait());
    }
}

void EndGameWindow() {
    std::scoped_lock lock{g_window_mutex};
    g_window.reset();
    g_tv_window.reset();
    g_tv_change.reset();
    if (g_tv_active.exchange(false)) {
        Settings::values.layout_option = g_tv_saved_layout;
        Settings::values.swap_screen = g_tv_saved_swap;
    }
    g_surface_change.reset();
    g_layout_update = false;
    g_window_update_pending = false;
}

static bool NeedsNewLeafVulkan(u64 program_id) {
    switch (program_id) {
    case 0x0004000000086200: // Japan
    case 0x0004000000086300: // North America
    case 0x0004000000086400: // Europe
    case 0x0004000000086500: // Korea
    case 0x0004000000198D00: // Welcome amiibo, Japan
    case 0x0004000000198E00: // Welcome amiibo, North America
    case 0x0004000000198F00: // Welcome amiibo, Europe
    case 0x0004000000199000: // Welcome amiibo, Korea
        return true;
    default:
        return false;
    }
}

void EmulationThread(std::string path, azh_event_fn events, void* context) {
    // The CPU, the 3DS GPU and the frame pacing all run here: a performance core (common/thread.cpp)
    Common::SetCurrentThreadName("Azahar");
    auto& system = Core::System::GetInstance();
    const auto send = [&](int kind, int a, int b, const char* text) {
        if (events)
            events(context, kind, a, b, text);
    };

    FileUtil::SetCurrentRomPath(path);
    bool new_leaf_fallback = false;
    if (auto loader = Loader::GetLoader(path)) {
        u64 program_id = 0;
        loader->ReadProgramId(program_id);
        if (Settings::values.graphics_api.GetValue() == Settings::GraphicsAPI::Metal &&
            NeedsNewLeafVulkan(program_id)) {
            Settings::values.graphics_api = Settings::GraphicsAPI::Vulkan;
            new_leaf_fallback = true;
            LOG_INFO(Frontend, "New Leaf: using Vulkan to avoid native Metal display corruption");
        }
        system.RegisterAppLoaderEarly(loader);
    }
    system.ApplySettings();
    Settings::LogSettings();

    Frontend::RegisterDefaultApplets(system);
    // The default keyboard answers with the 3DS user name and never shows anything: Hinoki's asks the player
    g_keyboard = std::make_shared<HinokiKeyboard>();
    system.RegisterSoftwareKeyboard(g_keyboard);

    // (the window lives until this thread has ended: no lock, so the UI thread never waits on a boot)
    UpdateGameWindow(system);
    Core::System::ResultStatus result = system.Load(*g_window, path, g_tv_window.get());
    // A New 3DS-only game started in Old 3DS mode: start it again as a New 3DS (for this session; the
    // setting the player chose stays as it is for their other games)
    if (result == Core::System::ResultStatus::ErrorN3DSApplication && !Settings::values.is_new_3ds.GetValue()) {
        LOG_INFO(Frontend, "New 3DS-only game in Old 3DS mode: starting it as a New 3DS");
        // (Load stops before setting anything up for this error: nothing to shut down first)
        Settings::values.is_new_3ds = true;
        result = system.Load(*g_window, path, g_tv_window.get());
    }
    if (result != Core::System::ResultStatus::Success) {
        LOG_CRITICAL(Frontend, "Load failed: {}", static_cast<int>(result));
        send(AZH_EVENT_ERROR, static_cast<int>(result), 0,
             StatusText(result, system.GetStatusDetails()));
        system.Shutdown();
        EndGameWindow();
        g_running = false;
        ReleaseKeyboard();
        send(AZH_EVENT_STOPPED, static_cast<int>(result), 0, nullptr);
        return;
    }

    u64 program_id = 0;
    system.GetAppLoader().ReadProgramId(program_id);
    g_program_id = program_id;
    // The 3DS system language the player chose (Settings › 3DS), before the game reads it. With the
    // region on auto, a language the game's region doesn't have becomes that region's own, as on a 3DS.
    if (const int language = g_system_language.load(); language >= 0 && language <= Service::CFG::LANGUAGE_TW) {
        if (auto cfg = Service::CFG::GetModule(system)) {
            cfg->SetSystemLanguage(static_cast<Service::CFG::SystemLanguage>(language));
            LOG_INFO(Frontend, "3DS system language: {}", language);
        }
    }
    system.GPU().ApplyPerProgramSettings(program_id);
    {
        // What a mod report needs: did this game find its mod folder (load/mods/<title ID>/, updates use the game's)
        u64 mod_id = program_id;
        if ((mod_id & 0x000000ff'00000000ull) == 0x0000000e'00000000ull)
            mod_id &= ~0x0000000e'00000000ull;
        const std::string mods = fmt::format("{}mods/{:016X}/", FileUtil::GetUserPath(FileUtil::UserPath::LoadDir), mod_id);
        if (FileUtil::Exists(mods)) {
            const auto has = [&](const char* name) { return FileUtil::Exists(mods + name) ? "yes" : "no"; };
            LOG_INFO(Frontend, "Mods for {:016X}: romfs {}, exefs {}, code.ips {}, code.bps {} ({})", mod_id, has("romfs"),
                     has("exefs"), FileUtil::Exists(mods + "exefs/code.ips") || FileUtil::Exists(mods + "code.ips") ? "yes" : "no",
                     FileUtil::Exists(mods + "exefs/code.bps") || FileUtil::Exists(mods + "code.bps") ? "yes" : "no", mods);
        } else {
            LOG_INFO(Frontend, "No mods for {:016X} (none in {})", mod_id, mods);
        }
    }

    send(AZH_EVENT_LOADING, 0, 0, nullptr);
    system.GPU().Renderer().Rasterizer()->LoadDefaultDiskResources(
        g_stop, [&](VideoCore::LoadCallbackStage stage, std::size_t value, std::size_t total,
                    const std::string&) {
            const int percent = total ? static_cast<int>(value * 100 / total) : 0;
            send(AZH_EVENT_LOADING, static_cast<int>(stage), percent, nullptr);
        });
    send(AZH_EVENT_LOADING, static_cast<int>(VideoCore::LoadCallbackStage::Complete), 100, nullptr);

    system.RegisterCoreLoopThreadId();
    // a: 1 when this session runs as a New 3DS (the setting, or a New 3DS-only game switched to it above):
    // the touch controls show the C-stick and ZL/ZR from that
    const bool using_metal = Settings::values.graphics_api.GetValue() == Settings::GraphicsAPI::Metal;
    send(AZH_EVENT_RUNNING, Settings::values.is_new_3ds.GetValue() ? 1 : 0, using_metal ? 3 : 2,
         new_leaf_fallback ? "New Leaf is running in Vulkan compatibility mode." : nullptr);
    LOG_INFO(Frontend, "New 3DS 804 MHz mode: {}", system.Kernel().GetRunning804MHz() ? "yes (clock boost allowed)" : "no");

    auto last_perf = std::chrono::steady_clock::now();
    // Every 10 s the log says where the time went: what the game asks of the emulated CPU, the
    // 3DS GPU and the host GPU, and the slowest second (FPS) in that window
    struct PerfWindow {
        int seconds = 0;
        double fps = 0, speed = 0, low_fps = 1e9;
        double svc = 0, ipc = 0, gpu = 0, swap = 0, rest = 0, frame = 0;
        int hitches = 0; // steps of the emulated CPU that took 50 ms or more
        double worst_ms = 0;
    } window;
    // New 3DS clock boost. A game made for the New 3DS asks for its 804 MHz CPU in its header, but
    // Azahar runs every game on the 268 MHz clock, so CPU-heavy ones miss their frame rate at full speed
    // while the phone sits half idle (Minecraft: 40 FPS with 8.7 of 16.7 ms used per frame). While the
    // CPU clock setting is left at 100%, the clock goes up in 25% steps as long as the game is under
    // 60 FPS and the phone has time to spare, and comes down when the phone falls behind (an older or
    // hot phone settles lower). A step that does not raise the frame rate (a game held at 30 FPS) is
    // taken back and not tried again for a minute, so such games are not run hotter for nothing.
    struct ClockBoost {
        int percent = 100;
        int ceiling = 200;
        int up_seconds = 0, down_seconds = 0;
        double fps_sum = 0;          // over up_seconds, the frame rate before a step
        double fps_before = 0;       // set while a step is being judged
        int judge_seconds = 0;
        double judge_fps = 0;
        int ceiling_seconds = 0;     // how long the ceiling has held
        int steady_seconds = 0;      // at 60 FPS with the clock raised: a step back down is tried
        int since_trim = 1000;       // seconds since that step down
        int trim_blocked = 0;        // seconds left before trying again (the last try made it slower)
        int trim_failures = 0;       // tries that made it slower: each waits twice as long, 3 end them
        int ceiling_hold = 60;       // how long a lowered ceiling holds (doubles each time it's hit again)
        int since_lift = 1000;       // seconds since the ceiling was last lifted
    } boost;
    const auto set_clock = [&](int percent, const char* why, double fps, double busy_ms) {
        boost.percent = percent;
        system.CoreTiming().UpdateClockSpeed(static_cast<u32>(percent));
        LOG_INFO(Frontend, "New 3DS clock boost: CPU clock {}% ({}; {:.1f} FPS, {:.1f} of 16.7 ms used per frame)",
                 percent, why, fps, busy_ms);
    };
    std::chrono::steady_clock::time_point state_waiting_since{};
    Core::System::ResultStatus exit_status = Core::System::ResultStatus::Success;
    bool saved_on_pause = false;
    auto paused_since = std::chrono::steady_clock::time_point{};
    bool was_paused = false;
    bool discard_next_perf = false;
    bool motion_wanted = false;
    g_motion_read_ns = 0;
    while (!g_stop) {
        UpdateGameWindow(system);
        HandleStateRequest(system, events, context, state_waiting_since);
        HandleRewind(system, events, context);
        if (g_paused) {
            const float volume = Settings::values.volume.GetValue();
            Settings::values.volume = 0.f;
            const auto now = std::chrono::steady_clock::now();
            if (paused_since == std::chrono::steady_clock::time_point{})
                paused_since = now;
            const auto cache_write_at = paused_since + std::chrono::seconds(1);
            // A short pause should not flush the GPU or block the next button press.
            if (!saved_on_pause && now >= cache_write_at) {
                saved_on_pause = true;
                if (auto* rasterizer = system.GPU().Renderer().Rasterizer()) {
                    rasterizer->SaveDiskResources();
                }
                LOG_INFO(Frontend, "Paused: pipeline cache saved");
                Common::Log::Flush();
            }
            {
                std::unique_lock lock{g_pause_mutex};
                const bool request_waiting = state_waiting_since != std::chrono::steady_clock::time_point{};
                const auto ready = [request_waiting] {
                    return !g_paused || g_stop || (!request_waiting && g_state_request != 0)
                        || g_window_update_pending || g_rewind_request.load() >= 0;
                };
                if (request_waiting)
                    g_pause_cv.wait_for(lock, std::chrono::milliseconds(16), ready);
                else if (saved_on_pause)
                    g_pause_cv.wait(lock, ready);
                else
                    g_pause_cv.wait_until(lock, cache_write_at, ready);
            }
            Settings::values.volume = volume;
            was_paused = true;
            continue;
        }
        saved_on_pause = false;
        paused_since = {};
        MaybeTakeRewindPoint(system);
        if (was_paused) {
            // The seconds spent paused are not slow frames: without this the first Perf line after
            // every pause showed 1-3 FPS "lows" and a speed under 100%
            was_paused = false;
            (void)system.GetAndResetPerfStats();
            last_perf = std::chrono::steady_clock::now();
            // and the window starts again, without the first second after the pause: the core
            // measures the first frame from the last one before the pause, so that second read as
            // one very long frame ("155 ms per frame" in the first line after a pause)
            window = PerfWindow{};
            discard_next_perf = true;
        }
        PumpKeyboard();
        const auto step_start = std::chrono::steady_clock::now();
        const auto status = system.RunLoop();
        // A step that takes this long is a visible hitch (new code compiled, a shader or texture built,
        // a pool grown...): counted in the Perf line, and the long ones get a line of their own
        const double step_ms =
            std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - step_start).count();
        if (step_ms >= 50.0) {
            window.hitches++;
            window.worst_ms = std::max(window.worst_ms, step_ms);
            if (step_ms >= 150.0)
                LOG_INFO(Frontend, "Hitch: one step of the game took {:.0f} ms", step_ms);
        }
        if (status == Core::System::ResultStatus::ShutdownRequested) {
            exit_status = status;
            break;
        }
        if (status != Core::System::ResultStatus::Success) {
            LOG_ERROR(Frontend, "RunLoop: {} ({})", static_cast<int>(status),
                      system.GetStatusDetails());
            send(AZH_EVENT_ERROR, static_cast<int>(status), 0,
                 StatusText(status, system.GetStatusDetails()));
            if (status == Core::System::ResultStatus::ErrorCoreExceptionRaised ||
                status == Core::System::ResultStatus::ErrorSystemFiles ||
                status == Core::System::ResultStatus::ErrorArticDisconnected) {
                exit_status = status;
                break;
            }
        }
        const auto now = std::chrono::steady_clock::now();
        if (now - last_perf > std::chrono::seconds(1)) {
            const auto stats = system.GetAndResetPerfStats();
            g_fps = stats.game_fps;
            g_speed = stats.emulation_speed * 100.0;
            last_perf = now;
            if (discard_next_perf) {
                discard_next_perf = false;
                continue;
            }
            {
                // the phone's motion sensors only while the game reads them (AZH_EVENT_MOTION)
                const int64_t read_ns = g_motion_read_ns.load(std::memory_order_relaxed);
                const bool wants_motion =
                    read_ns != 0 && now.time_since_epoch().count() - read_ns < 1'500'000'000LL;
                if (wants_motion != motion_wanted) {
                    motion_wanted = wants_motion;
                    send(AZH_EVENT_MOTION, wants_motion ? 1 : 0, 0, nullptr);
                }
            }
            {
                const double fps = stats.game_fps;
                const double busy_ms = stats.time_vblank_interval * 1000.0;
                const double speed = stats.emulation_speed * 100.0;
                constexpr double budget_ms = 1000.0 / 60.0;
                const int setting = static_cast<int>(Settings::values.cpu_clock_percentage.GetValue());
                if (setting != 100 || !system.Kernel().GetRunning804MHz()) {
                    // the player's own clock (applied by the setting) or an Old 3DS game: no boost
                    if (boost.percent != 100 && setting == 100)
                        set_clock(100, "off", fps, busy_ms);
                    boost = ClockBoost{};
                } else {
                    if (boost.percent != 100) // a loaded state may have reset the clock
                        system.CoreTiming().UpdateClockSpeed(static_cast<u32>(boost.percent));
                    if (boost.ceiling < 200 && ++boost.ceiling_seconds >= boost.ceiling_hold) {
                        boost.ceiling = 200;
                        boost.ceiling_seconds = 0;
                        boost.since_lift = 0;
                    }
                    boost.since_lift = std::min(boost.since_lift + 1, 1000);
                    boost.since_trim = std::min(boost.since_trim + 1, 1000);
                    if (boost.trim_blocked > 0)
                        boost.trim_blocked--;
                    if (speed < 97.0 || busy_ms > budget_ms * 0.88) {
                        // the phone is falling behind: one step down after 2 such seconds
                        boost.up_seconds = 0;
                        boost.fps_sum = 0;
                        boost.judge_seconds = 0;
                        boost.fps_before = 0;
                        if (++boost.down_seconds >= 2 && boost.percent > 100) {
                            boost.down_seconds = 0;
                            // and not back up for a minute: no see-saw between two steps. Each
                            // time it comes to this again, the wait doubles (up to 8 minutes): every
                            // round trip costs a few slow seconds, a hitch the player sees
                            if (boost.since_lift <= 45)
                                boost.ceiling_hold = std::min(boost.ceiling_hold * 2, 480);
                            boost.ceiling = boost.percent - 25;
                            boost.ceiling_seconds = 0;
                            set_clock(boost.percent - 25, "the phone fell behind", fps, busy_ms);
                        }
                    } else if (fps < 10.0) {
                        // A loading screen, a world being made or saved: the game shows next to no
                        // frames whatever the clock, so these seconds decide nothing (they used to
                        // judge a step "no help" at 0 FPS and hold the clock at 100% for a minute)
                    } else if (boost.fps_before > 0) {
                        // judging the last step over 3 seconds of play
                        boost.down_seconds = 0;
                        boost.judge_fps += fps;
                        if (++boost.judge_seconds >= 3) {
                            const double after = boost.judge_fps / boost.judge_seconds;
                            if (after < boost.fps_before + 2.0) {
                                boost.ceiling = boost.percent - 25;
                                boost.ceiling_seconds = 0;
                                set_clock(boost.percent - 25, "the step did not help", after, busy_ms);
                            }
                            boost.fps_before = 0;
                            boost.judge_seconds = 0;
                            boost.judge_fps = 0;
                        }
                    } else if (fps < 59.0 && busy_ms < budget_ms * 0.70 && boost.percent < boost.ceiling) {
                        // (under 59: a game that sits at 57-58 is the stutter players see; it used to be 57)
                        // under 60 FPS with time to spare: one step up after 2 such seconds
                        boost.down_seconds = 0;
                        boost.fps_sum += fps;
                        boost.steady_seconds = 0;
                        if (++boost.up_seconds >= 2) {
                            boost.fps_before = boost.fps_sum / boost.up_seconds;
                            boost.up_seconds = 0;
                            boost.fps_sum = 0;
                            // a step down for less heat that cost frames: not tried again for 3 minutes
                            // (twice as long after each such try; after three, none this session:
                            // every try is a few slower seconds)
                            if (boost.since_trim <= 15) {
                                boost.trim_failures++;
                                boost.trim_blocked = boost.trim_failures >= 3 ? 1 << 30 : 180 << (boost.trim_failures - 1);
                            }
                            // far from 60 with the phone mostly idle: two steps at once
                            const int step = (fps < 45.0 && busy_ms < budget_ms * 0.5) ? 50 : 25;
                            set_clock(std::min(boost.percent + step, boost.ceiling), "game under 60 FPS, phone has time to spare", fps,
                                      busy_ms);
                        }
                    } else {
                        boost.up_seconds = boost.down_seconds = 0;
                        boost.fps_sum = 0;
                        // A steady 60 with the clock raised: a lighter part of the game may not need it all.
                        // One step down after 30 such seconds keeps the phone cooler; if frames drop, the
                        // step up above puts it back.
                        // Only on a warm phone: each try at a cooler clock that turns out too low costs a
                        // couple of seconds under 60 (a stutter); on a cool phone the extra clock costs little
                        if (fps >= 59.0 && boost.percent > 100 && boost.trim_blocked == 0 && hinoki_thermal_state() >= 1) {
                            if (++boost.steady_seconds >= 30) {
                                boost.steady_seconds = 0;
                                boost.since_trim = 0;
                                set_clock(boost.percent - 25, "steady 60 FPS, trying lower for less heat", fps, busy_ms);
                            }
                        } else {
                            boost.steady_seconds = 0;
                        }
                    }
                }
            }
            window.seconds++;
            window.fps += stats.game_fps;
            window.speed += stats.emulation_speed * 100.0;
            window.low_fps = std::min(window.low_fps, stats.game_fps);
            window.svc += stats.time_hle_svc;
            window.ipc += stats.time_hle_ipc;
            window.gpu += stats.time_gpu;
            window.swap += stats.time_swap;
            window.rest += stats.time_remaining;
            window.frame += stats.time_vblank_interval;
            if (window.seconds >= 10) {
                const double n = window.seconds;
                const auto ms = [&](double total) { return total / n * 1000.0; };
                LOG_INFO(Frontend,
                         "Perf: {:.1f} FPS (lowest {:.1f}), speed {:.0f}%, per frame {:.2f} ms: "
                         "CPU+other {:.2f}, 3DS GPU {:.2f}, present {:.2f}, services {:.2f}+{:.2f}, "
                         "hitches {} (worst {:.0f} ms), CPU clock {}%",
                         window.fps / n, window.low_fps, window.speed / n, ms(window.frame),
                         ms(window.rest), ms(window.gpu), ms(window.swap), ms(window.svc),
                         ms(window.ipc), window.hitches, window.worst_ms,
                         boost.percent != 100 ? boost.percent
                                              : static_cast<int>(Settings::values.cpu_clock_percentage.GetValue()));
                // Draws whose vertices the CPU shaded (the GPU couldn't take them): how many, and
                // their share of the frame
                {
                    const u64 draws = Pica::hinoki_cpu_draws.exchange(0);
                    const u64 vertices = Pica::hinoki_cpu_vertices.exchange(0);
                    const u64 ns = Pica::hinoki_cpu_ns.exchange(0);
                    const u64 gs = Pica::hinoki_cpu_gs_draws.exchange(0);
                    const u64 parallel = Pica::hinoki_cpu_parallel_draws.exchange(0);
                    const double frames = std::max(1.0, window.fps);
                    if (draws != 0) {
                        LOG_INFO(Frontend,
                                 "Perf: vertices shaded on the CPU: {:.1f} draws and {:.0f} vertices "
                                 "per frame ({:.0f}% with a geometry shader, {:.0f}% on several "
                                 "cores), {:.2f} ms per frame",
                                 draws / frames, vertices / frames, 100.0 * gs / draws,
                                 100.0 * parallel / draws, ns / 1e6 / frames);
                    }
                }
                window = PerfWindow{};
                Common::Log::Flush(); // the Perf lines reach the file even if the app is killed
            }
        }
    }

    g_state_request = 0;
    ClearRewind();
    Settings::ResetTemporaryFrameLimit();
    // A log that ends without this line ended with the app (a crash, or iOS closing it)
    LOG_INFO(Frontend, "Game stopped ({})", exit_status == Core::System::ResultStatus::ShutdownRequested
                                                ? "quit"
                                                : fmt::format("status {}", static_cast<int>(exit_status)));
    system.Shutdown();
    EndGameWindow();
    g_running = false;
    ReleaseKeyboard();
    send(AZH_EVENT_STOPPED, exit_status == Core::System::ResultStatus::ShutdownRequested
                                ? 0
                                : static_cast<int>(exit_status),
         0, nullptr);
}

/// 32-bit BGRA pixels, top row first, into an uncompressed BMP (written to a temporary name first, so
/// the app never reads half a file)
void WriteBmp(const std::string& path, const u8* bgra, u32 width, u32 height) {
    const u32 image_size = width * height * 4;
    u8 header[54] = {'B', 'M'};
    const auto put32 = [&](int at, u32 v) {
        for (int i = 0; i < 4; i++)
            header[at + i] = static_cast<u8>(v >> (8 * i));
    };
    put32(2, 54 + image_size);
    put32(10, 54);
    put32(14, 40);
    put32(18, width);
    put32(22, static_cast<u32>(-static_cast<s32>(height))); // negative: top-down rows
    header[26] = 1;
    header[28] = 32;
    put32(34, image_size);
    const std::string temporary = path + ".part";
    if (FILE* file = std::fopen(temporary.c_str(), "wb")) {
        const bool ok = std::fwrite(header, 1, sizeof(header), file) == sizeof(header) &&
                        std::fwrite(bgra, 1, image_size, file) == image_size;
        std::fclose(file);
        if (ok)
            std::rename(temporary.c_str(), path.c_str());
        else
            std::remove(temporary.c_str());
    }
}

bool ToBool(const std::string& value) {
    return value == "1" || value == "true" || value == "yes" || value == "on";
}

} // namespace

namespace AudioCore {
std::unique_ptr<Sink> CreateHinokiSink(std::string_view);
void HinokiSinkSetRunning(bool run);
}

extern "C" {

int azh_api_version(void) {
    return AZH_API_VERSION;
}

const char* azh_version(void) {
    return Common::g_build_fullname;
}

void azh_free(char* string) {
    std::free(string);
}

bool azh_init(const char* user_dir, const azh_host* host) {
    static bool initialised = false;
    if (host) {
        g_host = *host;
        hinoki_jit_take = g_host.jit_take;
        hinoki_jit_return = g_host.jit_return;
        hinoki_jit_cache_size = g_host.jit_cache_size;
        hinoki_vk_get_instance_proc_addr = g_host.vk_get_instance_proc_addr;
    }
    hinoki_pace_scale = &PaceScale;
    if (initialised)
        return true;
    initialised = true;

    FileUtil::SetUserPath(user_dir ? user_dir : "");
    Common::Log::Initialize();
    Common::Log::Start();
    static Common::Log::Filter filter{Common::Log::Level::Info};
    Common::Log::SetGlobalFilter(filter);
    LOG_INFO(Frontend, "Azahar {} for Hinoki, user folder {}", Common::g_build_fullname,
             user_dir ? user_dir : "(default)");

    // Phone defaults: Vulkan (MoltenVK), HLE applets (no 3DS system files needed), shaders built
    // in the background
    Settings::values.graphics_api = Settings::GraphicsAPI::Vulkan;
    // The PICA shader JIT: its code goes into Hinoki's JIT pool (apply.py 2k); a shader it can't
    // place runs in the interpreter
    Settings::values.use_shader_jit = true;
    Settings::values.lle_applets = false;
    Settings::values.async_shader_compilation = true;
    Settings::values.use_disk_shader_cache = true;
    Settings::values.use_vsync = true;
    Settings::values.async_presentation = true;
    // Azahar's Android default: off is faster, and only a few games need it (Settings › 3DS)
    Settings::values.shaders_accurate_mul = false;
    // There is no 3D screen: the right eye's picture would be drawn for nothing
    Settings::values.disable_right_eye_render = true;
    Settings::values.output_type = AudioCore::SinkType::Cubeb; // Hinoki's RemoteIO sink in that slot
    Settings::values.input_type = AudioCore::InputType::Static;
    Settings::values.layout_option = Settings::LayoutOption::LargeScreen;
    Settings::values.portrait_layout_option = Settings::PortraitLayoutOption::PortraitTopFullWidth;
    Settings::values.resolution_factor = 2;
    Settings::values.region_value = Settings::REGION_VALUE_AUTO_SELECT;

    // Every system module HLE (the core looks each one up by name: a missing entry ended the boot
    // with std::out_of_range)
    for (const auto& service_module : Service::service_module_map) {
        Settings::values.lle_modules.emplace(service_module.name, false);
    }
    for (auto& name : Settings::values.camera_name) {
        name = "blank";
    }
    // The iPhone's cameras for games that use the 3DS's (Settings › 3DS › Camera), and the
    // Metal renderer's frame generator (Apple's frame interpolation, iOS 26)
    Camera::RegisterIOSCameraFactory();
    Hinoki::InstallFrameGenerator();
#ifdef ENABLE_METAL
    ApplyMetalQuality();
#endif

    InputCommon::Init();
    Input::RegisterFactory<Input::ButtonDevice>("hinoki", std::make_shared<ButtonFactory>());
    Input::RegisterFactory<Input::AnalogDevice>("hinoki", std::make_shared<StickFactory>());
    Input::RegisterFactory<Input::MotionDevice>("hinoki", std::make_shared<MotionFactory>());
    g_motion[4] = -1.f; // at rest: gravity straight down through the bottom screen
    SetUpInputProfile();
    return true;
}

char* azh_game_info_json(const char* path_c) {
    if (!path_c)
        return dup(R"({"ok":false})");
    const std::string path{path_c};
    auto loader = Loader::GetLoader(path);
    if (!loader)
        return dup(R"({"ok":false})");

    const auto type = loader->GetFileType();
    u64 program_id = 0;
    const auto id_result = loader->ReadProgramId(program_id);
    std::vector<u8> smdh_data;
    const auto icon_result = loader->ReadIcon(smdh_data, true);
    bool encrypted = id_result == Loader::ResultStatus::ErrorEncrypted ||
                     icon_result == Loader::ResultStatus::ErrorEncrypted;
    bool executable = false;
    if (loader->IsExecutable(executable) == Loader::ResultStatus::ErrorEncrypted)
        encrypted = true;

    std::string title, publisher, regions;
    if (smdh_data.size() >= sizeof(Loader::SMDH) && Loader::IsValidSMDH(smdh_data)) {
        Loader::SMDH smdh;
        std::memcpy(&smdh, smdh_data.data(), sizeof(smdh));
        const auto& entry = smdh.titles[static_cast<std::size_t>(Loader::SMDH::TitleLanguage::English)];
        title = Common::UTF16ToUTF8(std::u16string(entry.long_title.data()));
        if (title.empty()) {
            for (const auto& other : smdh.titles) {
                title = Common::UTF16ToUTF8(std::u16string(other.long_title.data()));
                if (!title.empty())
                    break;
            }
        }
        publisher = Common::UTF16ToUTF8(std::u16string(entry.publisher.data()));
        static constexpr std::array region_names{"JPN", "USA", "EUR", "AUS", "CHN", "KOR", "TWN"};
        for (const auto region : smdh.GetRegions()) {
            const auto index = static_cast<std::size_t>(region);
            if (index < region_names.size())
                regions += (regions.empty() ? "" : ",") + std::string(region_names[index]);
        }
    }
    if (title.empty())
        loader->ReadTitle(title, false);

    // HINOKI: the product code (CTR-P-AMKE), for box art by product: read through Azahar's NCCH reader,
    // which opens compressed games too (the frontend's own header read only knows plain files)
    std::string product;
    if (type != Loader::FileType::THREEDSX && type != Loader::FileType::ELF) {
        FileSys::NCCHContainer ncch(path);
        if (ncch.LoadHeader() == Loader::ResultStatus::Success) {
            const char* code = reinterpret_cast<const char*>(ncch.ncch_header.product_code);
            product.assign(code, strnlen(code, sizeof(ncch.ncch_header.product_code)));
        }
    }

    const u32 high = static_cast<u32>(program_id >> 32);
    std::string kind = "game";
    if (type == Loader::FileType::THREEDSX || type == Loader::FileType::ELF)
        kind = "homebrew";
    else if (high == 0x0004000E)
        kind = "update";
    else if (high == 0x0004008C)
        kind = "dlc";
    else if ((high & 0x10) != 0 && high != 0x00040000)
        kind = "system";

    return dup(fmt::format(
        R"({{"ok":true,"type":"{}","titleId":"{:016X}","title":"{}","publisher":"{}","encrypted":{},"executable":{},"kind":"{}","regions":"{}","product":"{}"}})",
        Loader::GetFileTypeString(type, loader->IsFileCompressed(), loader->IsFileBundle()),
        program_id, json_escape(title), json_escape(publisher), encrypted ? "true" : "false",
        executable ? "true" : "false", kind, regions, json_escape(product)));
}

bool azh_game_icon_rgba(const char* path, uint8_t* rgba_out) {
    if (!path || !rgba_out)
        return false;
    auto loader = Loader::GetLoader(path);
    if (!loader)
        return false;
    std::vector<u8> smdh_data;
    if (loader->ReadIcon(smdh_data, true) != Loader::ResultStatus::Success ||
        smdh_data.size() < sizeof(Loader::SMDH) || !Loader::IsValidSMDH(smdh_data))
        return false;
    Loader::SMDH smdh;
    std::memcpy(&smdh, smdh_data.data(), sizeof(smdh));
    const std::vector<u16> icon = smdh.GetIcon(true); // RGB565, 48x48
    for (std::size_t i = 0; i < icon.size() && i < 48 * 48; i++) {
        const u16 pixel = icon[i];
        const u8 r = static_cast<u8>((pixel >> 11) & 0x1F);
        const u8 g = static_cast<u8>((pixel >> 5) & 0x3F);
        const u8 b = static_cast<u8>(pixel & 0x1F);
        rgba_out[i * 4 + 0] = static_cast<u8>((r << 3) | (r >> 2));
        rgba_out[i * 4 + 1] = static_cast<u8>((g << 2) | (g >> 4));
        rgba_out[i * 4 + 2] = static_cast<u8>((b << 3) | (b >> 2));
        rgba_out[i * 4 + 3] = 0xFF;
    }
    return true;
}

int azh_install_cia(const char* path, azh_progress_fn progress, void* context, uint64_t* title_id) {
    if (!path)
        return static_cast<int>(Service::AM::InstallStatus::ErrorFileNotFound);
    if (title_id) {
        *title_id = 0;
        if (auto infos = Service::AM::GetCIAInfos(path); infos.Succeeded())
            *title_id = infos.Unwrap().first.tid;
    }
    const auto status = Service::AM::InstallCIA(
        path, [progress, context](std::size_t done, std::size_t total) {
            if (progress)
                progress(context, done, total);
        });
    LOG_INFO(Frontend, "Installed {}: status {}", path, static_cast<int>(status));
    return static_cast<int>(status);
}

char* azh_installed_title_path(uint64_t title_id) {
    const auto media = Service::AM::GetTitleMediaType(title_id);
    const std::string path = Service::AM::GetTitleContentPath(media, title_id);
    if (path.empty() || !FileUtil::Exists(path))
        return nullptr;
    return dup(path);
}

char* azh_installed_titles(void) {
    std::string out;
    const std::string root = FileUtil::GetUserPath(FileUtil::UserPath::SDMCDir) +
                             "Nintendo 3DS/00000000000000000000000000000000/"
                             "00000000000000000000000000000000/title/00040000/";
    FileUtil::FSTEntry entries;
    FileUtil::ScanDirectoryTree(root, entries, 0);
    for (const auto& child : entries.children) {
        if (!child.isDirectory || child.virtualName.size() != 8)
            continue;
        const u64 low = std::strtoull(child.virtualName.c_str(), nullptr, 16);
        const u64 tid = (u64{0x00040000} << 32) | low;
        const std::string path = Service::AM::GetTitleContentPath(Service::FS::MediaType::SDMC, tid);
        if (!path.empty() && FileUtil::Exists(path))
            out += fmt::format("{}|{:016X}\n", path, tid);
    }
    return dup(out);
}

// The zstd level of new compressed files (patched into FileUtil by apply.py; zstd's default is 3).
// The Compress button packs at 19 (zstd's strongest regular level) for games up to 512 MiB and at 15
// above that: smaller files that unpack just as fast; only packing is slower (one core, a few MB/s at
// 19), so bigger games get a level that still finishes in a few minutes. CIA installs keep the default
extern "C" int hinoki_z3ds_level;

namespace {
struct StrongerCompression {
    int previous = hinoki_z3ds_level;
    explicit StrongerCompression(uint64_t bytes) {
        hinoki_z3ds_level = bytes <= (512ull << 20) ? 19 : 15;
    }
    ~StrongerCompression() {
        hinoki_z3ds_level = previous;
    }
};
} // namespace

int azh_convert_rom(const char* src_c, bool compress, azh_progress_fn progress, void* context, char* dst_out,
                    size_t dst_size) {
    if (!src_c || !dst_out || dst_size == 0)
        return AZH_CONVERT_FAILED;
    dst_out[0] = 0;
    const std::string src = src_c;
    if (Service::FS::IsInstalledApplication(src))
        return AZH_CONVERT_UNSUPPORTED;
    const auto info = Loader::GetLoaderFileInfo(src);
    // Encrypted dumps and formats Azahar can't pack (.elf, .app) stay as they are
    if (!info.is_valid || !info.is_compress_supported)
        return AZH_CONVERT_UNSUPPORTED;
    if (compress == info.is_compressed)
        return compress ? AZH_CONVERT_ALREADY : AZH_CONVERT_NOT_COMPRESSED;

    const std::string& extension =
        compress ? info.recommended_compressed_extension : info.recommended_plain_extension;
    std::string base = src;
    if (const auto dot = base.find_last_of('.'); dot != std::string::npos &&
                                                 base.find_last_of('/') < dot)
        base.erase(dot);
    std::string dst = base + "." + extension;
    for (int n = 2; FileUtil::Exists(dst); n++)
        dst = base + " (" + std::to_string(n) + ")." + extension;

    const StrongerCompression stronger(FileUtil::GetSize(src));
    std::function<FileUtil::ProgressCallback> update = [progress, context](std::size_t done,
                                                                           std::size_t total) {
        if (progress)
            progress(context, done, total);
    };
    const bool ok =
        compress ? FileUtil::CompressZ3DSFile(src, dst, info.underlying_magic,
                                              info.default_compress_frame_size, std::move(update),
                                              info.default_metadata)
                 : FileUtil::DeCompressZ3DSFile(src, dst, std::move(update));
    // The new file must open as the same kind of game before the old one goes
    if (ok) {
        const auto check = Loader::GetLoaderFileInfo(dst);
        if (check.is_valid && check.is_compressed == compress) {
            std::snprintf(dst_out, dst_size, "%s", dst.c_str());
            LOG_INFO(Frontend, "{} {} -> {}", compress ? "Compressed" : "Decompressed", src, dst);
            return AZH_CONVERT_OK;
        }
    }
    FileUtil::Delete(dst);
    LOG_ERROR(Frontend, "Could not {} {}", compress ? "compress" : "decompress", src);
    return AZH_CONVERT_FAILED;
}

namespace {
// The content files (.app) of an installed title, its update and its DLC
std::vector<std::string> InstalledContentFiles(uint64_t title_id) {
    std::vector<std::string> files;
    const u64 low = title_id & 0xFFFFFFFF;
    const std::array<std::pair<Service::FS::MediaType, u64>, 3> titles{{
        {Service::AM::GetTitleMediaType(title_id), title_id},
        {Service::FS::MediaType::SDMC, (u64{0x0004000E} << 32) | low},
        {Service::FS::MediaType::SDMC, (u64{0x0004008C} << 32) | low},
    }};
    for (const auto& [media, id] : titles) {
        const std::string folder = Service::AM::GetTitlePath(media, id) + "content/";
        if (!FileUtil::IsDirectory(folder))
            continue;
        FileUtil::ForeachDirectoryEntry(
            nullptr, folder,
            [&files](u64*, const std::string& directory, const std::string& name) {
                const std::string path = directory + DIR_SEP + name;
                if (name.size() > 4 && name.ends_with(".app") && !FileUtil::IsDirectory(path))
                    files.push_back(path);
                else if (FileUtil::IsDirectory(path)) // DLC keeps contents in numbered folders
                    FileUtil::ForeachDirectoryEntry(
                        nullptr, path,
                        [&files](u64*, const std::string& sub_dir, const std::string& sub) {
                            if (sub.ends_with(".app"))
                                files.push_back(sub_dir + DIR_SEP + sub);
                            return true;
                        });
                return true;
            });
    }
    return files;
}

enum class ContentKind { Plain, Compressed, ConsoleEncrypted, Unreadable };

ContentKind ContentFileKind(const std::string& path) {
    FileUtil::IOFile file(path, "rb");
    if (!file.IsOpen())
        return ContentKind::Unreadable;
    // stored encrypted with this console's own data: Azahar unwraps that before the compression,
    // so such a file can't be compressed from outside
    if (HW::UniqueData::IsUniqueCryptoFile(&file, HW::UniqueData::UniqueCryptoFileID::NCCH))
        return ContentKind::ConsoleEncrypted;
    file.Seek(0, SEEK_SET);
    return FileUtil::Z3DSReadIOFile::IsZ3DSIOFile(&file) ? ContentKind::Compressed
                                                         : ContentKind::Plain;
}
} // namespace

int azh_convert_installed(uint64_t title_id, bool compress, azh_progress_fn progress,
                          void* context, int* changed_out, int* skipped_out) {
    int changed = 0, skipped = 0;
    std::vector<std::pair<std::string, u64>> work;
    u64 total = 0;
    for (const auto& path : InstalledContentFiles(title_id)) {
        const ContentKind kind = ContentFileKind(path);
        if (kind == ContentKind::ConsoleEncrypted || kind == ContentKind::Unreadable) {
            skipped++;
            continue;
        }
        if ((kind == ContentKind::Compressed) == compress)
            continue;
        const u64 size = FileUtil::GetSize(path);
        work.emplace_back(path, size);
        total += size;
    }
    if (changed_out)
        *changed_out = 0;
    if (skipped_out)
        *skipped_out = skipped;
    if (work.empty())
        return skipped ? AZH_CONVERT_UNSUPPORTED : (compress ? AZH_CONVERT_ALREADY : AZH_CONVERT_NOT_COMPRESSED);

    u64 base = 0;
    bool failed = false;
    const StrongerCompression stronger(total);
    for (const auto& [path, size] : work) {
        const std::string temp = path + ".hinoki-tmp";
        // the compressor reports bytes of its input; decompressing reports bytes of the packed file
        std::function<FileUtil::ProgressCallback> update = [&, size = size](std::size_t done,
                                                                             std::size_t of) {
            if (progress && total > 0)
                progress(context, base + (of ? static_cast<u64>(done) * size / of : 0), total);
        };
        bool ok = compress ? FileUtil::CompressZ3DSFile(path, temp, {'N', 'C', 'C', 'H'},
                                                        FileUtil::Z3DSWriteIOFile::DEFAULT_FRAME_SIZE,
                                                        std::move(update))
                           : FileUtil::DeCompressZ3DSFile(path, temp, std::move(update));
        if (ok) {
            const ContentKind result = ContentFileKind(temp);
            ok = result == (compress ? ContentKind::Compressed : ContentKind::Plain);
        }
        if (ok)
            ok = FileUtil::Rename(temp, path);
        if (!ok) {
            FileUtil::Delete(temp);
            LOG_ERROR(Frontend, "Could not {} {}", compress ? "compress" : "decompress", path);
            failed = true;
        } else {
            changed++;
        }
        base += size;
    }
    if (progress)
        progress(context, total, total);
    if (changed_out)
        *changed_out = changed;
    LOG_INFO(Frontend, "{} {:016X}: {} content files, {} skipped{}",
             compress ? "Compressed" : "Decompressed", title_id, changed, skipped,
             failed ? ", some failed" : "");
    return failed ? AZH_CONVERT_FAILED : AZH_CONVERT_OK;
}

void azh_installed_state(uint64_t title_id, uint64_t* bytes, int* compressed_files, int* files) {
    u64 total = 0;
    int packed = 0, count = 0;
    for (const auto& path : InstalledContentFiles(title_id)) {
        total += FileUtil::GetSize(path);
        count++;
        if (ContentFileKind(path) == ContentKind::Compressed)
            packed++;
    }
    if (bytes)
        *bytes = total;
    if (compressed_files)
        *compressed_files = packed;
    if (files)
        *files = count;
}

bool azh_uninstall_title(uint64_t title_id) {
    const auto media = Service::AM::GetTitleMediaType(title_id);
    bool ok = Service::AM::UninstallProgram(media, title_id).IsSuccess();
    // its update and DLC go with it
    const u64 low = title_id & 0xFFFFFFFF;
    for (const u64 high : {u64{0x0004000E}, u64{0x0004008C}}) {
        const u64 extra = (high << 32) | low;
        const std::string folder = Service::AM::GetTitlePath(Service::FS::MediaType::SDMC, extra);
        if (FileUtil::Exists(folder))
            Service::AM::UninstallProgram(Service::FS::MediaType::SDMC, extra);
    }
    return ok;
}

void azh_set_setting(const char* key_c, const char* value_c) {
    if (!key_c || !value_c)
        return;
    const std::string key{key_c}, value{value_c};
    auto& v = Settings::values;
    const int number = std::atoi(value.c_str());
    const double real = std::atof(value.c_str());
    bool layout_changed = false;

    if (key == "layout_option") {
        std::scoped_lock lock{g_window_mutex};
        if (g_tv_active) // (TV mode's layout stays; the player's comes back after)
            g_tv_saved_layout = static_cast<Settings::LayoutOption>(number);
        else
            v.layout_option = static_cast<Settings::LayoutOption>(number);
        layout_changed = true;
    } else if (key == "portrait_layout_option") {
        v.portrait_layout_option = static_cast<Settings::PortraitLayoutOption>(number);
        layout_changed = true;
    } else if (key == "swap_screen") {
        std::scoped_lock lock{g_window_mutex};
        if (g_tv_active) { // swapped: the bottom screen goes on the TV
            g_tv_saved_swap = ToBool(value);
            v.swap_screen = !g_tv_saved_swap;
        } else {
            v.swap_screen = ToBool(value);
        }
        layout_changed = true;
    } else if (key == "large_screen_proportion") {
        v.large_screen_proportion = static_cast<float>(real);
        layout_changed = true;
    } else if (key.starts_with("custom_portrait_")) {
        // Upright with the player's screen sizes (portrait_layout_option 1): rectangles in the window's pixels
        const u16 pixels = static_cast<u16>(std::clamp(number, 0, 65535));
        if (key == "custom_portrait_top_x")
            v.custom_portrait_top_x = pixels;
        else if (key == "custom_portrait_top_y")
            v.custom_portrait_top_y = pixels;
        else if (key == "custom_portrait_top_width")
            v.custom_portrait_top_width = pixels;
        else if (key == "custom_portrait_top_height")
            v.custom_portrait_top_height = pixels;
        else if (key == "custom_portrait_bottom_x")
            v.custom_portrait_bottom_x = pixels;
        else if (key == "custom_portrait_bottom_y")
            v.custom_portrait_bottom_y = pixels;
        else if (key == "custom_portrait_bottom_width")
            v.custom_portrait_bottom_width = pixels;
        else if (key == "custom_portrait_bottom_height")
            v.custom_portrait_bottom_height = pixels;
        layout_changed = true;
    } else if (key.starts_with("custom_top_") || key.starts_with("custom_bottom_")) {
        // Hinoki's own landscape layout (layout_option 6): screen rectangles in the window's pixels
        const u16 pixels = static_cast<u16>(std::clamp(number, 0, 65535));
        if (key == "custom_top_x")
            v.custom_top_x = pixels;
        else if (key == "custom_top_y")
            v.custom_top_y = pixels;
        else if (key == "custom_top_width")
            v.custom_top_width = pixels;
        else if (key == "custom_top_height")
            v.custom_top_height = pixels;
        else if (key == "custom_bottom_x")
            v.custom_bottom_x = pixels;
        else if (key == "custom_bottom_y")
            v.custom_bottom_y = pixels;
        else if (key == "custom_bottom_width")
            v.custom_bottom_width = pixels;
        else if (key == "custom_bottom_height")
            v.custom_bottom_height = pixels;
        layout_changed = true;
    } else if (key == "resolution_factor") {
        v.resolution_factor = static_cast<u32>(std::clamp(number, 1, 10));
    } else if (key == "use_cpu_jit") {
        v.use_cpu_jit = ToBool(value);
    } else if (key == "cpu_clock_percentage") {
        v.cpu_clock_percentage = std::clamp(number, 25, 400);
    } else if (key == "is_new_3ds") {
        v.is_new_3ds = ToBool(value);
    } else if (key == "region_value") {
        v.region_value = number;
    } else if (key == "system_language") {
        // -1: the 3DS's own (English unless the game's region has none); applied when a game boots
        g_system_language = std::clamp(number, -1, 11);
    } else if (key == "rewind_interval") {
        g_rewind_interval = std::clamp(number, 0, 300);
        if (number <= 0)
            ClearRewindPoints();
    } else if (key == "frame_limit") {
        v.frame_limit = real;
    } else if (key == "compress_cia_installs") {
        // CIAs installed from now on keep their contents in Azahar's compressed format
        v.compress_cia_installs = ToBool(value);
    } else if (key == "async_shader_compilation") {
        v.async_shader_compilation = ToBool(value);
    } else if (key == "use_disk_shader_cache") {
        v.use_disk_shader_cache = ToBool(value);
    } else if (key == "texture_filter") {
        v.texture_filter = static_cast<Settings::TextureFilter>(number);
    } else if (key == "filter_mode") {
        v.filter_mode = ToBool(value);
    } else if (key == "volume") {
        v.volume = static_cast<float>(std::clamp(real, 0.0, 1.0));
    } else if (key == "graphics_api") {
        // 2 Vulkan (MoltenVK), 3 the native Metal renderer (from Neroli). The renderer is made when a
        // game boots: a change applies to the next game.
        v.graphics_api = number == 3 ? Settings::GraphicsAPI::Metal : Settings::GraphicsAPI::Vulkan;
        LOG_INFO(Frontend, "3DS renderer for the next game: {}", number == 3 ? "Metal" : "Vulkan");
    } else if (key == "use_vsync") {
        v.use_vsync = ToBool(value);
    } else if (key == "shaders_accurate_mul") {
        v.shaders_accurate_mul = ToBool(value);
    } else if (key == "use_hw_shader") {
        v.use_hw_shader = ToBool(value);
    } else if (key == "custom_textures") {
        v.custom_textures = ToBool(value);
    } else if (key == "preload_textures") {
        v.preload_textures = ToBool(value);
    } else if (key == "enable_audio_stretching") {
        v.enable_audio_stretching = ToBool(value);
    } else if (key == "lle_applets") {
        v.lle_applets = ToBool(value);
    } else if (key == "render_3d") {
        v.render_3d = static_cast<Settings::StereoRenderOption>(number);
    } else if (key == "factor_3d") {
        v.factor_3d = static_cast<u32>(std::clamp(number, 0, 100));
    } else if (key == "async_presentation") {
        v.async_presentation = ToBool(value);
    } else if (key == "disable_right_eye_render") {
        v.disable_right_eye_render = ToBool(value);
    } else if (key == "use_skip_duplicate_frames") {
        v.use_skip_duplicate_frames = ToBool(value);
    } else if (key == "turbo_limit") {
        v.turbo_limit = real;
    } else if (key == "translate_capture") {
        // Translate screen: both screens of the next frame, written to `value` as a BMP (the app waits
        // for the file to appear)
        auto& system = Core::System::GetInstance();
        if (!g_running || !system.IsPoweredOn() || value.empty())
            return;
        auto& renderer = system.GPU().Renderer();
        if (renderer.IsScreenshotPending())
            return;
        const Layout::FramebufferLayout layout = Layout::DefaultFrameLayout(800, 960, false, false);
        auto pixels = std::make_shared<std::vector<u8>>(static_cast<std::size_t>(layout.width) * layout.height * 4);
        const std::string path = value;
        const u32 width = layout.width, height = layout.height;
        renderer.RequestScreenshot(pixels->data(), [pixels, path, width, height](bool) {
            WriteBmp(path, pixels->data(), width, height);
        }, layout);
        return;
    } else if (key == "turbo_buttons") {
        g_turbo.store(static_cast<uint32_t>(std::max(number, 0)), std::memory_order_relaxed);
        return;
    } else if (key == "camera") {
        // Outer cameras: the back camera; inner: the front one. Off: a blank picture. Next boot.
        const bool on = ToBool(value);
        for (std::size_t slot = 0; slot < v.camera_name.size(); slot++) {
            v.camera_name[slot] = on ? Camera::IOS_CAMERA_NAME : "blank";
            v.camera_config[slot] = slot == 1 ? "front" : "back";
            v.camera_flip[slot] = 0;
        }
        return;
    } else if (key == "microphone") {
        // Hinoki's microphone sits in the Cubeb slot (there is no cubeb on iOS). Next boot.
        v.input_type = ToBool(value) ? AudioCore::InputType::Cubeb : AudioCore::InputType::Static;
        return;
#ifdef ENABLE_METAL
    } else if (key == "metalfx_upscale") {
        // Native Metal renderer: MetalFX spatial upscaling of each screen to its size on the display
        Metal::SetUpscalerMode(ToBool(value) ? Metal::UpscalerMode::Spatial : Metal::UpscalerMode::Off);
        Metal::SetUpscaleFactor(0.0f);
        return;
    } else if (key == "metal_fast" || key == "display_sync") {
        // Metal renderer, games started afterwards
        (key == "metal_fast" ? g_metal_fast : g_display_sync) = ToBool(value);
        ApplyMetalQuality();
        return;
    } else if (key == "frame_generation" || key == "frame_generation_size" || key == "display_hz") {
        // Native Metal renderer, games started afterwards: 0 off, 1 games below 40 FPS, 2 every game
        Metal::QualityOptions options = Metal::GetQualityOptions();
        if (key == "frame_generation") {
            options.frame_generation = Hinoki::FrameGenerationSupported() ? std::clamp(number, 0, 2) : 0;
            // Loads Apple's interpolation model in the background now, so the game's first frames
            // don't wait ~2 s for it (seen at every boot)
            if (options.frame_generation > 0)
                Hinoki::WarmUpFrameGeneration();
            // Pauses while the made frames come late (heat, battery), comes back when there is room
            options.frame_generation_pause = true;
        } else if (key == "frame_generation_size") {
            options.frame_generation_size = std::clamp(number, 0, 5);
        } else {
            options.display_hz = std::clamp(number, 30, 240);
        }
        Metal::SetQualityOptions(options);
        return;
#endif
    } else if (key == "match_display") {
        g_match_display = ToBool(value);
        return;
    } else if (key == "use_shader_jit") {
        v.use_shader_jit = ToBool(value); // next boot
        return;
    } else if (key == "delay_game_render_thread_us") {
        v.delay_game_render_thread_us = static_cast<u16>(std::clamp(number, 0, 16000));
    } else {
        LOG_WARNING(Frontend, "Unknown setting {}", key);
        return;
    }

    // While a game runs, only what the change needs. System::ApplySettings recreated the audio
    // output, reloaded every input device and rebuilt the screen shaders on every call: a layout
    // change (eight settings at once) or a rotation made the game hitch and the sound cut out.
    if (layout_changed) {
        {
            std::scoped_lock lock{g_window_mutex};
            if (!g_window)
                return;
            g_layout_update = true;
            g_window_update_pending = true;
        }
        std::scoped_lock pause_lock{g_pause_mutex};
        g_pause_cv.notify_all();
        return;
    }
    auto& system = Core::System::GetInstance();
    if (!g_running || !system.IsPoweredOn())
        return;
    if (key == "cpu_clock_percentage") {
        system.CoreTiming().UpdateClockSpeed(v.cpu_clock_percentage.GetValue());
    } else if (key == "enable_audio_stretching") {
        system.DSP().EnableStretching(v.enable_audio_stretching.GetValue());
    } else if (key == "filter_mode" || key == "texture_filter" || key == "render_3d" || key == "factor_3d") {
        auto& renderer_settings = system.GPU().Renderer().Settings();
        renderer_settings.shader_update_requested = true;
        renderer_settings.bg_color_update_requested = true;
    }
    // volume, frame_limit, resolution_factor and the rest are read live (or at the next boot)
}

bool azh_boot(const char* path, void* layer, int width, int height, float scale, bool portrait,
              azh_event_fn events, void* context) {
#ifdef ENABLE_METAL
    ApplyMetalQuality(); // after every setting (the accurate multiplication decides vertex fast math)
#endif
    std::scoped_lock lock{g_session_mutex};
    if (!path || !layer || g_running)
        return false;
    if (g_emu_thread.joinable())
        g_emu_thread.join();

    g_stop = false;
    g_paused = false;
    {
        std::scoped_lock keyboard_lock{g_keyboard_mutex};
        g_keyboard_events = events;
        g_keyboard_context = context;
        g_keyboard_answer.reset();
        g_keyboard_answered = false;
    }
    AudioCore::HinokiSinkSetRunning(true);
    g_running = true;
    g_program_id = 0;
    g_state_request = 0;
    ClearRewind();
    g_rewind_logged = 0;
    g_buttons = 0;
    for (auto& value : g_sticks)
        value = 0.f;
    {
        std::scoped_lock window_lock{g_window_mutex};
        g_window = std::make_unique<EmuWindow_Hinoki>(layer, width, height, scale, portrait);
        // TV mode's window: no layer until a TV connects (the renderers skip it until then)
        g_tv_window = std::make_unique<EmuWindow_Hinoki>(nullptr, 1920, 1080, 1.0f, false, true);
        g_tv_change.reset();
    }
    g_emu_thread = std::thread(EmulationThread, std::string(path), events, context);
    return true;
}

void azh_surface_changed(int width, int height, float scale, bool portrait) {
    if (width <= 0 || height <= 0 || scale <= 0)
        return;
    {
        std::scoped_lock lock{g_window_mutex};
        if (!g_window)
            return;
        g_surface_change = SurfaceChange{width, height, scale, portrait};
        g_layout_update = true;
        g_window_update_pending = true;
    }
    // Wake the emulation thread even if the game is paused. Only that thread touches the renderer.
    std::scoped_lock pause_lock{g_pause_mutex};
    g_pause_cv.notify_all();
}

bool azh_rewind(int index) {
    if (!g_running || index < 0)
        return false;
    int none = -1;
    if (!g_rewind_request.compare_exchange_strong(none, index))
        return false;
    std::scoped_lock pause_lock{g_pause_mutex};
    g_pause_cv.notify_all();
    return true;
}

char* azh_rewind_points_json(void) {
    std::string json = "[";
    {
        std::scoped_lock lock{g_rewind_mutex};
        const auto now = std::chrono::steady_clock::now();
        for (auto it = g_rewind.rbegin(); it != g_rewind.rend(); ++it) {
            if (json.size() > 1)
                json += ',';
            json += fmt::format("{{\"seconds\":{}}}",
                                std::chrono::duration_cast<std::chrono::seconds>(now - it->taken).count());
        }
    }
    json += ']';
    char* out = static_cast<char*>(std::malloc(json.size() + 1));
    if (out)
        std::memcpy(out, json.c_str(), json.size() + 1);
    return out;
}

void azh_set_tv(void* layer, int width, int height, float scale) {
    if (layer && (width <= 0 || height <= 0 || scale <= 0))
        return;
    {
        std::scoped_lock lock{g_window_mutex};
        if (!g_tv_window)
            return;
        g_tv_change = TVChange{layer, width, height, scale};
        g_window_update_pending = true;
    }
    std::scoped_lock pause_lock{g_pause_mutex};
    g_pause_cv.notify_all();
}

void azh_set_paused(bool paused) {
    {
        std::scoped_lock lock{g_pause_mutex};
        g_paused = paused;
    }
    g_pause_cv.notify_all();
    AudioCore::HinokiSinkSetRunning(!paused);
}

void azh_stop(void) {
    {
        std::scoped_lock lock{g_pause_mutex};
        g_stop = true;
        g_paused = false;
    }
    g_pause_cv.notify_all();
    // The emulation thread shuts down its renderer and window, then sends AZH_EVENT_STOPPED.
    // The next boot joins this thread before it creates the next session.
}

void azh_keyboard_result(const char* text, int button) {
    std::scoped_lock lock{g_keyboard_mutex};
    if (!g_keyboard_events)
        return; // no session: nobody asked
    g_keyboard_answer = KeyboardAnswer{text ? text : "", button};
    g_keyboard_answered = true;
}

bool azh_running(void) {
    return g_running;
}

void azh_perf(double* fps, double* speed) {
    if (fps)
        *fps = g_fps;
    if (speed)
        *speed = g_speed;
}

void azh_set_fast_forward(bool on, int percent) {
    Settings::temporary_frame_limit = on ? std::clamp(percent, 0, 1000) : 0;
    Settings::is_temporary_frame_limit = on;
}

bool azh_save_state(int slot) {
    if (!g_running || slot < 0 || slot >= static_cast<int>(Core::SaveStateSlotCount))
        return false;
    unsigned none = 0;
    const unsigned request = (static_cast<unsigned>(slot) << 2) | 1;
    if (!g_state_request.compare_exchange_strong(none, request))
        return false;
    g_pause_cv.notify_all();
    return true;
}

bool azh_load_state(int slot) {
    if (!g_running || slot < 0 || slot >= static_cast<int>(Core::SaveStateSlotCount))
        return false;
    unsigned none = 0;
    const unsigned request = (static_cast<unsigned>(slot) << 2) | 2;
    if (!g_state_request.compare_exchange_strong(none, request))
        return false;
    g_pause_cv.notify_all();
    return true;
}

char* azh_save_states_json(void) {
    const u64 program_id = g_program_id.load();
    std::string out = "[";
    if (program_id != 0) {
        for (const auto& info : Core::ListSaveStates(program_id, 0)) {
            if (out.size() > 1)
                out += ',';
            out += fmt::format(R"({{"slot":{},"time":{},"ok":{}}})", info.slot, info.time,
                               info.status == Core::SaveStateInfo::ValidationStatus::BuildMismatch
                                   ? "false"
                                   : "true");
        }
    }
    out += "]";
    return dup(out);
}

void azh_set_buttons(uint32_t mask) {
    g_buttons.store(mask, std::memory_order_relaxed);
}

void azh_set_stick(int stick, float x, float y) {
    if (stick < 0 || stick > 1)
        return;
    g_sticks[stick * 2] = std::clamp(x, -1.f, 1.f);
    g_sticks[stick * 2 + 1] = std::clamp(y, -1.f, 1.f);
}

void azh_touch(int phase, float x, float y) {
    std::scoped_lock lock{g_window_mutex};
    if (!g_window)
        return;
    const unsigned px = static_cast<unsigned>(std::max(0.f, x));
    const unsigned py = static_cast<unsigned>(std::max(0.f, y));
    switch (phase) {
    case 0:
        g_window->TouchPressed(px, py);
        break;
    case 1:
        g_window->TouchMoved(px, py);
        break;
    default:
        g_window->TouchReleased();
        break;
    }
}

void azh_set_motion(float gx, float gy, float gz, float ax, float ay, float az) {
    g_motion[0] = gx;
    g_motion[1] = gy;
    g_motion[2] = gz;
    g_motion[3] = ax;
    g_motion[4] = ay;
    g_motion[5] = az;
}

} // extern "C"
