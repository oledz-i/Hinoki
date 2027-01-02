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

#include "audio/impl/sdl_audio.h"
#include "util/game_speed.h"
#include "util/log.h"

#include <SDL3/SDL_audio.h>
#include <SDL3/SDL_hints.h>
#include <algorithm>
#include <chrono>

#if defined(VITA3K_PLATFORM_IOS)
extern "C" void v3k_recover_audio();
#endif

#define SDL_CHECK_EXT(condition, ret)                         \
    do {                                                      \
        if (!(condition)) {                                   \
            LOG_ERROR("SDL audio error: {}", SDL_GetError()); \
            return ret;                                       \
        }                                                     \
    } while (0)

#define SDL_CHECK(f_call) SDL_CHECK_EXT(f_call, {})
#define SDL_CHECK_VOID(f_call) SDL_CHECK_EXT(f_call, )
#define SDL_CHECK_NEG(f_call) SDL_CHECK_EXT((f_call) >= 0, {})

static int get_threshold_samples(const int device_buffer_samples) {
    return 4 * device_buffer_samples;
}

void SDLCALL SDLAudioAdapter::thread_wakeup_callback(void *userdata, SDL_AudioStream *stream, int additional_amount, int total_amount) {
    assert(userdata != nullptr);
    assert(stream != nullptr);
    SDLAudioOutPort *port = static_cast<SDLAudioOutPort *>(userdata);
    // The device wanted more than was queued (additional_amount is the shortfall): if the game was
    // feeding the stream moments ago, that was a gap in the sound
    if (additional_amount > 0 && !port->stopping) {
        const int64_t now = std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
        const int64_t last = port->last_put_ns.load(std::memory_order_relaxed);
        if (last != 0 && now - last < 100'000'000)
            port->underruns.fetch_add(1, std::memory_order_relaxed);
    }
    const int samples_available = port->adapter.get_rest_sample(*port);
    if (samples_available < get_threshold_samples(port->adapter.buffer_samples.load()) || additional_amount > 0) {
        port->cond_var.notify_one();
    }
}

// iOS: SDL sets the audio session up itself each time it opens or closes the device. With no category
// hint it picks Playback with MixWithOthers and DuckOthers, so other apps' sound was turned down while a
// game's audio was open; and when it deactivates the session on close it doesn't tell the other apps
// they can play again. Hinoki puts its own setup back after SDL (Playback, mixing, no ducking), and
// after a close hands the session back telling the others. Weak: only the iOS app defines them.
extern "C" __attribute__((weak)) void v3k_audio_device_opened(void);
extern "C" __attribute__((weak)) void v3k_audio_device_closed(void);

static void audio_device_opened() {
    if (v3k_audio_device_opened)
        v3k_audio_device_opened();
}

static void audio_device_closed() {
    if (v3k_audio_device_closed)
        v3k_audio_device_closed();
}

SDLAudioAdapter::SDLAudioAdapter(AudioState &audio_state)
    : AudioAdapter(audio_state) {}

SDLAudioAdapter::~SDLAudioAdapter() {
    if (device_id > 0) {
        SDL_CloseAudioDevice(device_id);
        audio_device_closed();
    }
}

bool SDLAudioAdapter::init() {
    // SDL3 default is 1024 sample frames for 48kHz audio, which is higher than cubeb.
    // Request smaller device buffer for lower latency callbacks.
    // 512 sample frames = 2048 bytes for stereo 16-bit, matching cubeb's callback size.
    SDL_SetHint(SDL_HINT_AUDIO_DEVICE_SAMPLE_FRAMES, "512");
    device_id = SDL_OpenAudioDevice(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, nullptr);
    SDL_CHECK_EXT(device_id > 0, false);
    audio_device_opened();
    return true;
}

void SDLAudioAdapter::switch_state(const bool pause) {
    paused = pause;
    // Called on the main thread when the app leaves or returns. If the device is being opened or
    // closed right now (that waits on iOS), don't wait: the open applies paused when it finishes.
    std::unique_lock<std::mutex> lock(device_mutex, std::try_to_lock);
    if (!lock.owns_lock())
        return;
    if (device_id == 0)
        return; // suspended: applied when the device is reopened
    if (pause)
        SDL_CHECK_VOID(SDL_PauseAudioDevice(device_id));
    else
        SDL_CHECK_VOID(SDL_ResumeAudioDevice(device_id));
}

// iOS: a paused SDL device still keeps its audio queue running (playing silence), so the app could not
// hand the audio session back when it left the screen (other apps' videos stayed blocked). And when the
// session was handed back anyway, iOS stopped the queue behind SDL's back and SDL never restarted it:
// the game had no sound on return. Closing the device stops the queue cleanly (SDL also deactivates its
// session), and reopening it on return starts a fresh one; the game's streams are bound to it again.
void SDLAudioAdapter::suspend_output() {
    std::lock_guard<std::mutex> lock(device_mutex);
    if (device_id == 0)
        return;
    SDL_CloseAudioDevice(device_id); // also unbinds the streams, which keep their data
    device_id = 0;
    suspended = true;
    audio_device_closed();
    LOG_INFO("Audio output released (off screen)");
}

