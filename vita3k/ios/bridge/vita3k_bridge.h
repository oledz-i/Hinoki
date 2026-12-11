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

// Plain C interface between the SwiftUI frontend and the Vita3K core.
// It plays the same role as the JNI functions in vita3k/android/jni/ do for the Android UI.
// Strings returned as char * are heap-allocated: release them with v3k_free_string.

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---- Status ----
const char *v3k_version(void);
// True once the JIT arena is prepared and passed its self-test
bool v3k_is_jit_enabled(void);
// Why JIT is or isn't available, for the UI (free with v3k_free_string)
char *v3k_jit_status_text(void);
// True while JIT is being checked or set up
bool v3k_jit_preparing(void);
// True when a JIT script is attached and v3k_jit_request can set up JIT (iOS 26)
bool v3k_jit_can_request(void);
// iOS 26: JIT was granted but the debugger left before Hinoki was ready (it has to attach again)
bool v3k_jit_needs_reattach(void);
// The JIT app attached without a script that answers Hinoki's requests
bool v3k_jit_request_unanswered(void);
// JIT regions prepared so far, and how many are wanted
int v3k_jit_progress(void);
int v3k_jit_target(void);
// Asks the JIT script for executable memory; the app pauses while the debugger works
void v3k_jit_request(void);
// Logs the JIT state (iOS version, debugger, pool) with a reason, for diagnosing attach problems
void v3k_log_jit_state(const char *why);
const char *v3k_storage_path(void);
// Folder that holds ux0, vs0, pd0 ... (free with v3k_free_string)
char *v3k_pref_path(void);
// Decodes a Vita .at9 file (home music) into a WAV file. Blocking: call off the main thread.
bool v3k_decode_at9(const char *input_path, const char *output_path);

// Bit 0: preinstalled package, bit 1: main firmware, bit 2: font package
int v3k_firmware_state(void);

// ---- Library ----
// JSON array: [{"titleId","title","version","category","iconPath","path","lastPlayed","playTime","customConfig"}]
char *v3k_apps_json(void);
void v3k_refresh_apps(void);
bool v3k_delete_app(const char *title_id);
// Every game's trophies: [{"id","title","titleId","icon","total","unlocked","platinum","gold","silver","bronze",
// "trophies":[{"id","name","detail","grade" (1 platinum .. 4 bronze),"hidden","earned","time" (Unix),"icon"}]}].
// Free with v3k_free_string
char *v3k_trophies_json(void);
// A touch on the game's own front touchscreen: x and y are 0...1 across the game picture (Vita screen),
// wherever the picture sits on the phone. phase: 0 down, 1 moved, 2 up, 3 cancelled (macro buttons)
void v3k_touch_inject_game(int phase, unsigned long long finger, float x, float y);
// Packs an installed game's large files (LZFSE, in 64 KiB chunks: the game plays from them), or unpacks
// them (compress false). Each file is replaced only after it was read back and matched. progress gets
// bytes done / total. Returns 0 when done; *message says what happened (free with v3k_free_string).
// Slow: run off the main thread
int v3k_compress_game(const char *title_id, bool compress, void (*progress)(void *context, uint64_t done, uint64_t total), void *context,
    char **message);
// {"supported":bool,"compressedFiles":n,"storedBytes":n,"originalBytes":n}. Free with v3k_free_string
char *v3k_compress_state_json(const char *title_id);
void v3k_free_string(char *str);

// Deletes the save data of an installed app
bool v3k_delete_save_data(const char *title_id);

// ---- Storage location ----
// JSON: {"path","custom":bool,"freeBytes","totalBytes","note"}
char *v3k_storage_info_json(void);
// Moves the emulator to a picked folder (device or external drive), copying firmware there.
// Blocking: call off the main thread. *message gets a summary to free with v3k_free_string.
bool v3k_set_storage_folder(const char *folder, char **message);
bool v3k_use_internal_storage(char **message);

// ---- Installing ----
typedef void (*v3k_progress_fn)(void *context, float percent);

// What kind of thing a path is: 0 unknown, 1 firmware (.PUP), 2 archive (.vpk/.zip), 3 package (.pkg), 4 folder,
// 5 license (work.bin / .rif of 512 bytes, or a .zrif text file), 6 plugin (.suprx/.skprx). v3k_install
// installs any of them.
int v3k_install_kind(const char *path);

// Adds a game's license from its zRIF key (ux0/license/<title ID>/<content ID>.rif), so its .pkg or a
// dump without its work.bin installs afterwards. *message gets a summary to free with v3k_free_string.
bool v3k_install_zrif(const char *zrif, char **message);

