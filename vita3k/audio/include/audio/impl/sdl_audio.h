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

#include "../state.h"
#include <SDL3/SDL_audio.h>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <mutex>

class SDLAudioAdapter : public AudioAdapter {
private:
    SDL_AudioDeviceID device_id = 0;
    int device_buffer_samples = 0;
    std::atomic<int> output_rate{ 48000 };
    std::atomic<int> output_frame_bytes{ 8 };
    std::atomic<int> buffer_samples{ 512 };
    SDL_AudioSpec dst_spec{};
    // device_id, paused and suspended: the device can be closed and reopened (suspend_output) while
    // game threads use it
    std::mutex device_mutex;
    std::atomic<bool> paused{ false };
    bool suspended = false;

    static void SDLCALL thread_wakeup_callback(void *userdata, SDL_AudioStream *stream, int additional_amount, int total_amount);

public:
    explicit SDLAudioAdapter(AudioState &audio_state);
    ~SDLAudioAdapter() override;

    bool init() override;
    void switch_state(const bool pause) override;
    void suspend_output() override;
    void resume_output() override;
    AudioOutPortPtr open_port(int nb_channels, int freq, int nb_sample) override;
    void audio_output(AudioOutPort &out_port, const void *buffer) override;
    void set_volume(AudioOutPort &out_port, float volume) override;
    int get_rest_sample(AudioOutPort &out_port) override;
    void wait(AudioOutPort &out_port, uint64_t duration) override;
    void wake_all_ports() override;
};

using AudioStreamPtr = std::shared_ptr<SDL_AudioStream>;

struct SDLAudioOutPort : public AudioOutPort {
    int channels = 2;
    std::atomic<int> stalled_writes{ 0 };
    std::atomic<bool> reported_signal{ false };
    int speed_percent = 100; // the game speed the stream plays at
    // How much stays queued (see audio_output): starts at 48 ms and grows by itself when the queue ran
    // dry while the game was feeding it (an audible crackle), up to 128 ms
    int cushion_us = 48'000;
    int underruns_seen = 0;
    std::chrono::steady_clock::time_point last_raise{};
    std::atomic<int> underruns{ 0 };
    // when the game last put audio (steady clock, ns): a queue that runs dry while the game is
    // silent on purpose (paused, between tracks) is not an underrun
    std::atomic<int64_t> last_put_ns{ 0 };
    AudioStreamPtr stream;
    SDLAudioAdapter &adapter;
    std::mutex mutex;
    std::condition_variable cond_var;
    SDLAudioOutPort(AudioStreamPtr stream, AudioAdapter &adapter)
        : stream(std::move(stream))
        , adapter(dynamic_cast<SDLAudioAdapter &>(adapter)) {}
};
