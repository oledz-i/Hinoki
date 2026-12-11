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

#include <savestate/savestate.h>

#include <display/functions.h>
#include <display/state.h>
#include <emuenv/state.h>
#include <gxm/state.h>
#include <io/state.h>
#include <kernel/state.h>
#include <mem/functions.h>
#include <mem/snapshot.h>
#include <mem/state.h>
#include <modules/snapshot.h>
#include <packages/sfo.h>
#include <renderer/functions.h>
#include <renderer/state.h>
#include <util/log.h>
#include <util/state_stream.h>

#include <stb_image_write.h>

#if __has_include(<zstd.h>)
#include <zstd.h>
#define HINOKI_STATE_ZSTD 1
#endif

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <deque>
#include <future>
#include <mutex>
#include <thread>
#include <vector>

namespace savestate {

namespace {

constexpr char MAGIC[8] = { 'H', 'N', 'K', 'S', 'T', 'A', 'T', 'E' };
// The file's own layout; each part also has a version of its own (state::Writer sections)
// 2: counts are 64 bits throughout, and the modules come before GXM (states from version 1 can't
// be read: their counts and section order didn't match what the loader reads)
constexpr uint32_t FORMAT_VERSION = 2;
constexpr uint32_t CHUNK_META = 1;
constexpr uint32_t CHUNK_MEMORY = 2;
constexpr uint32_t CHUNK_END = 3;
// The memory is written in pieces of this size, so it's never all copied at once
constexpr size_t MEMORY_PIECE = 8 * 1024 * 1024;
constexpr size_t MAX_METADATA_SIZE = 128 * 1024 * 1024;

size_t chunk_limit(uint32_t kind) {
    switch (kind) {
    case CHUNK_META:
        return MAX_METADATA_SIZE;
    case CHUNK_MEMORY:
        return MEMORY_PIECE;
    default:
        return 0;
    }
}

std::atomic<bool> saving{ false };

using Clock = std::chrono::steady_clock;

// Polls until done() or the time runs out
template <typename Done>
bool wait_for(std::chrono::milliseconds limit, Done done) {
    const auto deadline = Clock::now() + limit;
    while (!done()) {
        if (Clock::now() >= deadline)
            return false;
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    return true;
}

// Refusals that pass within moments (the game was caught mid-frame), as opposed to the game being
// somewhere a state can't be taken (a video, a dialog, a connection)
bool transient_refusal(const std::string &why) {
    static constexpr const char *passing[] = {
        "a frame is still being shown",
        "a scene is being drawn",
        "drawing commands are waiting to be sent",
        "the game's audio is updating",
        "the game is releasing audio voices",
    };
    for (const char *reason : passing) {
        if (why == reason)
            return true;
    }
    return why.find("compil") != std::string::npos || why.find("busy") != std::string::npos;
}

Result fail(const std::string &error) {
    return { false, error };
}

struct File {
    FILE *f = nullptr;
#ifdef HINOKI_STATE_ZSTD
    std::vector<uint8_t> compression_buffer;
    ZSTD_CCtx *encoder = nullptr;
    ZSTD_DCtx *decoder = nullptr;
#endif
    ~File() {
#ifdef HINOKI_STATE_ZSTD
        ZSTD_freeCCtx(encoder);
        ZSTD_freeDCtx(decoder);
#endif
        if (f)
            std::fclose(f);
    }
    bool write(const void *data, size_t size) { return std::fwrite(data, 1, size, f) == size; }
    bool read(void *data, size_t size) { return std::fread(data, 1, size, f) == size; }
};

bool write_chunk(File &file, uint32_t kind, const uint8_t *data, size_t size) {
    const uint8_t *stored = data;
    size_t stored_size = size;
    uint8_t compressed = 0;
#ifdef HINOKI_STATE_ZSTD
    if (size > 0 && !file.encoder)
        file.encoder = ZSTD_createCCtx();
    if (size > 0 && file.encoder) {
        auto &packed = file.compression_buffer;
        packed.resize(ZSTD_compressBound(size));
        const int level = kind == CHUNK_MEMORY ? -2 : 1;
        const size_t result = ZSTD_compressCCtx(file.encoder, packed.data(), packed.size(), data, size, level);
        if (!ZSTD_isError(result) && result < size) {
            stored = packed.data();
            stored_size = result;
            compressed = 1;
        }
    }
#endif
    const uint64_t raw_size = size;
    const uint64_t stored_size64 = stored_size;
    return file.write(&kind, 4) && file.write(&raw_size, 8) && file.write(&stored_size64, 8) && file.write(&compressed, 1)
        && (stored_size == 0 || file.write(stored, stored_size));
}

// A piece of memory compressed on its own (a worker thread does it while the next one is copied), in
// the layout write_chunk writes
struct Packed {
    std::vector<uint8_t> data;
    uint64_t raw_size = 0;
    bool compressed = false;
};

Packed pack_memory_piece(std::vector<uint8_t> piece) {
    Packed out;
    out.raw_size = piece.size();
#ifdef HINOKI_STATE_ZSTD
    if (!piece.empty()) {
        std::vector<uint8_t> packed(ZSTD_compressBound(piece.size()));
        const size_t result = ZSTD_compress(packed.data(), packed.size(), piece.data(), piece.size(), -2);
        if (!ZSTD_isError(result) && result < piece.size()) {
            packed.resize(result);
            out.data = std::move(packed);
            out.compressed = true;
            return out;
        }
    }
#endif
    out.data = std::move(piece);
    return out;
}

bool write_packed(File &file, uint32_t kind, const Packed &packed) {
    const uint64_t stored_size = packed.data.size();
    const uint8_t compressed = packed.compressed ? 1 : 0;
    return file.write(&kind, 4) && file.write(&packed.raw_size, 8) && file.write(&stored_size, 8) && file.write(&compressed, 1)
        && (stored_size == 0 || file.write(packed.data.data(), stored_size));
}

// With surface sync off, the picture on screen exists only on the GPU. A loaded game shows its last
// buffer again until it draws a new one (a menu that doesn't redraw, the first moments after a load),
// and the screen would then read the empty memory under it: black. The picture is written into the
// buffer it was shown from, so the memory holds it. Metal surfaces also stay GPU-side when the
// surface-sync option is on.
void write_back_shown_frame(EmuEnvState &emuenv) {
    if (!emuenv.renderer || (!emuenv.renderer->disable_surface_sync && emuenv.renderer->current_backend != renderer::Backend::Metal))
        return;
    DisplayFrameInfo info;
    {
        const std::lock_guard<std::mutex> lock(emuenv.display.display_info_mutex);
        info = emuenv.display.next_rendered_frame;
    }
    if (!info.base || info.pitch == 0 || info.image_size.x <= 0 || info.image_size.y <= 0
        || info.pixelformat != SCE_DISPLAY_PIXELFORMAT_A8B8G8R8 || info.pitch < static_cast<uint32_t>(info.image_size.x))
        return;

    uint32_t width = 0, height = 0;
    const std::vector<uint32_t> shown = emuenv.renderer->dump_frame(emuenv.display, width, height);
    if (width == 0 || height == 0 || shown.size() < static_cast<size_t>(width) * height)
        return;

    // The picture is as large as the game's resolution times the upscaling: back to the game's own size
    const uint32_t native_w = static_cast<uint32_t>(info.image_size.x);
    const uint32_t native_h = static_cast<uint32_t>(info.image_size.y);
    const uint64_t bytes = (uint64_t(info.pitch) * (native_h - 1) + native_w) * sizeof(uint32_t);
    if (!is_valid_addr_range_size(emuenv.mem, info.base.address(), bytes))
        return;
    std::vector<uint32_t> row(native_w);
    for (uint32_t y = 0; y < native_h; y++) {
        const uint32_t source_y = std::min<uint32_t>(height - 1, static_cast<uint32_t>(uint64_t(y) * height / native_h));
        for (uint32_t x = 0; x < native_w; x++) {
            const uint32_t source_x = std::min<uint32_t>(width - 1, static_cast<uint32_t>(uint64_t(x) * width / native_w));
            row[x] = shown[static_cast<size_t>(source_y) * width + source_x];
        }
        const auto address = static_cast<Address>(uint64_t(info.base.address()) + uint64_t(y) * info.pitch * sizeof(uint32_t));
        mem_snapshot::write_range(emuenv.mem, address, native_w * sizeof(uint32_t), reinterpret_cast<const uint8_t *>(row.data()));
    }
    LOG_INFO("Save state: the shown picture ({}x{}) was written back to memory", native_w, native_h);
}

// Reads the next chunk into out. false at a bad or cut file.
bool read_chunk(File &file, uint32_t &kind, std::vector<uint8_t> &out, std::string &error) {
    uint64_t raw_size = 0, stored_size = 0;
    uint8_t compressed = 0;
    if (!file.read(&kind, 4) || !file.read(&raw_size, 8) || !file.read(&stored_size, 8) || !file.read(&compressed, 1)) {
        error = "the state file is cut short";
        return false;
    }
    if (kind < CHUNK_META || kind > CHUNK_END || raw_size > chunk_limit(kind)
        || stored_size > raw_size || compressed > 1
        || (compressed == 0 && stored_size != raw_size)
        || (compressed != 0 && (stored_size == 0 || stored_size >= raw_size))) {
        error = "the state file has an invalid chunk";
        return false;
    }
    out.resize(raw_size);
    if (!compressed) {
        if (stored_size != raw_size || (raw_size && !file.read(out.data(), raw_size))) {
            error = "the state file is cut short";
            return false;
        }
        return true;
    }
#ifdef HINOKI_STATE_ZSTD
    if (!file.decoder)
        file.decoder = ZSTD_createDCtx();
    if (!file.decoder) {
        error = "there is not enough memory to open the state";
        return false;
    }
    auto &packed = file.compression_buffer;
    packed.resize(stored_size);
    if (!file.read(packed.data(), stored_size)) {
        error = "the state file is cut short";
        return false;
    }
    const size_t result = ZSTD_decompressDCtx(file.decoder, out.data(), out.size(), packed.data(), packed.size());
    if (ZSTD_isError(result) || result != raw_size) {
        error = "the state file is damaged";
        return false;
    }
    return true;
#else
    error = "this build can't read compressed states";
    return false;
#endif
}

struct Header {
    std::string title_id;
    std::string title;
    std::string app_version;
    std::string self_path;
    std::string build;
    uint64_t saved_at = 0;
};

bool write_header(File &file, const Header &header) {
    state::Writer out;
    out.str(header.title_id);
    out.str(header.title);
    out.str(header.app_version);
    out.str(header.self_path);
    out.str(header.build);
    out.u64(header.saved_at);
    const uint32_t version = FORMAT_VERSION;
    const uint32_t size = static_cast<uint32_t>(out.data.size());
    return file.write(MAGIC, sizeof(MAGIC)) && file.write(&version, 4) && file.write(&size, 4) && file.write(out.data.data(), out.data.size());
}

bool read_header(File &file, Header &header, std::string &error) {
    char magic[sizeof(MAGIC)];
    uint32_t version = 0, size = 0;
    if (!file.read(magic, sizeof(magic)) || std::memcmp(magic, MAGIC, sizeof(MAGIC)) != 0) {
        error = "this isn't a Hinoki save state";
        return false;
    }
    if (!file.read(&version, 4) || !file.read(&size, 4) || size > 1024 * 1024) {
        error = "the state file is damaged";
        return false;
    }
    if (version != FORMAT_VERSION) {
        error = "this state was made by a different version of Hinoki. Save it again with this one";
        return false;
    }
    std::vector<uint8_t> data(size);
    if (!file.read(data.data(), size)) {
        error = "the state file is cut short";
        return false;
    }
    state::Reader in(data);
    header.title_id = in.str();
    header.title = in.str();
    header.app_version = in.str();
    header.self_path = in.str();
    header.build = in.str();
    header.saved_at = in.u64();
    if (!in.ok()) {
        error = "the state file is damaged";
        return false;
    }
    return true;
}

// A version-2 state ends with a zero-length CHUNK_END. Check the footer before a
// picker offers to restart the game, without reading or decompressing its memory.
bool verify_footer(File &file, std::string &error) {
    constexpr long chunk_header_size = 4 + 8 + 8 + 1;
#ifdef _WIN32
    const auto tell = _ftelli64;
    const auto seek = _fseeki64;
#else
    const auto tell = ftello;
    const auto seek = fseeko;
#endif
    const auto payload = tell(file.f);
    uint32_t kind = 0;
    uint64_t raw_size = 0, stored_size = 0;
    uint8_t compressed = 0;
    if (payload < 0 || seek(file.f, -chunk_header_size, SEEK_END) != 0
        || tell(file.f) <= payload
        || !file.read(&kind, sizeof(kind)) || !file.read(&raw_size, sizeof(raw_size))
        || !file.read(&stored_size, sizeof(stored_size)) || !file.read(&compressed, sizeof(compressed))
        || kind != CHUNK_END || raw_size != 0 || stored_size != 0 || compressed != 0
        || seek(file.f, payload, SEEK_SET) != 0) {
        error = "the state file is incomplete or damaged";
        return false;
    }
    return true;
}

// A smaller copy of the screen for the slot list
void write_thumbnail(const fs::path &path, std::vector<uint32_t> frame, uint32_t width, uint32_t height) {
    std::error_code ec;
    if (width == 0 || height == 0 || frame.size() < static_cast<size_t>(width) * height) {
        fs::remove(path, ec);
        return;
    }
    const uint32_t scale = std::max<uint32_t>(1, (width + 319) / 320);
    const uint32_t out_w = width / scale;
    const uint32_t out_h = height / scale;
    std::vector<uint32_t> small(static_cast<size_t>(out_w) * out_h);
    for (uint32_t y = 0; y < out_h; y++) {
        for (uint32_t x = 0; x < out_w; x++) {
            uint32_t sum[4] = {};
            for (uint32_t dy = 0; dy < scale; dy++) {
                for (uint32_t dx = 0; dx < scale; dx++) {
                    const uint32_t pixel = frame[static_cast<size_t>(y * scale + dy) * width + x * scale + dx];
                    for (int c = 0; c < 4; c++)
                        sum[c] += (pixel >> (c * 8)) & 0xFF;
                }
            }
            const uint32_t n = scale * scale;
            small[static_cast<size_t>(y) * out_w + x] = (sum[0] / n) | ((sum[1] / n) << 8) | ((sum[2] / n) << 16) | 0xFF000000;
        }
    }
    const fs::path pending = fs::path(path).concat(".tmp");
    const std::string out = fs_utils::path_to_utf8(pending);
    if (stbi_write_png(out.c_str(), static_cast<int>(out_w), static_cast<int>(out_h), 4, small.data(), static_cast<int>(out_w * 4)) == 1) {
        fs::rename(pending, path, ec);
        if (!ec)
            return;
    }
    LOG_WARN("Save state: the thumbnail could not be written");
    fs::remove(pending, ec);
    fs::remove(path, ec);
}

// The allocations whose bytes are saved, in order
std::vector<mem_snapshot::Allocation> content_ranges(const MemState &mem, const mem_snapshot::Layout &layout) {
    std::vector<mem_snapshot::Allocation> ranges;
    for (const auto &allocation : layout.allocations) {
        if (!mem_snapshot::is_null_allocation(mem, allocation))
            ranges.push_back(allocation);
    }
    return ranges;
}

// Lets the game go again however save() ends
struct Release {
    EmuEnvState &emuenv;
    const std::function<void(bool)> &set_capture_running;
    bool resumed = false;
    void resume() {
        if (resumed)
            return;
        resumed = true;
        KernelState &kernel = emuenv.kernel;
        kernel.snapshot_boundary_armed = false;
        // Apply current pause reasons before the threads are let go.
        set_capture_running(false);
        kernel.snapshot_active = false;
        kernel.set_snapshot_hold(false, false);
    }
    ~Release() {
        resume();
        saving = false;
    }
};

} // namespace

bool busy() {
    return saving.load();
}

Result save(EmuEnvState &emuenv, const fs::path &path, const std::string &build, const std::function<void(bool)> &set_capture_running) {
    bool expected = false;
    if (!saving.compare_exchange_strong(expected, true))
        return fail("a state is already being saved");

    KernelState &kernel = emuenv.kernel;
    MemState &mem = emuenv.mem;
    const auto started = Clock::now();
    Release release{ emuenv, set_capture_running };

    // The screen as it is, for the slot's picture
    uint32_t frame_w = 0, frame_h = 0;
    std::vector<uint32_t> frame = emuenv.renderer->dump_frame(emuenv.display, frame_w, frame_h);

    // A paused game (the game menu is open) runs on until the end of its scene
    set_capture_running(true);

    // Up to a few tries: a try that lands while a frame is being handed over lets the game run on
    // for a moment and tries again, instead of failing
    constexpr int TRIES = 4;
    std::string why;
    bool captured = false;
    for (int attempt = 1; attempt <= TRIES && !captured; attempt++) {
        if (attempt > 1) {
            kernel.snapshot_boundary_armed = false;
            kernel.snapshot_active = false;
            kernel.set_snapshot_hold(false, false);
            std::this_thread::sleep_for(std::chrono::milliseconds(50 * attempt));
        }

        // 1. The end of a scene, where nothing of a frame is half recorded
        if (!emuenv.gxm.immediate_contexts.empty()) {
            kernel.snapshot_boundary_parked = 0;
            kernel.snapshot_boundary_armed = true;
            if (!wait_for(std::chrono::milliseconds(1500), [&] { return kernel.snapshot_boundary_parked.load() > 0; }))
                LOG_INFO("Save state: no scene ended in time, saving between scenes");
        }
        // 2. The frames already handed over are shown. The vblanks still run here: a game's display
        // callback often waits for one, and stopping them now kept its frame from ever being shown.
        wait_for(std::chrono::milliseconds(1000), [&] { return modules_snapshot::gxm_display_idle(emuenv); });

        // 3. Every thread stops where it can be saved
        kernel.set_snapshot_hold(true, false);
        if (!wait_for(std::chrono::milliseconds(3000), [&] { return kernel.snapshot_ready(why); })) {
            LOG_INFO("Save state: try {}: {}", attempt, why);
            continue;
        }

        kernel.snapshot_boundary_armed = false;

        // 4. The GPU finishes what it was given. If presentation is suspended, let
        // the game go again instead of leaving it waiting on an unreachable command.
        if (!renderer::finish_for_snapshot(*emuenv.renderer)) {
            LOG_WARN("Save state: the renderer did not finish its queued work");
            return fail("The renderer was busy right now. Try saving again in a moment.");
        }

        // 5. Nothing moves while the state is written: no vblank either, so no wait ends meanwhile
        kernel.snapshot_active = true;
        kernel.set_snapshot_hold(true, true);
        if (!wait_for(std::chrono::milliseconds(1000), [&] { return kernel.snapshot_ready(why); })) {
            LOG_INFO("Save state: try {}: {}", attempt, why);
            continue;
        }
        if (!modules_snapshot::gxm_ready(emuenv, why) || !modules_snapshot::modules_ready(emuenv, why)) {
            LOG_INFO("Save state: try {}: can't save now: {}", attempt, why);
            // Only what passes on its own is worth another try
            if (!transient_refusal(why))
                break;
            continue;
        }
        captured = true;
    }
    if (!captured) {
        LOG_WARN("Save state: can't save now: {}", why);
        if (why.empty() || transient_refusal(why))
            return fail("The game is busy right now. Try again in a moment.");
        return fail(fmt::format("Can't save right now: {}.", why));
    }
    const auto wakes = kernel.snapshot_wakes();
    const auto frozen_at = Clock::now();

    // Surfaces the GPU kept to itself are written back, so the memory holds them
    mem_snapshot::release_read_protections(mem);
    write_back_shown_frame(emuenv);

    // What isn't the memory's contents: layout, kernel, GXM, modules
    const mem_snapshot::Layout layout = mem_snapshot::capture_layout(mem);
    state::Writer meta;
    meta.i32(emuenv.main_thread_id);
    mem_snapshot::write_layout(meta, layout);
    kernel.save_snapshot(meta, mem);
    // In the order restore() reads them: kernel, modules, GXM
    modules_snapshot::modules_save(emuenv, meta);
    modules_snapshot::gxm_save(emuenv, meta);
    if (meta.data.size() > MAX_METADATA_SIZE)
        return fail("The saved device state is too large.");

    // The file, written next to its final place, then moved there in one step
    std::error_code directory_error;
    if (!path.parent_path().empty())
        fs::create_directories(path.parent_path(), directory_error);
    if (directory_error)
        return fail("The save state folder couldn't be opened.");
    const fs::path temp_path = fs::path(path).concat(".tmp");
    {
        File file;
        file.f = std::fopen(fs_utils::path_to_utf8(temp_path).c_str(), "wb");
        if (!file.f)
            return fail("The state file couldn't be created.");
        Header header;
        header.title_id = emuenv.io.title_id;
        header.title = emuenv.current_app_title;
        header.app_version = emuenv.app_info.app_version;
        header.self_path = emuenv.self_path;
        header.build = build;
        header.saved_at = static_cast<uint64_t>(std::time(nullptr));
        bool written = write_header(file, header) && write_chunk(file, CHUNK_META, meta.data.data(), meta.data.size());

        // The game is held while this runs, so it is as short as it can be: the pieces are compressed
        // on worker threads (a few at a time) while the next one is copied out, and written in order
        std::vector<uint8_t> piece;
        piece.reserve(MEMORY_PIECE);
        std::deque<std::future<Packed>> compressing;
        const auto write_finished = [&](size_t keep) {
            while (compressing.size() > keep) {
                const Packed packed = compressing.front().get();
                compressing.pop_front();
                if (written)
                    written = write_packed(file, CHUNK_MEMORY, packed);
            }
        };
        const auto hand_over = [&] {
            compressing.push_back(std::async(std::launch::async, pack_memory_piece, std::move(piece)));
            piece = std::vector<uint8_t>();
            piece.reserve(MEMORY_PIECE);
            write_finished(3);
        };
        for (const auto &range : content_ranges(mem, layout)) {
            Address address = range.first_page * mem_snapshot::PAGE_SIZE;
            uint64_t left = uint64_t(range.page_count) * mem_snapshot::PAGE_SIZE;
            while (left > 0 && written) {
                const uint32_t take = static_cast<uint32_t>(std::min<uint64_t>(left, MEMORY_PIECE - piece.size()));
                const size_t at = piece.size();
                piece.resize(at + take);
                mem_snapshot::read_range(mem, address, take, piece.data() + at);
                address += take;
                left -= take;
                if (piece.size() == MEMORY_PIECE)
                    hand_over();
            }
        }
        if (written && !piece.empty())
            hand_over();
        write_finished(0);
        written = written && write_chunk(file, CHUNK_END, nullptr, 0);
        const int close_result = std::fclose(file.f);
        file.f = nullptr;
        if (!written || close_result != 0) {
            std::error_code ec;
            fs::remove(temp_path, ec);
            return fail("The state couldn't be written. Is the storage full?");
        }
    }

    // A thread woken while the state was written would come back in a different place
    if (kernel.snapshot_wakes() != wakes) {
        std::error_code ec;
        fs::remove(temp_path, ec);
        LOG_WARN("Save state: a thread was woken during the capture");
        return fail("The game was busy right now. Try again in a moment.");
    }

    release.resume();
    const auto frozen_ms = std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - frozen_at).count();
    std::error_code ec;
    fs::rename(temp_path, path, ec);
    if (ec) {
        fs::remove(temp_path, ec);
        return fail("The state couldn't be put in its slot.");
    }
    write_thumbnail(fs::path(path).concat(".png"), std::move(frame), frame_w, frame_h);

    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - started).count();
    LOG_INFO("Save state: saved {} ({} allocations) in {} ms, frozen for {} ms", fs_utils::path_to_utf8(path), layout.allocations.size(), ms, frozen_ms);
    return { true, {} };
}