// Installs firmware, a .vpk/.zip, a .pkg (zrif may be NULL or empty when a license is already present),
// or a folder (a game folder, or a folder holding any of the above). Blocking: call it off the main thread.
// On return *message (if not NULL) holds a human-readable summary to free with v3k_free_string.
bool v3k_install(const char *path, const char *zrif, v3k_progress_fn progress, void *context, char **message);

// ---- Plugins (taiHEN, ux0:tai/config.txt) ----
// {"plugins":[{"path","file","section","exists","builtIn"}],"shaderCompiler":bool}. Sections: KERNEL, ALL
// (every game) or a title ID. Free with v3k_free_string.
char *v3k_plugins_json(void);
// Copies a .suprx/.skprx into ux0:tai and lists it (section NULL: kernel plugins under KERNEL, others
// under ALL). libshacccg.suprx goes to ur0:data instead. *message gets a summary to free.
bool v3k_add_plugin(const char *path, const char *section, char **message);
bool v3k_move_plugin(const char *path, const char *from_section, const char *to_section);
// Takes a plugin out of a section; delete_file also removes the file when no other section uses it
bool v3k_remove_plugin(const char *path, const char *section, bool delete_file);
bool v3k_remove_shader_compiler(void);

// What a .pkg is, without installing it: JSON {"kind": "game"|"update"|"dlc"|"theme"|"unknown",
// "titleId","title","contentId","zrif" (a license already on the device, or ""), "gameInstalled"}
char *v3k_pkg_info_json(const char *path);

// Reads the zRIF stored next to a package (GAME.pkg -> GAME.zrif), or NULL
char *v3k_zrif_next_to(const char *pkg_path);

// ---- Settings ----
// JSON object with the values used by the settings screen
char *v3k_settings_json(void);
// Keys: "resolution-multiplier" (float), "anisotropic-filtering" (int), "audio-volume" (int),
// "screen-filter" (string), and booleans "v-sync", "cpu-opt", "ngs-enable", "high-accuracy",
// "stretch-display", "performance-overlay", "texture-cache", "turbo-mode", "pstv-mode"
bool v3k_set_setting_number(const char *key, double value);
bool v3k_set_setting_bool(const char *key, bool value);
bool v3k_set_setting_string(const char *key, const char *value);

// Ad hoc over the internet: settings keys "adhoc-relay" (bool), "adhoc-relay-server",
// "adhoc-relay-room", "adhoc-relay-key" (strings). Status is a line like
// "connected to host:27360, room ..., virtual IP 10.77.0.2, 1 other player(s), ping 210 ms" or "off".
char *v3k_adhoc_relay_status(void);

// ---- Controller mapping ----
// The core reads each Vita button from one physical (SDL gamepad) button. Slots and values are
// SDL_GamepadButton numbers: slot = the button's default position, value = physical button used.
// JSON array of 15 numbers.
char *v3k_controller_binds_json(void);
bool v3k_set_controller_bind(int slot, int physical_button);
void v3k_reset_controller_binds(void);

// "Fast CPU": floating-point shortcuts in the recompiler, for games started afterwards
void v3k_set_fast_cpu(bool enabled);
// Frame generation (an in-between frame for games at about 30 FPS): on or off for the game being
// played, from the next frame
void v3k_set_frame_generation(bool enabled);
bool v3k_frame_generation_enabled(void);
void v3k_set_metal_hud_mode(unsigned mode);
void v3k_set_metal_frame_generation_target(unsigned hz);
// Continuous frame generation: an in-between frame for every game frame, even when the phone is hot
void v3k_set_frame_generation_continuous(bool continuous);
bool v3k_frame_generation_continuous(void);
// In-between frames shown since Hinoki started
uint64_t v3k_frame_generation_count(void);
uint64_t v3k_presented_frame_count(void);
uint64_t v3k_skipped_frame_count(void);
uint64_t v3k_presentation_wait_ns(void);

// ---- Performance overlay ----
// JSON {"fps","avgFps","minFps","maxFps","frameMs","cpu","memoryUsed","memoryAvailable","resolutionScale",
// "width","height","shadersCompiled"}. cpu is the app's CPU use (100 = one core).
char *v3k_perf_json(void);
uint64_t v3k_uneven_frame_count(void);
uint64_t v3k_take_longest_frame_gap_us(void);
char *v3k_perf_device_json(void);
void v3k_set_input_overlay(bool enabled);
uint64_t v3k_input_overlay_pad(void);
uint32_t v3k_input_overlay_touch(void);

// ---- Misc ----
// Writes a line from the Swift UI to vita3k.log
void v3k_log_ui(const char *message);
// Path of vita3k.log, for sharing
const char *v3k_log_path(void);

