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

#include <atomic>
#include <chrono>
#include <future>
#include <renderer/commands.h>
#include <renderer/driver_functions.h>
#include <renderer/state.h>
#include <renderer/types.h>
#include <system_error>

#include <display/state.h>
#include <renderer/gl/functions.h>
#include <renderer/gl/state.h>
#include <renderer/vulkan/functions.h>
#if defined(VITA3K_HAS_METAL)
#include <renderer/metal/functions.h>
#endif
#include <renderer/vulkan/state.h>
#include <renderer/vulkan/types.h>

#include <renderer/functions.h>
#include <util/log.h>
#include <util/tracy.h>

namespace renderer {
COMMAND(handle_nop) {
    TRACY_FUNC_COMMANDS(handle_nop);
    // Signal back to client
    int code_to_finish = helper.pop<int>();
    complete_command(renderer, helper, code_to_finish);
}

COMMAND(snapshot_barrier) {
    const std::lock_guard lock(renderer.command_finish_one_mutex);
    renderer.snapshot_barrier_completed = helper.pop<uint64_t>();
    renderer.command_finish_one.notify_all();
}

COMMAND(handle_signal_sync_object) {
    TRACY_FUNC_COMMANDS(handle_signal_sync_object);
    SceGxmSyncObject *sync = helper.pop<Ptr<SceGxmSyncObject>>().get(mem);
    const uint32_t timestamp = helper.pop<uint32_t>();

    if (features.enable_memory_mapping && config.current_config.high_accuracy) {
        assert(renderer.current_backend == renderer::Backend::Vulkan);
        vulkan::signal_sync_object(dynamic_cast<vulkan::VKState &>(renderer), sync, timestamp);
    } else {
        renderer::subject_done(sync, timestamp);
    }
}

COMMAND(handle_wait_sync_object) {
    TRACY_FUNC_COMMANDS(handle_wait_sync_object);
    SceGxmSyncObject *sync = helper.pop<Ptr<SceGxmSyncObject>>().get(mem);
    const uint32_t timestamp = helper.pop<uint32_t>();

    renderer::wishlist(sync, timestamp);
}

COMMAND(handle_notification) {
    TRACY_FUNC_COMMANDS(handle_notification);
    SceGxmNotification notif = helper.pop<SceGxmNotification>();

    {
        std::unique_lock<std::mutex> lock(renderer.notification_mutex);
        uint32_t *val = notif.address.get(mem);
        if (val) // Ratchet and clank Trilogy request this
            *val = notif.value;
    }
    renderer.notification_ready.notify_all();
}

COMMAND(handle_set_screen_filter) {
    TRACY_FUNC_COMMANDS(handle_set_screen_filter);
    std::unique_ptr<std::string> filter(helper.pop<std::string *>());

    switch (renderer.current_backend) {
    case Backend::OpenGL:
        dynamic_cast<gl::GLState &>(renderer).set_screen_filter(*filter);
        break;

    case Backend::Vulkan:
        // the player's choice: a filter stepped down for heat is not put back over it
        dynamic_cast<vulkan::VKState &>(renderer).screen_renderer.filter_before_cooling.clear();
        dynamic_cast<vulkan::VKState &>(renderer).screen_renderer.set_filter(*filter);
        break;

#if defined(VITA3K_HAS_METAL)
    case Backend::Metal:
        dynamic_cast<metal::MetalState &>(renderer).apply_screen_filter(*filter);
        break;
#endif
    }
}

COMMAND(new_frame) {
    TRACY_FUNC_COMMANDS(new_frame);
    DisplayFrameInfo *next_frame = helper.pop<DisplayFrameInfo *>();
    DisplayState *display = helper.pop<DisplayState *>();

    if (next_frame) {
        // set the predicted frame as the next one to render
        std::lock_guard<std::mutex> guard(display->display_info_mutex);
        display->next_rendered_frame = *next_frame;
        display->frame_ready_at = std::chrono::steady_clock::now();
        delete next_frame;

        renderer.should_display = true;
    }

    if (renderer.current_backend == Backend::Vulkan) {
        renderer::Context *active_context = helper.pop<renderer::Context *>();
        if (active_context) {
            vulkan::new_frame(*reinterpret_cast<vulkan::VKContext *>(active_context));
        }
    }
}

using FinishClock = std::chrono::steady_clock;

static bool finish_mapped_work(State &state, FinishClock::time_point deadline) {
    if (state.render_abort.load(std::memory_order_relaxed))
        return false;
    if (state.current_backend != Backend::Vulkan || !state.features.enable_memory_mapping)
        return true;

    auto &vk_state = static_cast<vulkan::VKState &>(state);
    // The wait thread may call back after a snapshot timed out.
    const auto promise = std::make_shared<std::promise<void>>();
    auto callback = std::make_unique<vulkan::CallbackRequestFunction>([promise] { promise->set_value(); });
    const vulkan::CallbackRequest request{ callback.release() };
    const bool posted = deadline == FinishClock::time_point::max() ? vk_state.request_queue.push(request)
                                                                   : vk_state.request_queue.try_push(request);
    if (!posted) {
        delete request.callback;
        return false;
    }

    auto future = promise->get_future();
    while (future.wait_for(std::chrono::milliseconds(5)) != std::future_status::ready) {
        if (state.render_abort.load(std::memory_order_relaxed) || vk_state.request_queue.is_aborted() || FinishClock::now() >= deadline)
            return false;
    }
    return true;
}

// Client side function
void finish(State &state, Context *context) {
    renderer::send_single_command(state, context, renderer::CommandOpcode::Nop, true, 1);
    finish_mapped_work(state, FinishClock::time_point::max());
}

bool finish_for_snapshot(State &state) {
    const auto deadline = FinishClock::now() + std::chrono::seconds(2);
    std::unique_lock lock(state.command_finish_one_mutex);
    const uint64_t ticket = ++state.snapshot_barrier_submitted;
    auto *cmd = make_command(generic_command_allocate, generic_command_free, CommandOpcode::SnapshotBarrier, nullptr, ticket);
    if (!cmd)
        return false;
    if (!state.command_buffer_queue.try_push(CommandList{ .first = cmd, .last = cmd, .context = nullptr })) {
        generic_command_free(cmd);
        return false;
    }
    // The ticket belongs to the renderer and stays valid even if the caller leaves.
    const bool ready = state.command_finish_one.wait_until(lock, deadline, [&] {
        return state.snapshot_barrier_completed >= ticket || state.render_abort.load(std::memory_order_relaxed);
    });
    lock.unlock();
    return ready && finish_mapped_work(state, deadline);
}

int wait_for_status(State &state, int *status, int signal, bool wake_on_equal) {
    std::unique_lock<std::mutex> lock(state.command_finish_one_mutex);
    const bool wake_on_unequal = !wake_on_equal;
    if ((*status == signal) ^ wake_on_unequal) {
        // Signaled, return
        return *status;
    }

    // unblock threads if shutting down
    state.command_finish_one.wait(lock, [&]() {
        return state.render_abort.load(std::memory_order_relaxed)
            || ((*status == signal) ^ wake_on_unequal);
    });
    return *status;
}

SyncWaitResult wishlist(SceGxmSyncObject *sync_object, const uint32_t timestamp, const int32_t timeout_micros) {
    if (!sync_object)
        return SyncWaitResult::Ready;
    std::unique_lock<std::mutex> lock(sync_object->lock, std::defer_lock);
    // The sync object lives in game memory. A game whose memory got overwritten (it crashed a thread
    // first) can hand over one whose lock is garbage, and locking that threw out of the render thread
    // and ended the app (Danganronpa 2). Skip the wait instead: the game is already broken, the app
    // stays up and can return to the library.
    try {
        lock.lock();
    } catch (const std::system_error &e) {
        static std::atomic_flag logged = ATOMIC_FLAG_INIT;
        if (!logged.test_and_set())
            LOG_ERROR("A GPU sync object in game memory is damaged ({}): not waiting on it", e.what());
        return SyncWaitResult::Ready;
    }
    if (sync_object->timestamp_current < timestamp) {
        const auto &pred = [&]() {
            return sync_object->being_deleted || sync_object->timestamp_current >= timestamp;
        };

        // The condition variable is in game memory too: the same damage can make waiting throw
        try {
            if (timeout_micros == -1) {
                sync_object->cond.wait(lock, pred);
            } else if (!sync_object->cond.wait_for(lock, std::chrono::microseconds(timeout_micros), pred)) {
                return SyncWaitResult::TimedOut;
            }
        } catch (const std::system_error &e) {
            static std::atomic_flag logged_wait = ATOMIC_FLAG_INIT;
            if (!logged_wait.test_and_set())
                LOG_ERROR("A GPU sync object in game memory is damaged ({}): not waiting on it", e.what());
            if (lock.owns_lock()) {
                try {
                    lock.unlock();
                } catch (...) {
                }
            }
            return SyncWaitResult::Ready;
        }
    }
    if (sync_object->being_deleted)
        return SyncWaitResult::Shutdown;
    return SyncWaitResult::Ready;
}

void subject_done(SceGxmSyncObject *sync_object, const uint32_t timestamp) {
    assert(sync_object->timestamp_ahead >= timestamp);
    {
        std::unique_lock<std::mutex> lock(sync_object->lock);
        sync_object->timestamp_current = std::max(sync_object->timestamp_current.load(), timestamp);
    }
    // maybe notify_one is enough
    sync_object->cond.notify_all();
}

void submit_command_list(State &state, renderer::Context *context, CommandList &command_list) {
    command_list.context = context;
    state.command_buffer_queue.push(std::move(command_list));
}
} // namespace renderer