std::optional<Info> read_info(const fs::path &path, std::string &error) {
    File file;
    file.f = std::fopen(fs_utils::path_to_utf8(path).c_str(), "rb");
    if (!file.f) {
        error = "the state file can't be opened";
        return std::nullopt;
    }
    Header header;
    if (!read_header(file, header, error) || !verify_footer(file, error))
        return std::nullopt;
    Info info;
    info.title_id = header.title_id;
    info.title = header.title;
    info.app_version = header.app_version;
    info.build = header.build;
    info.saved_at = header.saved_at;
    std::error_code ec;
    info.file_size = fs::file_size(path, ec);
    if (ec) {
        error = "the state file can't be opened";
        return std::nullopt;
    }
    return info;
}

Result restore(EmuEnvState &emuenv, const fs::path &path) {
    KernelState &kernel = emuenv.kernel;
    MemState &mem = emuenv.mem;
    const auto started = Clock::now();

    File file;
    file.f = std::fopen(fs_utils::path_to_utf8(path).c_str(), "rb");
    if (!file.f)
        return fail("The state file can't be opened.");
    Header header;
    std::string error;
    if (!read_header(file, header, error) || !verify_footer(file, error))
        return fail(error);
    if (header.title_id != emuenv.io.title_id)
        return fail("This state belongs to another game.");
    if (header.app_version != emuenv.app_info.app_version)
        return fail(fmt::format("This state was made with version {} of the game, this is {}.", header.app_version, emuenv.app_info.app_version));
    if (header.self_path != emuenv.self_path)
        return fail("This state was made in another part of the game.");

    uint32_t kind = 0;
    std::vector<uint8_t> meta;
    if (!read_chunk(file, kind, meta, error) || kind != CHUNK_META)
        return fail(error.empty() ? "the state file is damaged" : error);
    state::Reader in(meta);
    const SceUID main_thread_id = in.i32();
    mem_snapshot::Layout layout;
    if (!mem_snapshot::read_layout(in, layout))
        return fail("The state file is damaged.");

    kernel.snapshot_active = true;

    // The memory
    if (!mem_snapshot::apply_layout(mem, layout, error)) {
        LOG_ERROR("Save state: {}", error);
        return fail("The state doesn't fit this game's memory.");
    }
    const auto ranges = content_ranges(mem, layout);
    size_t range_index = 0;
    uint64_t range_offset = 0;
    std::vector<uint8_t> piece;
    while (true) {
        if (!read_chunk(file, kind, piece, error))
            return fail(error);
        if (kind == CHUNK_END)
            break;
        if (kind != CHUNK_MEMORY)
            return fail("The state file is damaged.");
        size_t used = 0;
        while (used < piece.size()) {
            if (range_index >= ranges.size())
                return fail("The state file is damaged.");
            const auto &range = ranges[range_index];
            const uint64_t range_size = uint64_t(range.page_count) * mem_snapshot::PAGE_SIZE;
            const uint32_t take = static_cast<uint32_t>(std::min<uint64_t>(range_size - range_offset, piece.size() - used));
            mem_snapshot::write_range(mem, static_cast<Address>(range.first_page * mem_snapshot::PAGE_SIZE + range_offset), take, piece.data() + used);
            used += take;
            range_offset += take;
            if (range_offset == range_size) {
                range_index++;
                range_offset = 0;
            }
        }
    }
    if (range_index != ranges.size())
        return fail("The state file is cut short.");

    // The kernel (threads stay held), the modules, then GXM's host objects
    // The modules (netctl's ad hoc thread) start their host threads on the game's main thread
    emuenv.main_thread_id = main_thread_id;
    if (!kernel.load_snapshot(in, mem)) {
        LOG_ERROR("Save state: kernel: {}", in.error());
        return fail("The state couldn't be loaded (kernel).");
    }
    if (!modules_snapshot::modules_load(emuenv, in)) {
        LOG_ERROR("Save state: modules: {}", in.error());
        return fail("The state couldn't be loaded (modules).");
    }
    if (!modules_snapshot::gxm_load(emuenv, in) || !in.at_end()) {
        LOG_ERROR("Save state: GXM: {}", in.error());
        return fail("The state couldn't be loaded (graphics).");
    }
    emuenv.main_thread_id = main_thread_id;

    {
        const std::lock_guard lock(emuenv.display.display_info_mutex);
        if (emuenv.display.next_rendered_frame.base) {
            // This is the saved picture. Wait for a live frame before starting interpolation.
            emuenv.display.frame_ready_at = {};
            emuenv.renderer->should_display = true;
        }
    }
    emuenv.renderer->command_buffer_queue.wake();
    start_sync_thread(emuenv);
    kernel.set_snapshot_hold(false, false);
    kernel.snapshot_active = false;

    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - started).count();
    LOG_INFO("Save state: restored {} in {} ms", fs_utils::path_to_utf8(path), ms);
    return { true, {} };
}

} // namespace savestate