// ---- Launching ----
// Asks the app loop to close the library and boot this title
void v3k_request_launch(const char *title_id);
// Title ID from a vita3k://launch/<ID> link or a Home Screen quick action, or NULL (free the string).
// A "V3KLaunchRequest" notification is posted when one arrives.
char *v3k_take_launch_request(void);
// Path of a file opened with "Open in Vita3K", or NULL (free the string). Same notification.
char *v3k_take_import_request(void);

// ---- In-game extras (ios/game_extras.cpp), carried out on the next frame ----
// Saves the current frame to Photos and to <Vita3K folder>/screenshots
void v3k_request_screenshot(void);
// Touches on the game go to the rear touchpad instead of the front screen
void v3k_set_rear_touch(bool rear);
bool v3k_rear_touch(void);
// Where a controller's touchpad goes: -1 the same touchpad as the screen, 0 front, 1 rear
void v3k_set_touchpad_port(int port);
// Buttons that repeat by themselves while held (turbo), SCE_CTRL_* bits; 0 for none
void v3k_set_turbo_buttons(uint32_t mask);
// Sticky buttons: a press holds the button, the next lets it go (SCE_CTRL_* bits; 0 for none)
void v3k_set_sticky_buttons(uint32_t mask);
// Captures the game's picture for the screen translator (answers through v3k_translate_frame_ready)
void v3k_request_translate_capture(void);
// Game speed in percent: below 100 slow motion, above fast forward (games paced by the vblank)
void v3k_set_game_speed(int percent);
// A game's own controller button binds (15 values like the global ones), or NULL for the global binds
void v3k_set_game_controller_binds(const short *binds);
int v3k_game_speed(void);
// The running game uses PlayStation TV mode (Settings or the game's own settings): the touch controls
// add L2, R2, L3 and R3, which only a PS TV controller has
bool v3k_pstv_mode(void);
// The library shows with no music playing: the audio session is handed back to iOS (no-op while a
// game runs)
void v3k_audio_session_idle(void);
// Portrait mode: pixels from the top of the screen to the game picture (negative: centred)
void v3k_set_portrait_top(float pixels);

// ---- Crash reports ----
// JSON {"report","log"} describing how the previous session ended, or NULL if it ended normally.
// Returned once per launch.
char *v3k_take_crash_report(void);

// ---- Updates and DLC of an installed game ----
// JSON {"update": installed update version or "", "updateBytes", "dlc": number of DLC, "dlcBytes"}
char *v3k_game_content_json(const char *title_id);
bool v3k_delete_game_content(const char *title_id, bool update);

// ---- Shader cache ----
double v3k_shader_cache_bytes(const char *title_id);
bool v3k_delete_shader_cache(const char *title_id);

// ---- Clear cache ----
// Only things Hinoki can make again, and leftovers of interrupted work: never games, updates, DLC,
// saves, save backups, licenses, keys, settings, mods, patches or texture packs.
// Both return bytes (found, or freed), or -1 while an install or compression is running.
double v3k_cache_bytes(void);
double v3k_clear_cache(void);

// ---- Per-game settings (override the global settings for one game) ----
// JSON {"custom":bool, "resolutionMultiplier", "anisotropicFiltering", "screenFilter", "memoryMapping",
// "highAccuracy", "textureCache", "cpuOpt", "vSync", "fpsHack", "disableSurfaceSync", "stretchDisplay",
// "asyncShaders", "shaderCache"}
char *v3k_game_settings_json(const char *title_id);
// Keys: "resolution-multiplier", "anisotropic-filtering", "screen-filter", and booleans ("true"/"false")
// "memory-mapping", "high-accuracy", "texture-cache", "cpu-opt", "v-sync", "fps-hack",
// "disable-surface-sync", "stretch-display", "async-shaders", "shader-cache"
bool v3k_set_game_setting(const char *title_id, const char *key, const char *value);
// Whether the game runs with GPU memory mapping (its own setting, else the global one)
bool v3k_game_uses_async_shaders(const char *title_id);
bool v3k_game_uses_memory_mapping(const char *title_id);
// High accuracy (shader interlock where the GPU has it) for this game, after its fixes and settings
bool v3k_game_uses_high_accuracy(const char *title_id);
// Like v3k_set_game_setting, for a change Hinoki makes by itself: a game that has no settings of its
// own runs with its fix line, so that line is saved first (only this one setting differs from it)
bool v3k_set_game_setting_over_fix(const char *title_id, const char *key, const char *value);
// A message for the library about how the last game session ended (NULL if none; free the string)
char *v3k_take_session_message(void);
void v3k_set_session_message(const char *message);
bool v3k_reset_game_settings(const char *title_id);