void SDLAudioAdapter::resume_output() {
    std::lock_guard<std::mutex> state_lock(state.mutex);
    std::lock_guard<std::mutex> lock(device_mutex);
    if (!suspended) {
        // A pause request can race with open_port or a previous reopen.
        if (device_id && !paused.load() && SDL_AudioDevicePaused(device_id))
            SDL_ResumeAudioDevice(device_id);
        return;
    }
    device_id = SDL_OpenAudioDevice(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, nullptr);
    if (device_id == 0) {
        LOG_ERROR("Audio output could not be reopened: {}", SDL_GetError());
        return;
    }
    audio_device_opened();
    bool ready = SDL_GetAudioDeviceFormat(device_id, &dst_spec, &device_buffer_samples);
    if (ready) {
        output_rate = dst_spec.freq;
        output_frame_bytes = SDL_AUDIO_FRAMESIZE(dst_spec);
        buffer_samples = device_buffer_samples;
    }
    for (auto &[_, port_ptr] : state.out_ports) {
        if (!ready)
            break;
        auto &port = static_cast<SDLAudioOutPort &>(*port_ptr);
        port.stalled_writes = 0;
        port.last_put_ns = 0;
        SDL_ClearAudioStream(port.stream.get());
        ready = SDL_BindAudioStream(device_id, port.stream.get());
    }
    if (ready)
        ready = paused.load() ? SDL_PauseAudioDevice(device_id) : SDL_ResumeAudioDevice(device_id);
    if (!ready) {
        LOG_ERROR("Audio output could not restore playback: {}", SDL_GetError());
        SDL_CloseAudioDevice(device_id);
        device_id = 0;
        audio_device_closed();
        return;
    }
    suspended = false;
    LOG_INFO("Audio output reopened ({} streams)", state.out_ports.size());
}

AudioOutPortPtr SDLAudioAdapter::open_port(int nb_channels, int freq, int nb_sample) {
    SDL_AudioSpec src_spec = {
        .format = SDL_AUDIO_S16LE,
        .channels = nb_channels,
        .freq = freq
    };
    std::unique_lock<std::mutex> device_lock(device_mutex);
    if (device_id != 0) {
        SDL_CHECK(SDL_GetAudioDeviceFormat(device_id, &dst_spec, &device_buffer_samples));
        output_rate = dst_spec.freq;
        output_frame_bytes = SDL_AUDIO_FRAMESIZE(dst_spec);
        buffer_samples = device_buffer_samples;
    }
    const AudioStreamPtr stream(SDL_CreateAudioStream(&src_spec, &dst_spec), SDL_DestroyAudioStream);
    SDL_CHECK(stream);
    // While suspended the stream is bound when the device is reopened
    if (device_id != 0)
        SDL_CHECK(SDL_BindAudioStream(device_id, stream.get()));
    device_lock.unlock();
    auto port = std::make_shared<SDLAudioOutPort>(stream, *this);
    SDL_CHECK(SDL_SetAudioStreamGetCallback(stream.get(), SDLAudioAdapter::thread_wakeup_callback, port.get()));
    port->channels = nb_channels;
    port->len_microseconds = (nb_sample * 1'000'000ULL) / freq;
    port->len_bytes = nb_sample * nb_channels * sizeof(int16_t);
    {
        std::lock_guard<std::mutex> lock(device_mutex);
        if (device_id && !paused.load() && SDL_AudioDevicePaused(device_id))
            SDL_ResumeAudioDevice(device_id);
    }
    LOG_INFO("Audio port opened: {} channels, {} Hz, {} samples, output {} Hz", nb_channels, freq, nb_sample, output_rate.load());
    return port;
}

