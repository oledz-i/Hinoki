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

// Save states of PS Vita games.
//
// Saving holds every guest thread where it stands still (before its guest code, or blocked in a kernel
// call it makes again when restored), at the end of a scene, and writes the guest memory, the kernel
// and the modules' host state. Restoring never touches a running game: the game is launched again
// and, once its modules are loaded, the state takes the place of its start.
//
// Builds on the experimental quick states of Vita3K Enhanced (Unofficial) by mohawku-bit (GPL-2.0):
// its inventory of the HLE objects that live in guest memory, and its idea of stopping at a frame
// boundary. The section format follows PPSSPP's save states.

#include <util/fs.h>

#include <cstdint>
#include <functional>
#include <optional>
#include <string>

struct EmuEnvState;

namespace savestate {

struct Result {
    bool ok = false;
    // For the player: why it failed, in plain words (empty when it worked)
    std::string error;
};

struct Info {
    std::string title_id;
    std::string title;
    std::string app_version;
    std::string build;
    // Seconds since 1970
    uint64_t saved_at = 0;
    uint64_t file_size = 0;
};

// Takes a state of the running game into path, with a thumbnail of the screen next to it (path +
// ".png"). The game stands still while it saves (about a second). Call from a host thread of its own.
Result save(EmuEnvState &emuenv, const fs::path &path, const std::string &build);

// The header of a state file
std::optional<Info> read_info(const fs::path &path, std::string &error);

// During a launch of the same game, after its modules were loaded and the render thread started,
// instead of starting the game: puts the state back and lets its threads run.
Result restore(EmuEnvState &emuenv, const fs::path &path);

// Whether a save is in progress (the game menu waits for it)
bool busy();

// Whether the session wants the game paused right now (the player's pause, the game menu). A save
// lets the game run for a moment and then puts that back; the session can change meanwhile (the
// quick menu closes while it saves), so the answer is asked for at the end. Without one, the pause
// state from the save's start comes back
void set_pause_query(std::function<bool()> query);

} // namespace savestate