// ---- Save data backups ----
// Zips the save into Documents/Save Backups and returns the zip path (free it), or NULL
char *v3k_export_save_data(const char *title_id, char **message);
// Replaces the save with one from a zip or a folder: a save exported decrypted from a modded Vita
// (VitaShell, Vita Save Manager, Apollo) or another Vita3K, in any of the usual layouts (the save's
// files, its PCSE00120/ folder, savedata/, a whole ux0/). The current save is copied to
// Documents/Save Backups first; encrypted saves and other games' saves are refused with a reason.
bool v3k_import_save_data(const char *title_id, const char *path, char **message);
// Where a game keeps its save (ux0/user/00/savedata/<save ID>; it may not exist yet), or NULL for a
// game without save data. Free with v3k_free_string
char *v3k_save_folder(const char *title_id);
// Unpacks a zip into destination (made if missing); *message gets the problem, if any. Free with
// v3k_free_string
bool v3k_unzip(const char *zip_path, const char *destination, char **message);
// A .zip holding the save of an installed game (not a game): + and the Import folder import it as that
// game's save
bool v3k_install_is_save(const char *path);
bool v3k_import_save_data_auto(const char *path, char **message);

// ---- Game patches and cheats (github.com/Vita3K/vita3k-patches) ----
// Downloads the patch list and the cheat files in one go. Blocking: run off the main thread.
bool v3k_download_patches(char **message);
bool v3k_patches_downloaded(void);
// JSON array [{"key","name","author","note","version","appVersion","enabled","versionMatches"}] for one game
char *v3k_patches_json(const char *title_id);
// Every patch, grouped by game: [{"title","titleIds":[],"installedTitleId","installedVersion","patches":[...]}]
char *v3k_all_patches_json(void);
bool v3k_set_patch_enabled(const char *key, bool enabled);

bool v3k_cheats_downloaded(void);
// JSON array [{"key","name","author","file","gameVersion","supported","enabled","versionMatches"}]
char *v3k_cheats_json(const char *title_id);
bool v3k_set_cheat_enabled(const char *title_id, const char *key, bool enabled);
// Folder for the user's own .psv cheat files (free the string)
char *v3k_cheats_folder(void);

// ---- Mods (files in ux0/rePatch/<title ID>/ replace the game's files, like rePatch on a Vita) ----
// JSON {"path","files","bytes","enabled"}
char *v3k_mod_info_json(const char *title_id);
bool v3k_import_mod(const char *title_id, const char *zip_path, char **message);
// How many of the installed mod's files replace files of the game (-1: no mods); 0 means the mod changes nothing
int v3k_mod_matching_files(const char *title_id);
// A VitaCheat .psv or a Vita3K patch .txt for one game (named so its title ID leads)
bool v3k_import_cheat_file(const char *title_id, const char *path, char **message);
bool v3k_import_patch_file(const char *title_id, const char *path, char **message);
bool v3k_set_mods_enabled(const char *title_id, bool enabled);
bool v3k_delete_mods(const char *title_id);
bool v3k_rollback_mods(const char *title_id);
bool v3k_exchange_mod_folders(const char *first, const char *second);

// ---- Compatibility list (Vita3K/compatibility), game fixes list, problem reports ----
// Blocking downloads: call off the main thread
bool v3k_update_compat_db(void);
bool v3k_update_game_fixes(void);
// JSON {"note","settings"} of this game's entry in the game fixes list, or NULL (free the string)
char *v3k_game_fix_json(const char *title_id);
// A on/off setting from the game fixes list: 1 on, 0 off, -1 not set (fast-cpu is read this way)
int v3k_game_fix_flag(const char *title_id, const char *key);
// Writes the game's recommended settings into its own settings (for games that already have some)
bool v3k_apply_game_fix(const char *title_id);
bool v3k_has_game_fix_backup(const char *title_id);
bool v3k_restore_game_fix_backup(const char *title_id);
// Zips the logs, the last crash report, device info and settings for sharing; returns its path
char *v3k_make_problem_report(char **message);

// ---- Save states (PS Vita) ----
// Folder of a game's states: Documents/savestates/<title ID>/ (free the string)
char *v3k_savestate_folder(const char *title_id);
// Saves the running game into path (and path.png). Blocks about a second: call off the main thread.
// On failure, message says why in plain words (free it).
bool v3k_savestate_save(const char *path, const char *build, char **message);
// A save is in progress
bool v3k_savestate_busy(void);
// JSON {"titleId","title","appVersion","build","savedAt","size"} or {"error"} (free the string)
char *v3k_savestate_info_json(const char *path);
// The next launch of the game restores this state
void v3k_savestate_restore_on_launch(const char *path);
// While playing: closes the game and starts it again from this state
void v3k_savestate_load_now(const char *title_id, const char *path);

#ifdef __cplusplus
}
#endif