void SDLAudioAdapter::audio_output(AudioOutPort &out_port, const void *buffer) {
    if (out_port.stopping)
        return;

    //  Put audio to the port's stream and see how much is left to play.
    SDLAudioOutPort &port = static_cast<SDLAudioOutPort &>(out_port);
    // Game speed: the stream plays faster or slower (higher or lower pitch), and the wait below paces the
    // game's audio thread, and everything it times by its audio, at that speed
    const int speed = game_speed::percent();
    if (speed != port.speed_percent) {
        port.speed_percent = speed;
        SDL_SetAudioStreamFrequencyRatio(port.stream.get(), static_cast<float>(speed) / 100.0f);
    }
    // If there's lots of audio left to play, stop this thread until the device has played it down.
    // The game's audio thread is paced by this wait (a Vita blocks here until its buffer is out), and
    // so is everything a game times by its audio: voices, subtitles, cutscenes. The device callback
    // wakes this thread on every refill, so the level is checked again after each wake: waiting for
    // one wake only let the game put one buffer per device refill, and on iOS (smaller, more frequent
    // refills than a game's buffer) games ran their dialogue up to 2x too fast (Dragon Ball Z: Battle of
    // Z, Dynasty Warriors 8) while the queued sound fell further and further behind.
    // At least 48 ms stays queued: with only four of the phone's small device buffers (~20-40 ms), a
    // game audio thread held up briefly by a busy CPU let the queue run dry, and the sound crackled
    // (Minecraft with every core busy). The pacing is the same, the cushion is bigger
    // The cushion grows when the queue ran dry while the game fed it (16 ms a step, at most every
    // half second, up to 128 ms): a game whose audio thread is held up longer than the cushion by a
    // busy CPU crackled at every hold-up (Gravity Rush on Metal: its mixer thread at ~45% next to two
    // physics threads at ~55%). A little more latency, no gaps
    const auto now = std::chrono::steady_clock::now();
    if (const int underruns = port.underruns.load(std::memory_order_relaxed); underruns != port.underruns_seen) {
        port.underruns_seen = underruns;
        if (port.cushion_us < 128'000 && now - port.last_raise > std::chrono::milliseconds(500)) {
            port.cushion_us += 16'000;
            port.last_raise = now;
            LOG_INFO("Audio: the sound had a gap (the game's audio came late), keeping {} ms queued from now on", port.cushion_us / 1000);
        }
    }
    const int rate = std::max(output_rate.load(), 1);
    const int cushion = static_cast<int>(static_cast<uint64_t>(port.cushion_us) * rate / 1'000'000ULL);
    const int threshold = std::max({ get_threshold_samples(buffer_samples.load()), cushion,
        static_cast<int>(static_cast<uint64_t>(out_port.len_microseconds) * rate / 1'000'000ULL) });
    // never longer than a few buffers in all: a device that stopped consuming (closed off screen, iOS
    // interrupting the audio) must not hang the game's audio thread
    const auto give_up = std::chrono::steady_clock::now() + std::chrono::microseconds(game_speed::scale_duration(out_port.len_microseconds * 4) + 20'000);
    while (get_rest_sample(port) > threshold && std::chrono::steady_clock::now() < give_up) {
        std::unique_lock<std::mutex> lock(port.mutex);
        port.cond_var.wait_until(lock, std::min(give_up, std::chrono::steady_clock::now() + std::chrono::microseconds(out_port.len_microseconds)));
        if (out_port.stopping)
            return;
    }
#if defined(VITA3K_PLATFORM_IOS)
    // Bound queued audio if iOS has stopped pulling from a still-open device.
    if (std::chrono::steady_clock::now() >= give_up && get_rest_sample(port) > threshold) {
        if (!paused.load() && ++port.stalled_writes >= 3) {
            port.stalled_writes = 0;
            v3k_recover_audio();
        }
        return;
    }
    port.stalled_writes = 0;
    if (!port.reported_signal.load(std::memory_order_relaxed) && buffer && out_port.len_bytes > 0) {
        const auto *pcm = static_cast<const uint8_t *>(buffer);
        if (std::any_of(pcm, pcm + out_port.len_bytes, [](uint8_t b) { return b != 0; })) {
            port.reported_signal = true;
            LOG_INFO("Audio: first non-silent PCM, stream gain {}", SDL_GetAudioStreamGain(port.stream.get()));
        }
    }
#endif
    SDL_CHECK_VOID(SDL_PutAudioStreamData(port.stream.get(), buffer, out_port.len_bytes));
    port.last_put_ns.store(std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count(), std::memory_order_relaxed);
}

void SDLAudioAdapter::set_volume(AudioOutPort &out_port, float volume) {
    SDL_CHECK_VOID(SDL_SetAudioStreamGain(static_cast<SDLAudioOutPort &>(out_port).stream.get(), volume));
}

int SDLAudioAdapter::get_rest_sample(AudioOutPort &out_port) {
    auto &port = static_cast<SDLAudioOutPort &>(out_port);
    const int bytes_available = SDL_GetAudioStreamAvailable(port.stream.get());
    SDL_CHECK_NEG(bytes_available);
    // we have the number of bytes left, we can convert it back to the number of samples left
    return bytes_available / std::max(1, output_frame_bytes.load());
}

void SDLAudioAdapter::wait(AudioOutPort &out_port, uint64_t duration) {
    // On a busy CPU, a thread waiting for a timer can be woken up several device buffers too late. The audio callback isn't
    // subject to this, so let it wake this thread up too: this way the wait is never much longer than one device buffer
    auto &port = static_cast<SDLAudioOutPort &>(out_port);
    const auto end = std::chrono::steady_clock::now() + std::chrono::microseconds(duration);
    std::unique_lock<std::mutex> lock(port.mutex);
    while (!out_port.stopping && std::chrono::steady_clock::now() < end) {
        port.cond_var.wait_until(lock, end);
    }
}

void SDLAudioAdapter::wake_all_ports() {
    for (auto &[_, port_ptr] : state.out_ports) {
        auto &port = static_cast<SDLAudioOutPort &>(*port_ptr);
        {
            std::lock_guard<std::mutex> lock(port.mutex);
        }
        port.cond_var.notify_all();
    }
}
