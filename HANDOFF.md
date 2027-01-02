# Hinoki: handoff notes

Everything the previous assistant knew about this project, for whoever picks it up next.
Current as of **8 Dec 2026** (`main` at `10614a994`, the AltStore source update for 2.0.1; CI green).
Last published release: **v2.0.1** (7 Dec 2026, build 448). Before it: v2.0.0 (5 Dec 2026, build 407, commit `8119038`).

This replaces the 4 Dec handoffs (`HANDOFF.md` at `7786e5be3` and the "Hinoki 2.0 preview handoff" PDF at `027934f`).
Part A covers everything done since then, in detail. Part B is the older reference, carried over and still valid
unless Part A says otherwise.

Read sections 0 to 2 before doing anything. Section 3 onward is reference.

---

# Part A: since the 027934f preview handoff (4 Dec evening → 8 Dec)

## 0. Where things stand right now

- **Released:** 2.0.0 (5 Dec) and 2.0.1 (7 Dec), both with the owner's explicit OK. `main` = what 2.0.1 shipped
  plus the workflow's AltStore source commit. Nothing unreleased is waiting on `main`.
- **AltStore source** (`dist/altstore/source.json`): 2.0.1 is listed first with `minOSVersion` **15.0**; 2.0.0 and
  1.7.1 stay at 16.0, 1.7.0 and older at 17.4. `.ci/altstore-source.py` now writes 15.0 for every new release.
- **Branches:** `main` is linear. The Codex preview branch (`codex/hinoki-2-preview-stability`), `metal-3ds`, `ios16`
  and `plus-ngs` are all contained in `main`. `ui-previews` has 1 commit not in `main` (old, ignore unless asked).
  **`docs-2.0` was never merged**: 4 commits (README: Neroli credit, save states and Vita3K Enhanced credit; FAQ:
  frame generation and screen filters) are still only there. **The owner said not to touch `docs-2.0`.** Ask before
  doing anything with it; the README/FAQ on `main` don't describe 2.0 features yet.
- **Unconfirmed on a device** (CI-green only; nobody has reported back yet):
  - the Rayman Legends game-fixes line (High accuracy on) and the Spider-Man GPU recovery rung (§2.11);
  - the StikJIT-guide JIT changes (TXM detection, `universal.js`) and the "JIT keeps coming" retry logic (§2.10, §2.6);
  - 3DS online play, 3DS TV mode, 3DS rewind, DualSense extras, settings sync (§2.9);
  - iOS 15 support as a whole (nobody on iOS 15 has reported yet);
  - custom PS Vita themes, theme library, Recomp store installs;
  - the present-fence fix for the mid-game Core Animation crash and the save-state input fixes (both §2.4).
- **The Spider-Man and Rayman logs/screenshots came from another user**, not the owner. Don't assume the owner's
  iPhone 16 shows those bugs.
- **What to watch first:** reports from iOS 15 users, from devices with TXM (iOS 26 on A15+/M2+: StikDebug's
  `universal.js` path), and any 3DS online room report (Azahar/Citra rooms).

## 1. Owner and rules (fixed, do not break)

Everything in Part B §1 still holds. Added or sharpened since 4 Dec:

- **Don't address the owner by name** (older notes used a wrong name; just say "the owner"/"you").
- **"If I said fix, you fix":** when the owner reports a bug and says fix it, act; don't come back with a
  question or a diagnostics-only change. But **no reckless guess fixes**: if the evidence doesn't support a change,
  say what's unknown and what log would settle it.
- **Keep CI waits short** (a 90–100 s poll, then report what's still running; don't sit on long builds).
- **Nothing ships without the owner's explicit OK.** That includes the release dispatch and the AltStore
  `minOSVersion` (it was moved 16.0 → 15.0 only at the 2.0.1 release).
- **No game names in release notes or promo material.** (Commit messages and code comments may name games.)
- **Every new user-facing string: all 7 languages** (de, es, fr, it, ja, pt-BR, zh-Hans; en is the key) in
  `vita3k/ios/localization/<lang>.lproj/Localizable.strings`.
- **Shared shader cache must stay legal** (the owner's words: "that can get fuzzy quick"). Nothing that ships
  or downloads compiled game shaders/game data was built; don't build it without a clear legal design he approves.
- **3DS has no RetroAchievements** (owner decision). Don't propose it again.
- **Decided against / on hold** (owner): controller skins (built then **removed entirely**, treat as never
  existing); online StreetPass and online ad hoc relay (he won't pay for a VPS); dynamic resolution (risk, later,
  its own update); Wii U (not now, maybe later). Nintendo DS and Switch remain out.
- **The owner sees a Vita3K iOS port by a Vita3K mod as competition** and wants Hinoki ahead of it: feature ideas
  are welcome when he asks for them; build only what he green-lights.
- **Commit attribution:** end every commit message with the lines your own session gives you (this session used
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` and a `Claude-Session:` URL).

### Releasing (only after the owner's OK)

```sh
gh workflow run ios.yml -R oledz-i/Hinoki --ref main -f release=2.0.2 -f notes="$(cat notes.md)"
```

- Write the notes in the 2.0.1 style: a one-line summary, then `## New`, `## JIT`, `## Stability` (or similar)
  bullets, **no game names**. The workflow appends the Install section and "Build N, commit X" itself.
- The run builds `Hinoki-<version>.ipa`, makes the GitHub release, and commits the AltStore source entry to `main`
  (`.ci/altstore-source.py`). Then `git pull` before your next commit.
- Check it with the REST API (`gh release view` uses GraphQL, which this environment refuses):
  `gh api repos/oledz-i/Hinoki/releases/tags/v2.0.2 -q '.tag_name, .draft, (.assets[]|.name, .size)'`.
- Never cancel a release run part-way. The in-app What's new shows highlights per **major.minor**
  (`WhatsNew.swift`, key "2.0"), so a 2.0.x release shows 2.0's; a 2.1 needs a new entry (translated).

## 2. Everything done since 027934f, in order

Dates are Eastern time. "(CI)" = built and passed CI only; "(device)" = the owner confirmed it on his phone.

### 2.1 Codex preview merged; hitches (4 Dec night)

- The Codex preview work (`5772f72` … `027934f`: Vita renderer state restore, offline save support, rotating
  checkpoints / Resume / Undo load, manual bookmarks, layout sharing, hitch reports, performance profiles, input
  overlay, scene benchmarks, 3DS mod rollback, Vita state export, reversible fix packs) is on `main` (linear,
  no merge commit).
- **`7ee26455b` Fewer hitches:**
  - `pipeline_cache.cpp`: an **urgent lane**. Pipelines the render thread is waiting for jump the compile backlog
    (workers drain the urgent queue first). Before, a burst of new shaders disabled the bounded wait, so the first
    things a new scene drew (text, a fade) appeared last. The wait also covers pipelines queued in an earlier draw
    (1 ms each), with a 10 ms per-frame budget.
  - Frame generation: new shader `shaders-builtin/vulkan/fg_diff.comp` counts changed texels between game frames.
    After two still pairs no in-between frame is made or upscaled (menus, text boxes, pauses cost half the screen
    GPU work). Continuous mode resumes as soon as anything moves.
  - Case-insensitive lookups list a read-only folder (`app0`, `addcont0`, `vs0`) once; a missing file used to
    rescan the whole game folder (~7 ms × ~400 optional files during loads).

### 2.2 Controller skins: built, then removed (4 Dec night)

`242b61d6c` added molded-shell skins (7 finishes), `dee1bd26d` fixed the 3DS portrait overlap, **`3422a8adf`
removed them entirely** at the owner's request (shell drawing, finishes, picker, key caps, the renderer's screen
aperture and its bridge call, strings, preview scenarios). Touch controls and the 3DS screen are back to the
pre-skin layouts. **Don't bring skins back.**

### 2.3 The 2.0 feature push (5 Dec morning)

All (CI) unless noted.

| Commit | What | Where |
|---|---|---|
| `6e702acdb` | 7 shape LiveArea themes (parallax, light ribbons, glass, neon grid, constellations, bokeh) with matching music; 4 music styles (FM bell, e-piano, marimba) | `AnimatedBackground`, `MenuMusic` |
| `6e702acdb` | **JIT doctor** (Settings › JIT): device, iOS, TXM, JIT on, debugger, JIT apps found, built-in JIT pairing file, Local Network, LocalDevVPN; one next step; copyable report | `ui/JITDoctor.swift` |
| `6e702acdb` | **Instant replay**: ReplayKit clip buffering, "Save clip" exports the last 30 s (off by default; no frames pass through Hinoki) | `ui/InstantReplay.swift` |
| `2394ca5e5` | DualSense/DS4 touchpad → Vita rear touchpad (later default changed back to the front, rear is an option: `2d752ab5b`); 3DS stereoscopic 3D (side by side, anaglyph, Cardboard VR, depth slider; right eye drawn only when on); HUD battery drain per hour and time left | `TouchControls.swift`, 3DS Metal renderer, `PerformanceHUD.swift` |
| `63de29267` | **Turbo buttons** (~12 Hz while held, touch and controllers); **Translate screen** (Vision OCR + Translation framework iOS 18; text only before); ReplayKit and Vision linked, Translation weak-linked | `ui/ScreenTranslator.swift` |
| `a25d80428` | 3DS: frame generation with Apple's low-latency frame interpolation (iOS 26; off / under 40 FPS / every game; adaptive size, pauses itself); MetalFX spatial upscaling; camera and microphone (from Neroli, GPLv3+; audio session records only while a game listens) | `n3ds/azahar/hinoki/frame_generator.{h,mm}`, `camera_ios.{h,mm}`, `mic_ios.mm` |
| `9b5af554e` | Vita game speed (½, 200%, 300%) (first version only changed vblank, see §2.6); 3DS slow motion; **sticky buttons**; turbo on 3DS (by position); per-game controller mapping; **Handoff**; Translate screen on 3DS; CI fails the run if the 3DS core fails to build | `TouchControls.swift`, `GameSettingsView.swift`, `.github/workflows/ios.yml` |
| `2d752ab5b` | **Travel mode** (Settings › System: every game on the Battery profile, instant replay paused; Low Power Mode turns it on); **Spotlight** (every game searchable, launches from there); last controller disconnect mid-game opens the game menu and pauses | `LibraryModel`, `TouchControls.swift` |
| `5aa1bc99b` | Pipeline cache save skipped under a memory floor (MoltenVK copies the whole cache to hand it over → `std::bad_alloc` with 564 MiB left on a 4 GB iPad). Floor tuned in `078996e51` to keep saving at the 550–700 MiB 4 GB devices play with. RAM helpers in LiveContainer's JIT mode: if the helper can't start because its program is unsigned, say so once with the fix (JIT-less mode / reinstall into LiveContainer) and log LiveContainer's error | `pipeline_cache.cpp`, RAM helpers |
| `f32f148be` | 3DS Metal: Neroli's speed options on by default (fast shader math and lighting, HSR, vertex reuse, texture pool, untracked buffers, quicker depth readback, hold frames while a shader builds) + **display sync** (frames in step with the screen, steady 30, frame limiter deadline snapped to the refresh grid via an `apply.py` patch). Settings: Display sync, Fast shader math. 3DS FG model loaded ahead in the background (first boot froze ~2 s). Vita FG: a slot whose frame couldn't be made shows the game's frame, still scenes keep every slot → 60 (59 worst). **Live translation** (captions over the running game, iOS 18) | 3DS Metal renderer, `apply.py`, `frame_generation.cpp`, `ScreenTranslator.swift` |
| `c422622c8` | 40 untranslated strings translated; Translate screen gives up after 3 s if a capture never arrives (it used to ignore every later tap); live translation waits for / hands over to Translate screen | |
| `078996e51`, `0b991821c` | **Sunflower Fields** and **Forest Glade** themes with their own music (Golden Hour, Forest Walk); flower rows drawn as a few combined shapes | `AnimatedBackground`, `MenuMusic` |
| `288ba8e9d`, `4abc8b44e` | UI preview: theme screenshots; a **promo mode** (made-up games, symbol icons) and hand-picked scenarios when run manually | `.github/workflows/ui-preview.yml`, preview app |
| `811903847` | What's new for 2.0 (in-app, translated); 2.0.0 in the report form | `WhatsNew.swift`, `GitHubReport.swift` |

**2.0.0 released 5 Dec 21:52 UTC** (`90eefe657` = the source entry; build 407, commit `8119038`).

### 2.4 Hotfixes after 2.0.0 (5 Dec evening)

- **`08d404082` 3DS crashes leave a trace.** SIGSEGV/SIGBUS had no handler until a Vita game set up its memory,
  and Dynarmic passes unknown faults to the default action, so a 3DS game touching bad memory died silently. The
  fatal-signal logger now owns them from launch (`mem.cpp` still takes over for Vita games; Dynarmic installs after
  it and chains). Log and `crash-report.txt` get PC, image and address. 3DS sessions write the same session marker
  as Vita (memory left and FPS every 5 s) so a 3DS game iOS kills is named on next launch; a status line every minute.
- **`31470e6bc` + `f35c3652a` SDL keyboard crash.** A Vita game that restarts itself (state load, own restart) gets a
  new SDL window. The old window's view controller outlived it and stayed subscribed to keyboard notifications →
  `updateKeyboard` on a freed `SDL_Window` (read at 0x1 in `objc_retain`). First fix removed *every* observer and
  dismissed what was presented → crash in Core Animation 9 s into a second boot. **Final:** only the controller's
  keyboard notifications are removed when a game window goes.
- **`5c4cfa6ff`** 3DS log: a line when a game stops. A log that ends without it = crash or iOS closed the app.
- **`827c60fc9` + `089e25cad` 3DS audio hang (0x8BADF00D).** RemoteIO sometimes asks the render callback for 0
  frames; Azahar's TimeStretcher divided by it → NaN ratio → SoundTouch looped forever on the audio thread; the next
  `AudioOutputUnitStop` (pause, menu, quit) blocked the main thread until iOS killed the app. The sink answers an
  empty request with silence; `apply.py` patch **2k2**: `Process()` returns at once for 0 frames and a non-finite
  ratio restarts at 1 (anchored after patch 2g's tempo limit, or the 3DS core fails to patch).
- **`cb0c29859`** Start screen clock and hint stay white over animated themes (Forest Glade's dark green was
  unreadable on the dark start screen).
- **`17bde6da7` Vita mods installed but changed nothing.** The installer only stripped `ux0/`, `rePatch/` and the
  title ID at the very start of each path, so a zip with its own top folder (`Overhaul/rePatch/<ID>/…`) or other
  capitalisation installed files the game never read (iOS is case-sensitive). Now each file goes to the game file
  that ends its path (longest match, case-insensitive), spelled as the game spells it; unknown files are added as
  before. The log lists destinations and, at launch, how many mod files replace game files. If none match, the
  install message says it won't change anything (translated).
- **`69d34f945` Game page installs.** Updates/DLC from the game page: the install queue showed its license prompt
  and results as alerts on the library, *under* the game page sheet → a DLC waited forever, an update finished
  silently. The game page now shows prompt, progress and result. Save data: a zip/folder without `sce_sys` is
  **merged** into the current save (replacing dropped the files games find slots by); a single save file can be
  picked as is. Cheats picker: a Vita3K patch `.txt` goes to patches. Mods: `.7z` pickable.
- **`a7cd81766` Game speed that works + sectioned quick menu.** Game speed now drives the game's own time: vblank,
  thread sleeps, the clock the game reads, and audio output (SDL stream frequency ratio) all follow one shared speed
  (`vita3k/util/include/util/game_speed.h`). Quick menu (Vita and 3DS): sections **Game / Speed & performance /
  Tools / Controls & screens**, PS Vita-style bubbles. Game speed (and Vita frame generation) open an in-menu chooser;
  a pick applies at once and the menu stays open; toggles (overlay, rear touchpad, hide controls) switch in place.
- **`eb686aa38` Mid-game Core Animation crash (drawable released twice).** Crash report: two CA threads (presented
  and composited callbacks) messaging the same freed `CAMetalDrawable` while MoltenVK's queue thread was in
  `-[CAMetalLayer nextDrawable]`. MoltenVK runs submits and presents on its own thread, but `vkAcquireNextImageKHR`
  runs on the caller's and always returns an image, even one whose present is still queued; acquiring releases its
  drawable at once, racing the queue thread. Frame generation's extra presents made it likely. **Fix:** every present
  is followed by an empty submit with a fence, and before acquiring, the renderer waits for the fence of the present
  one swapchain-length ago (the oldest an acquire can pick). Free in normal play. (`screen_renderer.cpp`.)
  `903009b89` later made present markers wait for their submits before being destroyed.
- **`7500f14e0` Save states: controls and saving after a load.** After loading, every save failed with "thread … is
  busy (status 8)" (SceFiosIO, LeaderboardThread) and on-screen controls died.
  - A restored thread re-makes its kernel call, but that path didn't record which call/level, so a restored thread
    waiting there never counted as settled. It now records the call like any other.
  - A new session clears input-drop flags with the pause reasons (loading from the menu ends the game while the menu
    holds it paused).
  - New touch controls start with no buttons counted as held (a press the old controls never saw end kept its button
    held).

### 2.5 6 Dec morning: memory, overlay, themes, Recomp store

- **`718e293fb`:**
  - **3DS system language** (Settings › 3DS › System language, and per game): JA, EN, FR, DE, IT, ES, ZH-Hans,
    ZH-Hant, KO, NL, PT, RU. With region auto, a language the game's region lacks becomes that region's own.
  - **RAM helpers under memory pressure:** within 640 MiB of iOS's limit, guest memory the boot left in the app's
    own memory moves to the helpers, 64 MiB at a time, where the game hasn't used it (checked under the guest
    allocator), starting up to 4 helpers whatever the setting. `903009b89`: memory can be lent from inside a part the
    game hasn't allocated, not only from its start; the watchdog scans each part 64 MiB at a time.
  - **Performance overlay redesign:** small glass pill, FPS first, the rest smaller and dimmer, icons not labels,
    thermal only when warm, colour only for warnings. `9a552a448`: frame time, CPU and battery on by default; game
    speed shown when ≠100%. `903009b89`: icons drawn once.
  - **Quit with MetalFX could take 10 s** (after a state load): a MetalFX command waited on the shared timeline for a
    value Vulkan would never signal. Teardown releases those waits first.
- **`215fa556a`:** touch controls replace a stale SDL pad when a game window appears (SDL restarted: game restarted,
  state loaded). Game fixes: Dead or Alive 5 Plus (US, JP) memory mapping off (stage/fighter spikes, same as P4G).
- **`f2b0a7ac4` / `f07d417cc` / `439cfb5b9` / `5e43f1962` / `a54a45571`: Custom PS Vita themes** (`ui/VitaCustomThemes.swift`).
  Themes from modded Vitas (zip/folder with `theme.xml`: Custom Themes Manager, Imago, ThemeBUILDER) install into
  `ux0/theme/<id>` (where the home screen finds official themes). Import theme; **Get themes** = a native browser of
  psvt.ovh's list pages (searchable, sortable grid, previews, one-tap install via `download.php` zip; the first web
  view version's downloads never arrived). Remove this theme. In Settings › Appearance and the home screen's Themes.
  Previews in a larger URL cache.
- **`e7dbcc7d7` Play-time behaviour back to 1.7.1** where 2.0 had changed it (players reported slow loading and lag):
  - GXM: the side fragment program state is only re-set on a restored save state; in play it stays as the game left it.
  - RAM helpers back the same guest ranges as 1.7.1 (more is lent near jetsam instead).
  - Texture cache: low memory headroom only drops textures no recent frame used; it no longer counted as "over the
    ceiling", which dropped and re-uploaded textures every frame needed.
- **Recomp store** (`ui/RecompStore.swift`, list `dist/recomp-store.json`, icons `dist/recomp-icons/`, importers
  `tools/recomp-store/import_vista.py` and `import_neovitadb.py`). A bubble next to Content Manager and Trophies, and
  in Settings. Editable without a build (the app downloads the JSON).
  - Kinds: iPhone builds of recomp/decomp projects (installed via SideStore/AltStore/LiveContainer or downloaded);
    **PS Vita ports** (Android `.so` loader ports, engine and decomp ports): Hinoki installs the `.vpk` from the
    project's GitHub release and copies what it needs from the player's own `.apk`/files into `ux0:data/…`; ports
    using the player's own PC game files (vitaQuake I–III, vitaRTCW, DevilutionX, vitaXash3D); ports with release
    data zips (Xash3D's `data.zip`) put in place on install; a "files are there" marker (any case).
  - Growth: 236 (Vista catalog: aks796/Vista, from es0tericsnake's Vita Ports list; ports taken down at the rights
    holder's request are excluded) → 374 (+138 from robin994/NeoVitaDB-Catalog, data folder parsed from READMEs) →
    **435** (+61 NeoVitaDB, data folder on the project page). Hinoki's own entries win for the same project.
  - UX: search, Android / Decomps / Native filters, popular or A–Z, icons, **Installed** mark (by title ID),
    Reinstall/update, "own copy" step skipped when no game files are needed, "Unzip an archive into it" (zipped data
    folder or `.obb`), shader-compiler requirement flagged with a way to Plugins, unknown data folder → "where to look".
  - **Every entry says which game files the player must supply; install stays off until they confirm they own them.
    Hinoki provides no game files.** Keep it that way.
  - GitHub limits: releases looked up once per 30 min (60/h unauthenticated), clear message when rate-limited; the
    newest release *with the .vpk* is used (latest is often source-only or pre-release); a known `.vpk` URL in the
    list is used when GitHub can't be asked.
- `51b537c37` License prompt translated (game page and library). `903009b89` polish: game clock read lock-free until
  speed first changes; quick-menu chooser refreshes the right tile.

### 2.6 6 Dec afternoon: 3DS shortcuts and the JIT retry fix

- **`2d8fa6206`:** 3DS gets the Vita controller shortcuts (hold Select + Start → menu; with Quick-state shortcuts on,
  Select + L saves / Select + R loads the quick state; one setting for both systems). 3DS game page **Add to Home
  Screen** (Shortcuts launch link), help text translated. **3DS clock boost** steps up under 59 FPS with time to spare
  (was 57, so 57–58 stuck) and only tries a cooler clock when the phone is warm (each too-low try cost seconds under 60).
- **`3a27f5087` "JIT keeps coming until it's ready":**
  - Debugger watch 5×/s for as long as the app is open (was 2×/s and only until the first try); JIT is prepared the
    moment any debugger attaches (StikDebug, LiveContainer Launch with JIT, SideStore, TrollStore, built-in JIT).
  - A setup that fails while the debugger is still attached is retried up to 8 times with growing delay; a debugger
    that attached mid-game is used once the library shows.
  - Inside a setup, code caches the JIT app didn't prepare are asked for again (3 tries); a pool with ≥16 caches counts
    as ready instead of failing.
  - iOS 26: if the debugger left before JIT was ready, or attached with a script that doesn't answer Hinoki
    (LiveContainer's own, an old StikDebug script), Hinoki re-attaches once per launch with its own script (built-in
    JIT if a pairing file was imported, else StikDebug).

### 2.7 iOS 15 support (6 Dec evening)

- `84d97ac10`: deployment target **15.0** (`CMakeLists.txt`). Stand-ins for iOS 16 SwiftUI: `NavigationStack`,
  `LabeledContent`, `ShareLink`, `navigationDestination(isPresented:)`, hidden list backgrounds/nav bars, multi-line
  text fields fall back to iOS 15 forms; iOS 16+ uses the system's. **Siri/Shortcuts (App Intents) stay iOS 16+.**
- `354762116` orientation requests and the preview app; also one lock round-trip less per kernel call.
- `a8a2db6aa` system overlays, settings icon gradient; `751ab8edc` toolbars without iOS 16 conditionals;
  `dc759df75` text-recognition language detection only on 16+; `3f640aa96` file picker toolbar.
- `69a82c1f3` interface rotation without iOS 16's `effectiveGeometry`; **vcpkg curl, OpenSSL, zlib rebuilt for iOS 15**
  (the triplet targeted 16, so they could call functions 15 lacks).
- The iOS 15 share button needed a translated "Share" (`0dc425a9e`).
- When adding SwiftUI, check the availability of every API against 15.0; use the existing stand-ins.

### 2.8 Log cap and consistency (6 Dec, `0dc425a9e`)

A player's `vita3k.log` reached **7 GB**. Now impossible:
- `capped_file_sink` (in `logging.cpp`) replaces spdlog's plain file sink: at most **2000 lines/s** (a flood is counted
  and summarised in one line); at **64 MiB** the file stops growing and only critical/crash lines get in, into a
  **1 MiB reserve**.
- `crash_report.cpp`: logs left by older versions are trimmed to 64 MiB at launch.
- 3DS (`apply.py`): Azahar's `write_limit` lowered from 100 MiB to **32 MiB**.
- Consistency: 3DS Select + Start opens the menu after **1.2 s** like Vita; 3DS quick save says "Quick save complete"
  like Vita; translated "Share", "Share current 3DS layout", DLC row's None/Installed.

### 2.9 The big 3DS/feature drop (6 Dec night, `c562c9a3c`; 3DS core API 6)

- **3DS online play** (`n3ds/azahar/hinoki/hinoki_net.cpp`, `ui/N3DSOnline.swift`): Azahar's multiplayer rooms for
  local wireless (local multiplayer, Download Play, trading). Host or join by address, player list, chat, in Settings
  (`3ds-online` page) and the game menu. Same rooms as Azahar/Citra elsewhere. C API: `azh_net_host`,
  `azh_net_join`, `azh_net_leave`, `azh_net_chat`, `azh_net_game`, `azh_net_status_json`; wrappers
  `v3k_n3ds_net_*` in `n3ds.{h,cpp}`; the running game is reported at boot (`net_set_game`). Uses `Network::Init`,
  `Room::Create`, `RoomMember::Join/Leave`.
  - **Locking (fixed in `64c4691fc`):** `g_event_mutex` guards `g_events`, `g_next_event`, `g_last_error`. The
    callbacks (join/leave/chat/error) and `add_event` take only the event mutex. Leave joins Azahar's network thread
    while *not* holding a lock the callbacks need (it used to → deadlock). Status JSON takes the event mutex after
    the net mutex. **Keep that order.**
  - No relay server (owner won't pay for a VPS): a host must be reachable by address.
- **3DS TV mode** (`ui/N3DSTV.swift`, `hinoki_azahar.cpp`): with a TV connected (AirPlay or cable) and TV mode on
  (same setting as Vita, `v3k.tvMode`), the top screen goes full screen on the TV, the phone shows the bottom screen
  and controls. Uses Azahar's `SeparateWindows` layout with `swap_screen` and the secondary `EmuWindow`
  (`g_tv_window`, `g_tv_change`, `g_tv_active`, `azh_set_tv`, `EmuWindow_Hinoki(…, secondary)`, `SetSurface`,
  `Refresh`; `Portrait()` returns false while the TV is active). Vulkan's secondary present window is made when a TV
  connects and again when it changes; the Metal renderer handles the second layer via `second_layer_dirty`.
  `leave(notify:)`: `stop()`/`enter()` don't post the "back on the phone" toast.
- **3DS rewind** (off by default; Settings picker 10/20/30 s): `MaybeTakeRewindPoint` copies state between frames
  (`SaveStateRaw`/`PackStateBuffer` patch) and compresses on another thread; at most **6 points / 192 MiB**;
  "Rewind…" in the game menu lists them (`azh_rewind_points_json`, `azh_rewind`, `LoadStateBuffer`). Skipped when
  memory is short, off in online rooms. `ClearRewind` on game change.
- **DualSense extras** (`ui/DualSenseExtras.swift`, Settings › Controls, on by default): light bar in the system colour
  (PlayStation blue for Vita, red for 3DS), a light trigger click at the start of travel. `applied` flag: `reset()`
  only restores what it changed (`64c4691fc`).
- **Settings sync** (`ui/CloudSettings.swift`, Settings › Cloud saves › "Sync settings too", opt-in): a fixed list of
  the player's settings (theme, music, HUD, touch, dead zones, portrait, TV mode, sorting, favourites…; nothing
  device-specific) as `Hinoki settings.json` in the cloud saves folder; newer side wins; applied when Hinoki opens or
  comes to the front, **never while in a game** (`inGame` = a 3DS game open or the library window hidden;
  `VitaSession.titleId` is never cleared, so it can't be used).
- 72 new strings in all 7 languages; save-state toasts translated.

### 2.10 JIT per StikJIT's integration guide (7 Dec, `8f49e3613`)

Re-read `github.com/StikDebug/StikJIT` INTEGRATION.md. In `ui/JITEnabler.swift`:
- **TXM detection from the device tree**: `DeviceTXM.memoryMapListsTXM` opens IOKit via `dlopen` and looks for a
  `"TXM"` key under `IODeviceTree:/chosen/memory-map` (what StikJIT/StikDebug do). Chip + iOS version is only the
  fallback guess. The log says whether TXM is present.
- URL: `stikdebug://enable-jit?bundle-id=…&pid=…` (falls back to `stikjit://` for older StikDebug; `installedScheme`
  picks the one that opens). **Always** bundle-id and pid.
- iOS 26+: **with TXM → `&script-name=universal.js`** (before, no script was sent there, so StikDebug attached
  without one and Hinoki waited forever for a script). Without TXM → Hinoki's own script-name/script-data as before.
- `Info.plist.in`: `stikdebug` added to `LSApplicationQueriesSchemes`.
- JIT doctor: inside LiveContainer, tells the player to turn on **"Use LiveContainer's Bundle ID"** (translated).
- Hinoki bundles StikJIT at commit `a9ccad9` (handles the cryptex DDI).
- **Deliberately not changed:** the JIT allocator for non-TXM iOS 26 (the oaknut patch says iOS 26 refuses protection
  flipping; changing it without evidence would be a guess).

### 2.11 GPU recovery for High accuracy, and game fixes (7 Dec)

Another user's logs: **The Amazing Spider-Man** on an A13: with High accuracy (shader interlock) Metal's shader
compiler crashed (`XPC_ERROR_CONNECTION_INTERRUPTED`) on the same two shader pairs in two sessions, then device lost
or a freeze. **Rayman Legends**: washed-out levels, missing sprites ("missing textures").

- `device_lost.h`: `pipeline_build_failures()` counter, incremented in `pipeline_cache.cpp`'s catch.
- Bridge: `v3k_game_uses_high_accuracy`, and **`v3k_set_game_setting_over_fix`** (`64c4691fc`): for a change Hinoki
  makes by itself; if the game has no custom config, its fix line is saved first (`v3k_apply_game_fix`) so only the
  one setting differs. Plain `v3k_set_game_setting` on a fix-only game would write a custom config *without* the fix
  (custom configs disable fixes: `app_init.cpp` ~line 359), dropping the rest of it.
- `main_ios.cpp`, session config captured once per session in the frame hook from `emuenv->cfg.current_config`
  (`g_session_high_accuracy`, `g_session_async_shaders`, `g_session_memory_mapping`, `g_session_config_seen`, reset
  at session start), because the saved config misses fix-driven values. `g_session_froze` is set by the watchdog after
  25 s without frames.
- **The ladder after a session** (end of the session loop in `main_ios.cpp`):
  1. High accuracy was on **and** ≥1 pipeline failed to build **and** the GPU gave up (persistent device lost) or the
     game froze → High accuracy off for that game, message says so. **Also applies to games whose fix sets High
     accuracy** (the fix won't come back over the setting written here).
  2. Otherwise, persistent device lost: async shaders off → turn on; else memory mapping on and not required by the
     fix → turn off; else High accuracy on and not required by the fix → turn off; else "Try a lower resolution, or
     send the log".
- `dist/game-fixes.txt` (`264e15c9d`): **PCSE00277, PCSB00360, PCSG00363, PCSH00118** (Rayman Legends regions)
  `high-accuracy=on`, with a note. The list only applies to games with no custom config.
- `28b1cbcbc`: CI clang-format 22 rejected a multi-line `fmt::format` continuation: build messages with plain
  single-line `std::string +=` statements (ColumnLimit 0).

### 2.12 Polish pass and 2.0.1 (7 Dec)

`64c4691fc`, besides the items above:
- 3DS: TV mode, instant replay, DualSense and Handoff were restarted on **every** `viewDidAppear` (each sheet over the
  game closing tore down and rebuilt the TV picture). `N3DSGameView.swift` now runs them once per game
  (`sessionHooksStarted`), never in the layout preview.
- 2.0.1 released 7 Dec with the owner's OK (dispatch from `2f4ddd0c7`; workflow commit `10614a994`).

### 2.13 Native Metal renderer, crash fixes and 2.0.2 "Hinoki Enhanced" prep (10-15 Dec)

- **Metal renderer for Vita** (`vita3k/renderer/src/metal/`, chosen per game or in Settings; MoltenVK untouched):
  presentation runs on its own queue (screens -> drawables), visibility counts are read back on GPU completion,
  vertex streams Metal can't read (attribute past its stride, stride/offset > 2048) are **repacked** per draw
  instead of extra bindings (All-Stars aborted in Apple's pipeline compiler), small-pass **surface sync** with
  the game's notifications signaled after the write-back (`V3K_METAL_SURFACE_SYNC_PIXELS`, default 16384;
  only when the game's surface sync is on), scenes whose targets fail to allocate are skipped.
- **Diagnostics:** stderr goes to the log as `[system]` lines and its last 4 KiB into crash reports (Metal's
  assertion text); host faults name the library, symbol and thread (`mem.cpp`).
- **ATRAC9:** LibAtrac9's `unpack.c`/`band_extension.c` are replaced from `external/libatrac9-hinoki/` (band
  extension only with 13-20 quantization units, as FFmpeg); a decoder whose init failed decodes nothing.
- **NGS:** rack/system release from a voice callback no longer deadlocks (from Vista).
- **Guest code fixes** at module load (`module_parent.cpp`, pattern-matched, applied once): libfios2 scheduler
  kick, Most Wanted VZIP (from Vista).
- **Overlay:** real drawn/screen resolution, FPS history without the zero padding, 0 FPS on a stall, Metal present
  gaps. **Session Recap** (`SessionRecap.swift`): card after a 2+ minute session, last one in the game's details.
- What's New has a `2.0.2` list (`currentKey` prefers an exact version). **2.0.2 is not released**: wait for the
  owner's OK.

### 2.14 3.0.0 (branch `v3`, 15-16 Dec; NOT released, owner tests first)

2.0.2 was never released; it is folded into 3.0.0. The version number is set by the release dispatch.
- **Metal shader warm-up** (`metal/pipeline.mm` `start_warmup`): at the first shader request the game's MSL
  disk cache (newest first, at most 1024) is compiled on a utility queue and handed to the render thread
  through `AsyncPipelines::done` (`warm = true`, functions only, `try_emplace`). `cleanup` sets `cancelled`.
  `take_finished` now runs on every lookup (sync mode too) and skips the lock via `has_done`.
  `V3K_METAL_NO_WARMUP=1` turns it off.
- **Crash Guard** (`ui/CrashGuard.swift`): Vita games only. `gameStarted` (launchNow) stores the running
  title + a 10 s heartbeat; `gameEnded` (LibraryHost.show) clears it. A crash report at the next start
  (`checkForCrashReport` -> `noteCrash`) marks the game; "early" = heartbeat < 60 s after start. The next
  `launch()` of it sets `crashGuardPrompt` (alert in LibraryView): safe start = V3K_RENDERER vulkan, frame gen
  off, mods skipped, no save state, and `v3k_delete_shader_cache` when early. Asked once per crash, 7 days.
- **Low storage** (`launch()`): under 500 MB free (`volumeAvailableCapacityForImportantUsage`), an alert at
  most once a day (`hinoki.lowStorageAsked`), then `launch(..., storageChecked: true)`.
- **Session Recap** keeps `renderer` (Vita) and a copy per renderer (`hinoki.recap.<id>.<renderer>`).
  `RecapTip.suggest`: renderer duel (other renderer >= 15% and 3 FPS faster, no more hitches/min, < 60 days,
  only if the game has no other override), async shaders (hitches >= max(5, min/2) with async off), 1x
  (peak thermal serious with scale > 1). Applied with `v3k_set_game_setting_over_fix` or the renderer key.
- **Newcomers**: `ReadyChecklist` on the empty library (JIT, PS Vita firmware), first-game toast about the
  game menu (`hinoki.gameMenuHint`, TouchControls hint timer at 6 s).
- **Metal**: vertex repack sizes in 64 bits, capped at 256 MiB (skipped stream instead of a wrapped size).
- **Recomp store**: a malformed repo name throws instead of force-unwrapping a URL.
- What's New "3.0" leads with native Metal for Vita. Release notes draft: section 2.14 in this file's history
  / the 3.0 test builds' commit messages; no game names.

### 2.15 Nintendo Switch through Eden (branch `hinoki-switch`, on GPT's `codex/hinoki-eden-dec18`; 18-19 Dec)

- **What it is**: `.ci/build-eden.sh` fetches kiddreads/eden-ios at a pinned revision, patches it with
  `.ci/eden/adapt.py` (every edit asserts its anchor occurs exactly once: source drift fails the build) and
  links Eden's libretro core + its SwiftUI frontend into `Frameworks/libHinokiEden.dylib` (one exported symbol,
  `hinoki_eden_controller`). Hinoki shows that controller for Switch games (`LibraryModel.switchLaunch`).
  Products are cached by `.ci/eden/cache.py`, keyed on build-eden.sh + every file in `.ci/eden/`: any change
  there means a full Eden compile on the next CI run.
- **Licence**: Eden is GPL-3.0-or-later; Vita3K and Azahar are GPL-2.0-or-later, so the shipped app as a
  whole is GPLv3. `Eden-License.txt` is copied into the app.
- **Library**: Switch games are security-scoped bookmarks (`SwitchCatalog`, key
  `dev.edenios.Eden.romBookmarks`), not copies. Titles/icons in UserDefaults and `Documents/Eden/icons`.
  Per-game overrides: `eden.game.<id>` ("1"/"0"/value), read by the bridge at launch.
- **Speed**: the bridge must answer `RETRO_ENVIRONMENT_GET_CAN_DUPE` (else the core reads every frame back:
  GPU stall + 4 MB swizzle). GPU accuracy defaults to Low with reactive flushing off (Eden's Android
  defaults; iOS otherwise gets the desktop ones). No fastmem on iOS (16 KiB host pages): page-table MMU.
- **Optional MetalFX / "2x frame generation"** (`.ci/eden/Presenter.m`, off by default): reads each frame
  back at 960x540 (scheduler Finish) and presents through its own layer, so it always costs speed.

### 2.16 The big merge (branch `hinoki-home`, 21 Dec; nothing here is tested on a phone yet)

`hinoki-home` = GPT's `codex/hinoki-eden-dec18` + `hinoki-switch` + the work below. It contains `v3`, `main` and
`codex/hinoki-audio-dec18`.
- **3DS HOME Menu**: wrong pictures in every shape on Metal with CPU and GPU vertices, with and without a separate
  LCD path. A draw record from the owner's phone (21 Dec) showed: registers and constants right, the vertex shader
  right in the interpreter, the JIT and the translated MSL (480 vertices compared), and the same 80 draws replayed
  through PicaCore + the software rasterizer on Linux give the right layout. So the fault is in the surface cache /
  Metal side (never found exactly). Now `RendererMetal::Rasterizer()` returns the software rasterizer when
  `home_lcd` is set (HOME only): the menu is drawn into 3DS memory and `AccelerateDisplay` uploads the LCDs from
  there. apply.py 2r makes that rasterizer about twice as fast with the same output. If HOME is still wrong like
  this, the guest's own memory is wrong (LLE modules, services), not the renderer. Vulkan keeps its own path plus
  `home_textures.h`.
- **3DS core** (apply.py 2q, from later Azahar): the shared memory region cache is gone (worker threads shade vertices),
  and no page table switch when the process stays the same.
- **Switch**: merging both sides broke the GPU accuracy edit in adapt.py (fixed; system applets are always High).
  NSMBU Deluxe's forced High accuracy now brings reactive flushing with it, as the setting does. The core is built
  with `-mcpu=apple-a12`; `EdenHost.supported` keeps older chips from loading it.
- New branches compile everything cold (GitHub caches are per branch): 55 min. Stay on one branch for test builds.

### 2.17 HOME at speed, the launch screen, Switch loading (21 Dec)

- **HOME ran at about 12 FPS** (log 57018738): the reference rasterizer worked out every setting for every pixel, and
  computed *lighting* for all of them although no combiner stage read it (HOME leaves it on in 0x1C6, off in 0x8F).
- `hinoki/home_raster.h`: the fast path of `RasterizerSoftware`. Prepares a draw once, keeps its triangles until the
  command list ends (`FinishCommandList`, a new `RasterizerInterface` hook called by `ProcessCmdList`), then draws strips
  of 16 lines on up to 4 threads, 256 pixels per step. Textures are decoded once, checked by hash per draw. Not taken
  (stencil, fog, shadow, procedural and cube textures, other colour formats, min/max blending): `Prepare` returns
  false, what waits is drawn, and the reference does it.
  - Checked on Linux against the reference: the 80 recorded HOME draws and 1500 random scenes, no byte different.
- `sw_blitter`: tiled RGBA8 to linear has its own loop. LCD upload: NEON, and skipped when the picture's hash is the same.
- The Metal binary archive that is written after building the cached pipelines goes to its worker (it held every game's
  start up by about 0.65 s).
- **Game start from HOME**: `StartApplication` no longer ends HOME at once. HOME shows the 3DS's own splash (it reads
  the game's `logo`, which `archive_ncch` now serves for library games) until it calls `WakeupApplication`, 1.8 s at
  most (`HomeCatalog::LaunchDue`). Then `AZH_EVENT_LAUNCHING` (8): the app puts up `ui/N3DSLaunchScreen.swift`, a window
  above everything, swaps the two game screens under it without animation, and fades out on `AZH_EVENT_PICTURE` (9, 120
  ms after the first draw), at least 1.2 s later. All 3DS launches use the same screen.
- Switch: a loading and closing screen instead of black (`Play.swift`), and the audio queue fades out and refills when
  it runs dry instead of clicking (`audio.inc`).
- **Not tested on a device when written**: whether HOME's splash is visible in those 1.8 s, and all of the timing.

### 2.18 Switch memory and stutter, HOME's 3D icons, shader caches that survive updates (22 Dec)

- **Switch RAM**: the helpers are offered the whole application pool (832 MiB to 4 GB; it was 512 MiB), up to 4 helpers
  (`v3k_ram_helpers_*_switch`), on for Switch unless the player turned the setting off. Games clear their heap (3 GB)
  at boot: `HKClearLent` asks `mincore` which lent pages were ever used and only zeroes those (self-test in
  `HKStartLoan`, plain memset when it fails). The helpers' memory is still the phone's RAM: only the per-app limit is
  avoided.
- **Switch caches**: MoltenVK reports everything Metal holds as "device memory in use", and Eden compared that with a
  budget for textures alone, so a big game evicted textures (10-25 frames old) every frame, with a full GPU wait per
  render target saved. `HKTuneBudget`: each cache counts its own, with smaller budgets under `HKPressure()`.
- **Switch threads**: Eden's raw priorities took threads out of QoS and ran the pipeline builders in the background
  while the picture waited. `SetCurrentThreadPriority` maps to QoS classes on Apple.
- **Asynchronous shaders** on by default, with a wait of up to 24 ms per 100 ms before a draw is left out. A stored
  "off" from an earlier build is dropped once (`eden_async_shaders_v2`).
- MoltenVK (Eden's own copy) keeps shader sources compressed; the variables are unset after it has read them.
- The Switch log has a "Hinoki memory:" line every 1800 frames.
- **HOME's 3D icons**: log 1ac13b70, 0.65-0.77 us per vertex whatever the number of draws. The draws have about 100
  vertices, under the old limit (192) for several cores. `HinokiVertexPool` workers now stay awake 80 us after a draw and
  the caller only waits for those that took a share, so draws from 24 vertices go parallel. Textures are hashed once
  per command list, not per draw.
- **3DS shader cache**: its key hashed `mtl_pipeline_cache.mm`, so any edit there discarded every game's cache. Now the
  generators only (plus `CACHE_LAYOUT`), and the key of 6ee6e775e is kept for the same generators.
- `MarkEmulationThread` was never called: every timer in "Slow frame" read 0. The "Hitch" line (from 80 ms) now says
  textures / shaders / game files / GPU wait / new game code.
- A system app opened from HOME that throws a fatal error (0xC8804471) goes back to a fresh HOME instead of a frozen
  picture (not within the first 15 s).
- **Not tested on a device when written**: all of it. Checked on Linux: HOME drawing identical to the reference (replay
  and 1500 random scenes), the pool under the thread sanitizer, `HKClearLent` against memset with a mock `mincore`.

### 2.19 Switch speed and long sessions, a new MetalFX / frame generation presenter (22 Dec)

- Log 7d2cdd40 (MK8): 3264 MiB lent, no pressure, but the app itself still at 3.2 GB (Metal 0.88 GB of it) and about
  30-44 FPS in races. What the other 2.3 GB are is not known: the new "Hinoki speed:" line (every 900 frames,
  `HKReport`) says FPS, thermal state, CPU per thread, and memory by allocation tag. Read that first next time.
- **Guest reads of GPU-tracked pages** left the compiled code, took `texture_cache.mutex` and could wait for a GPU flush.
  With fastmem (Android) reads are not caught unless reactive flushing is on; the page table caught them always.
  `page_table_marked_reads_direct` in the recompiler, and `Memory::Read` skips the check. Reactive flushing on (High
  accuracy, NSMBU Deluxe): as before. Writes remember 32 pages per core instead of 1.
- **Recompiler bug, Switch and 3DS**: a full code cache was emptied in the middle of a run while the return stack still
  pointed into it (segfault reproduced under qemu with a 2 MB cache). `AddressSpace::Dispatch` resets it. Vita has had
  this since patch 0007.
- Indirect jumps are answered by a table in the dispatcher (1.7 times as fast in a Switch test under qemu, no
  measurable gain in the 3DS one).
- MoltenVK (Eden's copy): `SYNCHRONOUS_QUEUE_SUBMITS=0`, `RESUME_LOST_DEVICE=1` (what Ryujinx uses).
- **Presenter.m rewritten**: a display link thread shows one picture per refresh; `Pacing.h` decides which (tested in
  `.ci/tests/pacing.c`). Frames are made at any rate below the display's, not only near 30 FPS. The newest frame is
  never dropped. Costs a little over one game frame of delay while frames are being made.
- How to test the recompilers here: `aarch64-linux-gnu-g++` and `qemu-aarch64`, sources of `backend/arm64` built for
  Linux, a generated guest program with calls through tables, compared before and after.
- **Not tested on a device when written.**

### 2.20 Switch: real asynchronous shaders, less memory, closing at once (22 Dec)

- Logs b3af2ed4 (Wonder, ends 15 s in, no report line yet) and b0a912ba (MK8: 43-57 FPS while thermal state 2, guest cores
  ~65/54/46 %, an unnamed thread ~62 %, probably MoltenVK's queue, unproven; heap 2 GB: malloc small 0.7-1.0, large 0.9).
- **Async shaders**: upstream translates the guest's shaders on the GPU thread and only builds the Vulkan pipeline on a
  worker. Now `GraphicsEnvironment::Freeze` copies constants, texture descriptions and the replace table, and
  `HKBuildBehind` does everything on the workers. A draw is only left out when `HKDrawnAgain`: a target of at least
  640x360, drawn into for 8 frames in a row, more than two triangles. Everything else waits, at the front of the queue.
  A failed background build is made in place once.
- **Grey squares (MK8)**: two candidate causes, both removed: draws left out of pictures that are drawn once, and the
  eviction of GPU-drawn textures that can't be saved. Textures now rest 60 s without pressure (it was 4 s).
- **Recompiler notes** (`jit part 2` in adapt.py): block bookkeeping was 24 times the guest code in small allocations,
  per core. Flat lists: 13.7 -> 2.6 MB in the qemu test, compiling in about half the time, same results. A guest load
  is 8 instructions instead of 11, block links don't use LDAR.
- `spv_modules` freed after the build; the GPU page table bits (64 MB per address space) are mapped lazily.
- **Closing**: `EmulatorSession.stop` posts HinokiSwitchClosing, `DirectPlayer` leaves at once, `SwitchTeardown`
  (LibraryModel.swift) holds the next launch of any system until the core is gone. The log has "Closed the game: ..."
  with the time of each step.
- The log reports every 300 frames at first, with shader counts and the sizes of malloc's big blocks. The 0.9 GB of
  large blocks are still unexplained.
- `/home/claude/scratch/syn.sh`: syntax check of Eden files on Linux with the pinned headers. Use it before pushing.
- **Not tested on a device when written.**

### 2.21 Shader math on Switch, one mod library (22 December 2026)

- **Why the Switch core was slow on a cool phone.** Eden decorates every guest FADD/FMUL with
  `NoContraction`. SPIRV-Cross (MoltenVK 1.4.1, revision adec7acb) writes those as calls of
  `[[clang::optnone]] spvFAdd/spvFMul`, and `SignedZeroInfNanPreserve` puts every shader into
  `MTLMathModeSafe`. All of it is GPU time, invisible in the CPU numbers of the log. Now
  (`hk_quick_math`, end of `adapt.py`): fragment and compute shaders get no `NoContraction` and one
  `FPFastMathMode` decoration on `main` (0x7000C), which MoltenVK reads as `MTLMathModeRelaxed` (iOS 18
  and later; older versions stay in safe math but lose the optnone calls). Vertex and tessellation
  shaders stay in safe math with an `Invariant` position. High GPU accuracy keeps the old output,
  except for NSMBU Deluxe, which only needs High for its flushes. Checked with the pinned SPIRV-Cross
  on hand-written shaders, not on a device. Black or flickering surfaces: look here first.
- The driver's pipeline cache has its own version now (`CACHE_VERSION + 100`): it is made again once,
  the list of the game's shaders stays.
- `Common::Fiber` zeroed its two 2 MiB stacks: 120 guest threads made ~490 MiB dirty. Not any more.
- `FlushWork` hands work in at a render target change after 128 draws. The MetalFX bridge has 3 slots.
  The log line "Hinoki waits, per picture" tells whether the GPU is behind.
- **Mod library**: `dist/mods.json` (read by old versions as well) plus `dist/library.json`, which
  `.ci/make-mod-library.py` writes from clones of the collections. Test builds read both from their own
  commit; releases read `main`, so `main` needs `library.json` before a release. Switch mods live in
  `Eden/mods/<library id>/<mod>/` (off: `Eden/mods-off/`), see `SwitchMods.swift`, `HKModFolder` and
  `GetModificationLoadRoot`.
- **Vita and 3DS recompilers**: the flat block lists and the plain halt check of 2.20 (3DS in
  `apply.py`, Vita in `patches/0010`), and for Vita the table of recent jump targets (2^11 entries: each
  guest thread has its own recompiler). Same results as before under qemu.

### 2.22 Quitting a Switch game broke the app (22 December 2026)

- **Cause.** The quick menu parks `retro_run`, so nobody pumps audio, but Eden's ADSP renderer goes on:
  after 8 buffers (~50 ms) it waited in `SinkStream::WaitFreeSpace` for good. "Stop game" waited in
  `System::Stop` for the renderer. Since b8b7fae closing happens behind the library, so it looked like
  "no sound, no other game starts": `SwitchTeardown.closing` never ended. Reproduced with the real
  `sink_stream.cpp` under qemu, before and after.
- `Common::hk_closing` (hinoki_stats.h) is true while a game closes; no wait for a thread that may be
  gone lasts then: free sound space, `WaitForDequeueCondition`, syncpoints. `GPU::WaitForSyncOperation`
  and `PushCommand` end once the graphics thread has been joined.
- The log says each step ("Closing the game: services done"). After 20 s without an end the app lets
  PS Vita and 3DS games start anyway and asks for a restart before the next Switch game.
- The player leaves 0.45 s after "Stop game", when the dialog is gone. The Switch sound session mixes
  like the other two, so the menu music's engine is not torn down by a category change.

### 2.23 Switch: the crash on leaving, a new display, safer everywhere (22 December 2026)

- **The crash on leaving a Switch game.** `retro_deinit` shut Eden's input system down, and with it the
  core's own static SDL3. `IOS_JoystickQuit` calls `UIKit_SetGameControllerInteraction(false)`, which
  walks all windows of the app and removes interactions from their views: UIKit from the emulation
  thread, while the player was being dismissed. Older builds hung before they got there (2.22). The core
  is built without SDL on iOS now (`input_common` and `audio_core` CMake edits in `adapt.py`). Hinoki
  reads the pads and plays the sound itself. **Not the cause of the crash after all**: see 2.24. It stays out anyway.
- **The Switch display** is `renderer/src/metal/switch_display.mm` in the app, called through the host table
  (`HinokiHost.h`, `display*`). `RendererVulkan::CompositeForApp` draws into one of 4 images, exports its
  `MTLTexture` (`VK_EXT_metal_objects`), waits for the GPU on a worker, hands it over. No copies through
  the processor, no fixed 540p: with MetalFX the picture has the size the game drew, without it the
  output size. The in-between frames are `MetalFrameGenerator` of the Vita renderer (always continuous).
  Target: Automatic = the display's rate, up to 120. If a texture can't be exported the core presents by
  itself (`HKGiveUp`). Old `Presenter.m` drawing code, `Pacing.h` and its test are gone.
- The log line "Hinoki speed" has `display:` with pictures given / shown / made / skipped and the longest
  gap. The memory map walk in it is gone: counting the pages of 4 GiB held up page faults.
- **Errors**: exceptions on the GPU thread and the Vulkan worker set `Common::hk_failed`. `retro_run` then
  ends the game, and the library shows why (`HinokiSwitchProblem`). GPU work waits while the app is in the
  background (`HKHoldInBackground`): iOS refuses it, and MoltenVK gives the device up for good.
- **Crash reports** know Switch games. After a crash the report is also appended to `Eden/log/eden_log.txt`
  at the next start of the app, so the log the owner sends holds it.
- **3DS**: with less than 320 MiB left the rasterizer cache and the texture pool are let go
  (`hinoki/low_memory.h`); nothing ever shrank them before. **Menu music**: `v3k_guarded` catches
  AVAudioEngine's exceptions.
- **The Switch core runs on Linux** for tests: clang, `ENABLE_LIBRETRO=ON`, no SDL, headless Vulkan
  surface, lavapipe, AddressSanitizer, a libretro loop with stubs for the `HK*` functions, nx-hbmenu as
  the program. 20 rounds of open, pause, hide, fail and close: no memory error. It covers the C++ of the
  core, not the Swift and Objective-C side. (`HostPageSize` must be a constant there: with a precompiled
  header clang 18 left it at zero.)

### 2.24 Switch: the real crash on leaving, new frame generation, quicker handoffs (22 December 2026)

- **The crash on leaving** ("mutex lock failed: Invalid argument" after "Closing: system gone"): `hk_library`
  (the game's update and DLC, or HOME's games) was let go after `g_system.reset()`. Each open file told a
  `RealVfsFilesystem` that was gone already. It goes first now, and a file keeps its file system alive.
- **Two crashes nobody had named**, found by the same test: without MetalFX and frame generation the present
  thread submitted the graphics thread's half-written commands (`Target_Auto`); and at the start of a game the
  app and the Switch's HID service set up the controllers at the same time (`HIDCore::ReloadInputDevices`).
- **Frame generation** (`switch_display.mm`, `picture_clock.h`, `fg_select.comp`, `fg_blend.comp`): it used to
  show pictures when they arrived and to switch itself off on a hot phone. Now every refresh of the display
  shows the moment it stands for, `interval + lateness + 1 ms` behind the game. It works at any rate below the
  display's and stops only at thermal state "critical". Each patch picks among several motions by comparing
  both pictures, and falls back to the nearer picture where none fits. Against true in-between pictures of
  drawn test scenes: about 3 dB better on average than before. `picture_clock` test: 20 to 52 FPS at 60 and
  120 Hz, uneven steps down by 85 to 98 %, 11 to 38 ms of extra delay.
- **MetalFX rests** when the display's own GPU work takes over a quarter of a refresh, and at thermal state
  "serious" or above. It tries again after 300 to 7200 pictures.
- **Handoffs** (`hk_wait.h`): wakers held the lock the woken thread needed (queue to the graphics thread, twice
  for each command; `PhysicalCore::Interrupt`). Nobody is woken who is not asleep, never under the lock, and
  waiting threads look for up to 25 us (6 on a hot phone) before they sleep. On Linux: 518 to 249 ns for a
  queue item. The gain in a game on a phone is **not measured**.
- **HostTiming** had `THREAD_TIME_CONSTRAINT_POLICY` in build d592c42. It made closing hang (2.25) and is gone.
- **Cache limits** grow into free memory above a 1.5 GiB reserve. Over 384 MiB of buffers, every picture could
  wait for the whole GPU up to 32 times (`DownloadBufferMemory` in the garbage collector); it does so once at
  most now, unless memory is short. Suspected cause of stalls in long sessions, not proven.
- The log line **"Hinoki stalls"** gives the longest picture and how much of it was shaders or the GPU.
- If the app's display gives no picture back for 3 seconds, the core presents by itself.
- Tested with AddressSanitizer on Linux: 250+ rounds of open, play with random buttons, close, half of them with
  a library attached.

### 2.25 Switch on a Mac: games that did not start, the last crashes on closing (23 December 2026)

Build d592c42 did not start games on the owner's phone. The Switch core had only ever run on Linux here. It
runs on GitHub's Macs now (`.ci/eden-test`, workflow "Switch core"): same C++ library, processor type, system
calls, JIT and MoltenVK as the phone. It broke within 3 to 6 rounds, with the owner's log line for line.

- **Games that did not start**: `ChannelSetupCaches::channel_state` had no first value. A picture before the
  first graphics channel made `BufferCache::TickFrame` follow what the memory held before. Upstream bug; which
  build shows it is luck. Objects of the core start as zeros on the phone now (`hk_new.cpp`).
- **Closing that never ended**: `CoreTiming::Reset` set the events first and requested the stop after that. A
  thread that woke up at once (real-time priority) went back to sleep in between.
- **Crash on closing, about once in 25**: `~RendererVulkan` waited for the GPU only. Commands still waited for
  the Vulkan worker, pictures for the present thread, and both used images that were gone. Swapchains were
  replaced under MoltenVK's callbacks too.
- **The first second** of a game lost about 50 pictures while the frame generation shaders were compiled. That
  happens while the game loads now.
- After that: 272 of 272 rounds on the Mac (with the app's display, with the core's own, with fresh memory full
  of junk). The program is nx-hbmenu: no real game, no iOS sandbox, no phone temperature.

### 2.26 Switch: crashes in the middle of a game (23 December 2026)

Mario Kart 8 (in a race) and Mario Wonder crashed inside MoltenVK while it read what a draw uses: an image slot
held `0x1DC8200`, a buffer offset; a buffer slot held no buffer.

- **Cause**: when a game frees memory, its own thread runs `RasterizerVulkan::UnmapMemory` -> `DeleteImage` ->
  `RemoveFramebuffers` -> `Scheduler::FlushDeferredClear`. That writes into the command chunk the graphics
  thread fills at the same moment, and ends its render pass. Upstream bug. The game's thread notes the images
  now (`hk_unmapped`) and the graphics thread deletes them before the next commands (`HKBeforeCommands`).
- Shown with a check of who touches the scheduler, the descriptor lists and the staging pool: at once with the old
  code and a thread that frees all images, never with the new code in about 34,000 frees.
- **Quitting**: `~RendererVulkan` handed in the last commands (2.25) after the channels were gone, and read their
  dirty flags. `HKForgetChannel` first.
- `UpdateIndexBuffer` deleted the inline index buffer at once instead of 8 frames later.
- `RasterizerVulkan::TickFrame` keeps the game within 5 frames of the GPU. That was my first theory for the crash and
  it was wrong (drawing a picture waits for the sixth before it already); it stays as a guard.
- Known shaders load on up to 6 threads (3 before): 14 s for Mario Kart and 28 s for Wonder in the owner's logs.
  The new time is in the log ("Hinoki shaders"), not measured yet.
- The log counts the Vulkan worker's waiting for shaders too ("Hinoki stalls").

### 2.27 Switch: a processor core that runs 64-bit games' own code (23 December 2026)

The owner's log of 2.26 showed what limits Mario Wonder: one game thread needs about 28 ms per picture, the GPU
thread 5 to 8 %. Dynarmic translates every short run of code and loads and stores the game's registers around it.
The Switch and the phone have the same instruction set, so `.ci/eden/direct_jit.{h,cpp}` copies instructions and
writes only memory accesses, jumps and system instructions anew. `arm_direct_64.cpp` is its Eden side; adapt.py
puts it into `KProcess::InitializeInterfaces`. Dynarmic stays for 32-bit games (Mario Kart 8), the debugger, single
core mode, when there is no code memory, and in Compatibility mode (2.28).

- **Registers**: the game's own in the processor's own. x16, x17 are scratch, x18 is Apple's, x26 the host address of a
  group, x27 the page table, x28 the game's SP; the game's values of those wait in the frame on the stack.
- **Memory**: look up the page table entry, add it, access. Several accesses near one register in a straight run
  (`Unit::Run`, "groups") are looked up once; if that check fails, the rest of the run is done one by one (`EmitCold`).
  Unmapped pages, stores to pages the GPU has a copy of, and accesses across pages go to C++ (`DirectJit::Slow`).
- **Page table entries** (`common/page_table.h`) are now host minus guest address in the low 56 bits and the kind of page in
  the top byte (bit 63: marked). The processor ignores the top byte of addresses. Dynarmic uses the same entries without
  a mask. The block number is gone; `GetSpan` compares the distances of all pages instead. The jump tables of the
  cores lie right before the table (`PageTable::FRONT`).
- **Calls** are real BLs and returns real RETs, so the processor foresees them. The game's x30 is set out of line.
- **Changed code** (`Invalidate`, any thread) is taken up at the next loop, jump or ISB; all code is dropped if any of it is
  touched. Cheats that write the same bytes again no longer count as a change.
- **Log**: "Hinoki cpu" says at the start which cores use it, and with every "Hinoki waits" line how many pieces of code
  were made and how many slow accesses a picture has.
- **Measured on an Apple chip** (the workflow's "speed" job, shortest of five, small compiled programs, not games), engine
  against Dynarmic: chained pointers 1.7 times as fast, memory 1.9, many small calls 2.7, locks 1.6, vector floats 22,
  whole numbers in registers 0.9. Where every access has to go to C++ it is slower than Dynarmic (0.6 to 0.8), so watch
  "slow accesses" in the log. One instruction of the game becomes about 25 bytes; 32 MiB hold 5 MB of game code per core.
- **Tests**: `.ci/eden-test/direct_fuzz.cpp` runs random instructions as they are and through the engine and compares
  registers, flags and memory; `direct_programs.cpp` does that with compiled C++ and takes the time, also beside
  Dynarmic. Both run under `qemu-aarch64 -cpu max` / `-cpu neoverse-n1` here and in the quick "processor" job of the
  "Switch core" workflow on an Apple chip. No commercial game has been tried with it by us.

### 2.28 Switch: 32-bit games without the stalls, and one Compatibility mode (23 December 2026)

The owner asked for what a 32-bit engine would bring without writing one. Dynarmic on Apple chips stood still in four
places, all in `adapt.py` under "The processor of 32-bit games". The chip can't run 32-bit code, so 2.27 is no help there.

- **FPSR** was set to zero before float instructions and read back before every memory access and at the end of blocks.
  The processor collects the flags now; they are cleared on entry and added to the game's when it is left or asks.
- **Vector instructions** set FPCR to the ASIMD standard value and back, each one. Eden sets
  `Unsafe_IgnoreStandardFPCRValue`, which only the x64 backend knew.
- **Jumps through a register** went through `GetOrEmit` in C++ in 32-bit games. The table of 64-bit games is there now.
- **NZCV** was taken out and put back around every memory access, because the page check used the flags.

Apple chip, small programs (shortest of five, two different CI machines): moving bodies about 123 -> 20 ms, vectors 47 -> 5,
chained pointers 70 -> 25, interpreter 39 -> 19, virtual calls 23 -> 12. Sorting, whole numbers, locks: unchanged.
No commercial game tried by us. 40,000 random programs give the same results before and after the first three and NZCV
changes; the vector change differs only in tiny numbers and NaN, as on PCs.

- **For the player** there are no engines: each game gets the fastest one. "Compatibility mode" (per game, `eden_compat`)
  uses Dynarmic with exact settings for both kinds. After a Switch game crashed, Crash Guard offers the same as a safe start
  (`HINOKI_SWITCH_SAFE`), without MetalFX, frame generation and mods.
- `DirectJit::Compile` makes a piece again with half the size if a short branch would not reach (it aborted the app).
- Tests: `.ci/eden-test/guest32.cpp` (built by `guest32.sh` into `guest32.inc`, results from qemu-arm) and `arm32_programs.cpp`.
- **Vita and 3DS use the same recompiler** (their own copies) and have the FPSR stalls too, as far as reading says. Not touched.

### 2.29 Switch: Mario Kart 8's crash, crackling sound, menus that stop (23 December 2026)

The owner's log and crash report of build e51bea6 (iPhone with A18): 60 FPS in the menus, then the app ended.

- **Crash**: `Vulkan::vk::Exception`, uncaught, on a thread of the core, no error from MoltenVK and none in the core's log
  (`vk::Check` logs negative results). MoltenVK's `MVKQueryPool::getResults` gives VK_NOT_READY for an occlusion query that
  was never started, also with the WAIT flag; `SamplesQueryBank::Sync` threw that on the fence thread. It is a result of
  0 now. **Found by reading; the driver's answer is checked by `query.c` in the Mac test, the crash itself was not
  reproduced here** (no homebrew counts pixels).
- `Common::HKGuard` around all graphics threads and what the game's threads ask of the rasterizer: an error is named in
  eden_log.txt ("Vulkan error: ...", "... failed, the game closes") and closes the game with a message. `HK_THROW` tests it.
- **Sound**: `retro_run` fetched 800 frames per picture from queues of 4 x 240. A thread of its own fetches 240 at a time
  when the loudspeaker has room (`HKSoundWanted`). A gap fades, and each one adds 10 ms of reserve, up to 50 ms.
- **Menus that stop**: new code took 52 us per block, three quarters of it in `GetMaskAndExpect`: clang ran at run time what
  was meant for build time. 9 us now (Apple chip, "making code" in the speed job). Only 32-bit games use these tables all the time.
- Log: "Hinoki cpu: N pieces of code made in M ms ... sound: N gaps".

### 2.30 Switch: Wonder's stutter, Mario Kart's slow stretch, the HOME Menu (23 December 2026, later)

The owner's log of 891ab88 (no crash): Wonder 45-60 FPS with freezes up to 8.7 s, Mario Kart 60 but for one stretch at 45,
HOME at 42. **What each fix does on a phone is not known yet**; the causes are from the log and the source.

- **One code space per game** (`DirectCode` in `direct_jit.h`, `CodeFor` in `arm_direct_64.cpp`). The pool has two caches of
  64 MiB, the rest is 16: core 2 of Wonder filled its 16 MiB six times a second (478,438 pieces, 7.5 s in 900 pictures). All
  cores share 128 MiB now (`take_ios_jit_neighbours`: two that lie side by side, else 64), system software takes 16.
  - Code is only added while others run it. A stub starts with a jump and becomes another jump (nothing else may change
    under a running core). Changed code: new `generation`, the old stays. Full: `StartOver` waits until every core is out
    (`inside`). Each core keeps its own jump table (`F_JUMPS`).
  - Tests: `direct_programs` runs four cores on one space, with changes and with 400 KiB of room.
- **Shaders**: urgent ones were put in front of the line, so the awaited one came last: now in order. A picture waits for four
  at most, then large pictures are drawn without what is missing (`hk_awaited`). Shadow maps and small pictures count as
  "drawn again" after 30 pictures. `hk_shader_lanes.h`: each pipeline in a cache of its own, because MoltenVK compiles under
  the lock of the shared one. **Only 1.1 times as fast on the Mac** (`shaders.cpp`: Metal's compiler does two at a time).
- **A late screen** (`TryGetRenderFrame`): the graphics thread waited 14 ms a picture for a free one. Now 4 ms, then that
  picture is left out and the game goes on.
- **HOME**: low accuracy as for games (it was high "to be careful": GPU waits for 1700 reads a picture), stored shaders. A game
  picked in it is started by the app (`HKLaunchFromHome` -> "HinokiSwitchPicked" -> `DirectPlayer`): HOME closes, the game gets
  its own settings, mods and shaders. It can't be left for the HOME Menu and gone back to any more.
- Log: "ms for the game" (the graphics had nothing to do), shaders known/made, pictures left out for a late screen, MiB of code,
  "app" (main thread) apart from "system and MoltenVK".

### 2.31 "libHinokiEden.dylib (no such file)", recent games, quick floats for Vita and 3DS (23 December 2026)

- **The report**: f6c8f06 in LiveContainer said that `libHinokiEden.dylib` is not there. `build-ios.sh` checks that file in every
  IPA and it was in this one, so it was lost on the phone. How is **not known** (an update while Hinoki was open, or an
  incomplete install). `EdenHost.load()` looks in three places, tries again each time (a failure used to stick until the app was
  closed), lists the folders in the log and says what to do. The 3DS core's message says the same.
- **Recent games**: the app notes the time itself when a Switch game starts (`SwitchCatalog.played`), and the library reloads when
  a Switch game has closed. The player noted it under an id it worked out from the path. Whether those ids differed on the
  owner's phone was not seen.
- **FPSR** for Vita (`patches/0011`) and 3DS (`quick_floats.py`, also the source of 0011): see 2.28. Vita and 3DS already had
  the jump table and never had the slow decoder tables. `arm32_programs.cpp` with `-DHK_PLAIN=1` (Vita) or `2` (3DS):
  the ten programs right, 3 x 8000 random ones the same before and after. The gain on a phone is **not measured**.

### 2.32 Cloud saves can't lose a save any more, closing HOME no longer crashes (23 December 2026)

- **The report** (a player on Discord): on a new iPhone the cloud save was replaced by a new, empty one, and `.previous` with it.
  The old rule was "the newer date wins". A game opened once on the new phone has the newer date. Its save went up, the real one
  went to `.previous`, and the next upload removed that. Two more ways were in the code: an info file that iCloud couldn't
  deliver counted as "no cloud save", and a download with half of the files was put in place.
- **`CloudSync.swift`** (no UIKit) has the rules in `CloudRules.step`, `CloudSaves.swift` the screens. A save is replaced without a
  question only when this device has synced the game before and one side has changed since. A first sync with different saves, changes
  on both sides, a save that would shrink to under a quarter, or one that was deleted here: the player is asked (at the start of
  the game, or in Settings > Cloud saves). Replaced saves go to `Older saves/<system>/<ID>/` (the ten newest, the largest, and all
  that the player decided against) and can be had back from the list of games. `.previous` of Hinoki 2 is only read.
- **`.ci/tests/cloud_saves.swift`** (workflow "Cloud saves", 1 minute): two pretend devices, 15 stories. The same job type-checks all
  Swift files. Real iCloud between two phones is **not tested**.
- Save transfer (`SaveTransfer.swift`) removed the 3DS save here even when its backup had failed. It uses `SaveSwap` now.
- **HOME** is the only program that asks for the "general channel" (`core.cpp`). Its event lives in the console's memory and was
  destroyed with `System::Impl`, after that memory. Closing HOME read freed memory. It is let go with the services now. The Mac test
  asks for the channel too, and its run `old-home` must crash.
- The lines about closing a game are written to the file at once (they were missing from the log of this crash).
- **Not changed**: the long wait when a scene needs many new shaders for the first time (5 s with 55 shaders in Mario Kart 8, stored
  afterwards). Those were small or one-time targets, and leaving out their draws can leave reflections or shadows broken for a race.

### 2.33 Everything in `main` (23 December 2026)

- `hinoki-home` (with `hinoki-switch` and the Eden and audio branches in it) and MrBouza's pull requests 22 to 26 are merged. Work goes
  on from `main`. 3.0.0 is **not published** by that: only a `v*` tag or the workflow with a version does it.
- **#23** solved the same problem as 2.32. The engine is `CloudSync.swift`; its stricter rule for "holds less" (fewer files, under half
  the data, or one file cut to under half) comes from the pull request.
- **#25** sets `CADisableMinimumFrameDurationOnPhone` for the whole app. 3DS (`N3DSSettings.screenHz`) and Switch
  (`Presenter.m`, Automatic) asked for the screen's full rate and only got 60 because of the old flag: they ask for 60 on iPhones now.
- **#26** adds a trim to the Vulkan renderer's idle loop (only in the background, only while paused).
- Not merged, on purpose: `mac`, `mac-nx` (the Mac app), `metal-renderer`, `codex/metal-cadence-preview`, `codex/hinoki-scale-metal-dec17`
  (experiments that were replaced), `docs-2.0`, `ui-previews`, `switch-core-test` (scratch).

### 2.34 3DS: the universal shader, faster builds, pull requests 27 and 28 (23 December 2026)

- **Tomodachi Life at 26 to 28 of 30 FPS** (log ca734acb): a frame takes about 7 of its 33 ms. The rest was 17 stops of 80 to 580 ms, nearly all
  of it shader compiles: draws of up to 6 vertices waited for theirs, bigger ones were left out.
- **`msl_universal_shader.cpp`** draws both kinds until their own program is there: it reads the six combiner stages from a buffer. Not for
  draws that use the fragment lighting, procedural, cube or shadow textures, logic operations or emulated min/max blending (they wait or are
  left out, as before). The vertices of such a draw come from the CPU, so only one vertex program is needed. It is not part of
  `METAL_SHADER_SOURCE_HASH`: the players' caches stay valid. A log line every 600 frames says how often it drew.
- **Test**: `.ci/tests/universal_shader_materials.cpp` (runs anywhere, links the two generators) and `universal_shader.mm` (a Mac). 800 random
  materials: depth the same in all, the picture in 796, small differences at edges in 4. On that Mac a program takes 47 ms (up to 147), of
  it 42 from the source. The universal one takes 100 ms once, another blending 0.1 ms. **Not run on a phone yet.**
- Frame generation's model was set up inside a frame (1.6 s stop at the start). It loads behind the game now (`FrameGeneratorHooks::load`).
- **Builds took an hour**: the repository's 10 GB of caches were full of copies from pull requests and test runs, and the 3DS core's compiler
  cache was thrown out (99% misses). Those runs save none now, and every run asks for the 3DS core's. Caches belong to a branch:
  only those of `main` are seen everywhere, so work on `main` or branches from it. Never cancel the first run after a big change.

### 2.35 Release candidate review (24 December 2026)

- **Crash Guard never worked** (since 15 December): `LibraryHost.show()` called `CrashGuard.gameEnded()` at the first show of a launch too, which
  removed the game that had been running before `checkForCrashReport` read the report. The first show calls `appOpened()` now, which puts it aside.
  Test: `.ci/tests/crash_guard.swift` (part of the "Cloud saves" workflow).
- **Save & Quit, Quick save and Load said "already running"** while an automatic checkpoint was being written behind the game (since pull request
  27: pausing starts one). They wait for it now (`SaveStates.whenFree`).
- Resuming from the offered checkpoint does not also ask about a safe start, which would have left the checkpoint out.
- 141 texts (Switch screens, 3DS files, performance overlay, mods) were still English in the other seven languages. Titles passed on as a
  `String` need `L()`: `Text(item.title)` and `Picker(title, ...)` are not looked up by themselves. Left: most of the credits, and in
  `.ci/eden/Play.swift` the titles of `SwitchOptionRow` (changing it means building the whole Switch core).

### 2.36 Switch catches up with PS Vita and 3DS (24 December 2026)

- **Updates and DLC** (`SwitchContent.swift`): `Eden/addons/<library ID>/`, which the core reads as an "external content" folder of its own
  (`HKAddonFolder`, set in `LoadGameInternal` before the factories are made). Off: `Eden/addons-off/`. An imported file is recognized by the
  title ID in its name, or by its tickets when every title in it has one; a merged game with its update stays a game. The core test starts
  a game beside broken and cut off files. **No real update has been tried**, there is none on the build machines.
- **Cheats**: `Eden/cheats/<library ID>.json`, handed over as `mods/<library ID>/cheat_hinoki.txt`. Such a list has no build ID, and the core
  gave it to every program of a game; the last one (`sdk`) won and the addresses were wrong. Only `main` gets it now.
- **Saves**: `nand/user/save/0000000000000000/<player>/<title ID>`; the player is the first of `profiles.dat` and differs from phone to phone.
  Cloud saves sync one folder (the player's, or the console's when only that has files). The upload waits for the end of the closing
  (`SwitchTeardown`). Before the first Switch game on a phone there is no player: nothing syncs until one was played.
- **Pictures** (screenshots, Translate screen, live translation) are taken with `drawHierarchy` from the core's view. `.ci/tests/metal_picture.swift`
  proves on a simulator that this sees a Metal layer and not the menu over it.
- **Game speed** (`HKSetSpeed`), **session recap** (the player posts `HinokiSwitchRate` once a second; no hitches are counted), clips.
- **Motion**: the core wants x right, y up on the screen, z out of it, flat is (0, 0, -1): derived from `sdl_driver.cpp` and Eden's Android app, which
  agree. A controller's acceleration was passed on with the wrong axes. The phone's own sensors can be used (Phone motion, off by default).
- Also new: remove a game from the library, compatibility reports, title ID and size on the information page.
- A damaged .nsp in the updates folder asked for gigabytes (`PartitionFilesystem` trusted its header) and iOS would have closed Hinoki: checked now.
- UI preview has the Switch game page, updates and DLC, cheats and the quick menu (`switch*`, `menu:switch`).
- Tests: `.ci/tests/switch_content.swift` (files, cheats, saves, cloud) and two runs in `.ci/eden-test/run.sh` (addons, percent).

### 2.37 Vita3K-Plus 1.5, diagonals, Uncharted on Metal (2 January 2027)

Reported on Discord after 3.0: diagonals don't work on the touch controls (Street Fighter X Tekken), and
Uncharted's textures are wrong on Metal.

- **Diagonals.** The dead zone step clamped the squared push back to a length of 1, so a full diagonal was
  about 70 %. `StickShape.swift` measures the larger axis for a squared push. The four arrows could not give a
  diagonal with one thumb either: `DPadRoll` (`TouchControls.swift`) lets a thumb roll over them and takes taps
  between two. Positions are unchanged. Test: `.ci/tests/stick_shape.swift`.
- **Metal: three things only Vulkan did** (`renderer/src/metal/surface.mm`, `surface_cast.h`): a render target
  read as a texture of another texel size (casts), a depth buffer sampled as a texture, and a render target whose
  memory the game wrote again is no longer used as the texture. Test on the Mac's GPU:
  `.ci/tests/surface_cast.mm`. That this is Uncharted's bug is read from the code; **nobody has tried it yet**.
- **From Vita3K-Plus 1.5** (`plus/all-enhancements` up to `b5be59368`, 1 January 2027): God Eater 2 (stale JIT code
  after late variable binding), Deus Ex (sign test), Leo's Fortune (block alignment), Sly Cooper (ATRAC9 sample
  count), My Singing Monsters (C10, clock, dialog text), Most Wanted (pass type), Resogun (partial logic, I8MAD
  saturation), Minecraft (full-precision texture coordinates), ModNation (X8U24 read as integers), register packing
  that leaves the other half alone, racks of the size the firmware gives (they live in memory of ours;
  **`sizeof(Rack)` must not change, save states check it**), an invalid ATRAC9 configuration, plugin module names.
- **From upstream:** VMAD2's predicate, arrays in `sceGxmSetUniformDataF`, YUV422 byte order, audio that catches up
  after a late wake-up, deferred contexts' uniforms, NP contexts (LittleBigPlanet), and smaller ones.
- **Saves:** a file is written through a copy (the host refuses to read from a page the renderer protects), a read
  that meets such a page goes on, a save that did not reach the disk whole is an error for the game, and the save
  dialog fills in the details of the chosen slot.
- **Shader translator:** `.ci/tests/shader_fuzz` feeds it random instructions. 6000 programs: 652 crashes and 453
  invalid shaders before, none now. Run it after each change in `vita3k/shader`. The add operand of I8MAD never used
  its selectors (upstream and Plus have the same bug): if a game's colours changed in this build, look there first.
- Shader cache version 27: shaders are made again once.
- **Not taken from Plus:** everything for Mali, Adreno and Turnip, the rewrites of its surface cache (Killzone's haze
  when upscaled, Fate/EXTELLA), the event flag rescue for Resident Evil Revelations 2, the JIT warm-up, GT3's base
  vertex, hashing of big textures, `sdslot.dat` (`27898de04`: it changes how save slots are stored, so it needs its
  own test with cloud saves), Gundam Seed and Ninja Gaiden's hair (they repair bookkeeping only Plus has).
- Local check in seconds: fetch the submodules and run clang with `-std=c++23 -D__cpp_concepts=202002L
  -fsyntax-only` and the include folders (see the fuzz test's CMakeLists). CI's format check needs clang-format 22.

## 3. New lessons (do not repeat)

- **nx-hbmenu does not use the GPU.** The rounds of 2.24 and 2.25 tested starting, closing and the display, not one
  draw. `.ci/eden-test` runs ftpd (deko3d), NX-Shell and JKSV (OpenGL) now.
- **Test the theory before the fix**: a counter that was wrong "proved" the first theory of 2.26.
- **Never send a Switch build that the "Switch core" workflow has not passed.** It is the only test here that
  runs on Apple's system. Linux hid every bug of 2.25, AddressSanitizer included.
- **Raising a thread's priority changes who wins races** that were always there.
- **Test closing with what a real game has**: the first test loop had no library attached and passed 20 rounds
  over a crash every player hit. libstdc++ also hides locking a destroyed mutex; libc++ on iOS throws.
- **"Found by reading" is a guess** until something reproduces it. Say so to the owner.
- **A second SDL in the process is not harmless.** It touches the app's views and controllers when it starts
  and stops. Anything linked into the Switch core that has an iOS backend deserves a look.
- **A diagnostic can cause the stutter it looks for**: no `vm_region` walks while a game runs.
- **A custom game config silently disables that game's fix line.** Anything Hinoki writes on its own must go
  through `v3k_set_game_setting_over_fix`, and any logic reading "what the game ran with" must read the running
  config, not the saved one.
- **Don't hold a lock while joining a thread whose callbacks take it** (3DS online deadlock).
- **`viewDidAppear` runs after every sheet dismissal**: one-time session hooks need a guard.
- **Removing every NotificationCenter observer of SDL's view controller crashes Core Animation**; remove only what
  you added/need.
- **MoltenVK acquire races its own present thread**: keep the present-fence wait in `screen_renderer.cpp`.
- **RemoteIO can request 0 frames**: never divide by the frame count in the 3DS audio path.
- **Mod zips wrap folders and change case**: match by path suffix, case-insensitive.
- **Alerts presented on the library are invisible under the game page sheet**: present from the topmost controller.
- **GraphQL `gh` commands are refused here**: use `gh api` REST routes.
- **CI clang-format is 22, local is 18**: avoid multi-line continuations whose wrapping differs.
- **`LOG_WARN` doesn't exist in Azahar** (use `LOG_WARNING`); `apply.py` `edit()` anchors must match exactly once
  and in patch order (2k2 after 2g).
- **I told the owner the recovery would turn High accuracy off for Rayman before it actually could** (the fix flag
  excluded it). Verify the code path end to end before describing behaviour.

## 4. Suggested next steps

1. Wait for the owner's device results on 2.0.1: JIT on his iPhone 16 (TXM → `universal.js`), the 3DS features
   (online room, TV mode, rewind), and whatever the other user reports for Spider-Man/Rayman.
2. Watch iOS 15 reports; any crash there is probably an API without a stand-in or a vcpkg library.
3. If Rayman still looks wrong with High accuracy, get a log: compare `Game settings:` (is high accuracy on?) and look
   for failed pipelines. Don't stack guesses.
4. Ask the owner what to do with `docs-2.0` (README/FAQ for 2.0 are still only there).
5. More features only when he asks; his last stated priorities were 3DS polish, steadier performance, fewer hitches.

---

# Part B: reference from the 4 Dec handoff (still valid unless Part A says otherwise)

Notes on staleness: the deployment target is now **15.0** (Part B says 16.0); "the next release is 2.0" is history;
the owner is "the owner" (ignore any name in older text). Controller skins never existed.

## 1. Owner and rules (fixed, do not break)

- **Who:** the owner (GitHub `oledz-i`). Direct, gets frustrated by repeated failures on the same game
  (Madden NFL 13 especially). Short reports: what was wrong, what changed, what's still unknown,
  what log to send. Be honest about **CI-verified vs untested on a device**; never claim something
  works on the phone without a log that shows it.
- **When he mentions a "cool idea"**, treat it as a quick question: a short answer, not a project,
  unless he says to build it.
- **When he asks for a plan only** ("don't commit any code"), don't commit; report the plan.
- **He wants real fixes**, not diagnostics-only changes, and wants big work checked and polished
  before it's reported done.
- **Never send his email address anywhere.** Don't ask him to paste secrets (tokens etc.) in chat.
- Bundle ID stays `org.vita3k.ios`. Plain unsigned IPA from GitHub Actions. No TrollStore build.
- **Never release without his explicit OK.** Pushing to `main` builds a test IPA; that's fine.
- **"No new runs"** means the commit message carries `[skip ci]`.
- Release notes never name games. Public docs (website, README) never tell players to grab test
  builds: players get releases only.
- **Landscape Vita touch layout stays untouched.** Portrait has its own layout. Xbox controller theme
  uses letters. Leave PS Vita LiveAreas alone (the art picker is 3DS-only).
- Don't break games that work (Uncharted is the usual canary).
- **Credits** (README and in-app): Vita3K, Azahar (3DS), Tsubomi by 125hz, MrBouza (PRs #1 to #6, the
  16 MB JIT fix), MeloNX by Stossy11 (RAM helper idea, JIT links), Vita3K-Plus by nckstwrt,
  Vita3K Enhanced (Unofficial) by mohawku-bit (save states, on `docs-2.0` until release), xdelta3,
  XZ, 7-Zip/LZMA SDK, zstd, dynarmic/oaknut, MoltenVK, SDL. StikDebug and LiveContainer are not credited.
- **Commits/PRs:** no bare `@name`; end commit messages with the attribution lines your own session
  gives you.
- Decided against: Nintendo DS, Switch. Hinoki is PS Vita + 3DS.

### Releasing (only after his OK)

```
gh workflow run ios.yml -R oledz-i/Hinoki -f release=2.0 -f notes="..."
```

The run builds `Hinoki-<version>.ipa`, makes the GitHub release, and updates
`dist/altstore/source.json`. Never cancel a release run part-way (an earlier cancel deleted the IPA).
If you can't edit a release through the API (403), give him the text instead of re-running.

---

## 2. The 2.0 work in detail

### 2.1 Save states (PS Vita)

**Design: cold restore.** Loading never touches a running game. The game is launched again, its
modules load, and instead of `run_app` the state is put back and its threads are let go. Saving stops
every guest thread at a point where it can be resumed: either before its next guest instruction, or
blocked in a kernel call, which is **made again** on restore (the RPCS3 approach). Condvar waits get a
special resume (`Condvar::resume_wait`). Host C++ objects that games keep in guest memory (GXM contexts,
render targets, sync objects, shader patchers/programs, fibers, NGS systems/racks/voices) are rebuilt
with placement-new over their stale guest bytes.

Groundwork: Vita3K Enhanced (Unofficial) by mohawku-bit (GPL-2.0, an older kernel, warm restore, often
failed its GXM identity check). Taken from it: the inventory of host objects in guest memory, stopping
at a frame boundary, the NGS payload for player/ATRAC9/envelope. The format is PPSSPP-style sections.

**File:** `Documents/savestates/<TITLEID>/slotN.hnkstate` (1 to 6), `undo.hnkstate` (slot 0, "Undo
load", written before every in-game load), thumbnail at `<file>.png`. Format: `HNKSTATE` v1 header
(title id, title, app version, self path, build, time) then zstd chunks `META`, `MEMORY` (8 MiB
pieces), `END`. A load checks title id, app version and self path.

**Save flow** (`vita3k/savestate/src/savestate.cpp`, `save()`): dump the screen for the thumbnail;
un-pause the game (the game menu paused it); then up to **4 tries** of:
1. arm the frame boundary: the thread calling `sceGxmEndScene` parks (1.5 s max);
2. wait for the display queue to drain (1 s). **Vblanks keep running here.**
3. hold every thread (`set_snapshot_hold(true,false)`), wait for all to reach a safe point (3 s);
4. `renderer::finish`;
5. set `kernel.snapshot_active` (this stops the vblank thread) and freeze; check `gxm_ready` and
   `modules_ready`. A transient refusal (frame being shown, scene drawing, audio updating, shader
   compiling, thread busy) lets the game run 50 to 200 ms and tries again; a real one (video, dialog,
   network) fails at once with the reason.

Then: record wake counts, release read protections (GPU-only surfaces written back), write meta
(main thread id, memory layout, kernel `KERN`, GXM, modules `MODS` incl. NGS) and memory to `.tmp`,
check that no thread woke meanwhile, rename, write the PNG. The `Release` RAII object puts the pause
state back however `save()` ends.

**The bug fixed in `1696ed54a`:** `snapshot_active` used to be set at the very start of `save()`. It
stops the vblank thread (`display/src/display.cpp`), so any game whose display callback waits for a
vblank never finished showing its frame, and every save failed with "a frame is still being shown"
(Gravity Rush, Danganronpa: Ultra Despair Girls). Also, "the game is in an ad hoc session" was raised
for every game that calls `sceNetCtlInit` (it starts an idle ad hoc thread); now only
`adhocCondVarReady` or a non-disconnected `adhocState` counts, and after a load
`modules_snapshot::parts::netctl_restart` starts that thread again.

**Restore flow** (`savestate::restore`): during `load_and_run` (session controller) when
`AppLaunchRequest::restore_state_path` is set, after the render thread starts: apply the memory layout,
stream memory back, `kernel.load_snapshot`, `modules_load`, `gxm_load`, `start_sync_thread`, release.

**Where the parts are:**
- `vita3k/util/include/util/state_stream.h`: `state::Writer`/`Reader`, sections (tag, version, length).
- `vita3k/kernel/`: `thread_state.h`/`thread.cpp` (holds, `SnapshotPoint`, wake counts, restore
  constructor, `wait()` honours hold/freeze), `src/snapshot.cpp` (KERN section), sync primitives'
  `save_snapshot`/`load_snapshot`, `Callback` notifications, `KernelObjects::all()`.
- `vita3k/mem/src/snapshot.cpp` (`mem_snapshot`): layout, page-table-aware reads/writes, protections.
- `vita3k/modules/SceGxm/SceGxm.cpp` (bottom): `modules_snapshot::gxm_*`; registries in `gxm/state.h`.
- `vita3k/modules/snapshot.cpp`: `modules_ready/save/load` (sysmem, fiber, audiodec, videodec,
  sharedfb, mjpeg, io, audio ports, display, input, net, NGS). Each module's own part sits in its file.
- `vita3k/ngs/src/snapshot.cpp`: NGS (systems, racks, voices; decoders rebuilt from logical state;
  refuses if `sizeof` of System/Rack/Voice/Patch differs from the saving build).
- `vita3k/io/src/io.cpp`: `io_snapshot_save/load` (files reopened without TRUNC/CREAT, then seek).
- iOS: `ios/ui/SaveStates.swift` (sheet in Vita style, rows, Library section), quick-menu tiles in
  `TouchControls.swift`, bridge `v3k_savestate_*` in `ios/bridge/vita3k_bridge.cpp`, pending
  restore/relaunch in `ios_platform.mm`, `main_ios.cpp` passes the path.

**Still refused (by design, for now):** a playing video (AvPlayer), open sockets/epolls, an ad hoc
session, an open common dialog or IME, deferred GXM contexts with recorded command lists, a message
pipe mid-transfer.

**Known gaps:** with surface sync off, GPU-only surfaces aren't in memory (a render-to-texture may be
stale for a frame after a load); directory read positions reset; audio ports reopen (a short gap).
States from another build may fail (struct sizes, section versions). **Everything here is untested on
a device beyond "saving refused" in `5a54905`.**

Log lines to look for: `Save state: try N: ...` (a transient refusal and retry), `Save state: can't
save now: ...`, `Save state: saved ... in N ms`, and the restore error shown in the session message.

### 2.2 Frame generation

`FrameGenerator` (`renderer/src/vulkan/frame_generation.cpp`): for a ~30 FPS game, an in-between frame
is made from the two latest frames (block-matching motion on a quarter-size luma copy, coarse then
fine, smoothed; pixels moved halfway; untrusted areas fall back to the newer frame) and shown halfway
between them; the real frame waits half a frame (`present_not_before`). Only with V-Sync, not in TV
low-latency mode, not under overlays. Per game: Swift `FrameGeneration` in `GameSettingsView.swift` (UserDefaults `v3k.frameGen.<TID>`), applied with `v3k_set_frame_generation`; toggle in the game menu.

`1696ed54a` (untested) made it steady:
- **Hysteresis** in `new_frame()`: on after 4 game frames at a 22 to 66 ms pace, off only after 20
  outside it; once on, every frame gets an in-between frame unless it came less than 0.4× the pace
  after the previous one. The pace average clamps outliers so one hitch barely moves it.
- **Heat:** it used to stop whenever `thermal::should_step_down()` (phone merely "fair"), which flipped
  it on and off. Now `phone_runs_hot()` in `renderer.cpp`: "serious" (with Keep cool) or Low Power
  Mode, and it stays "hot" until 30 s after that ends.
- HUD (`ios/ui/PerformanceHUD.swift`) always shows a frame-generation line while it's enabled ("+N
  generated" or "Frame generation: waiting"), so the box doesn't jump.
- Hint toast after a minute at a steady 30 FPS (`TouchControls.swift`, `checkFrameGenerationHint`).

If it still flickers: check the log for "The phone is warming up" lines and the HUD line. Next levers:
a minimum on-time, or generating at a fixed 2× cadence locked to vblanks.

### 2.3 MetalFX

Two queues, ordered by a timeline semaphore exported as an `MTLSharedEvent`:
Vulkan copies the frame into `input` and signals N → Metal (`metalfx_metal.mm`, own `MTLCommandQueue`)
waits N, runs `MTLFXSpatialScaler` `input`→`output`, signals N+1 → Vulkan's present submit waits N+1
(compute, transfer and fragment stages), **sharpens `output` with FSR's RCAS** (`fsr_filter_rcas.comp`,
sharpness 0.3 stops; new in `1696ed54a`) into `sharpened`, and blits it to the swapchain.
Metal code must stay in its own `.mm` (Apple's MacTypes `Ptr` clashes with the emulator's) and
`metalfx_metal.h` must be included **after** the vkutil/Vulkan headers (beta extensions).
Heat: MetalFX now steps down to Bilinear only when the phone is hot; heavier filters (FSR, Bicubic,
FXAA, SMAA) still step down when warm, and every filter comes back only after 45 s of cool
(`ScreenRenderer::follow_thermal_filter(warm, hot)`). Log: `MetalFX: WxH -> WxH`.

---

## 3. Build, CI, release, local checks

- **Workflows** (`.github/workflows/`): `ios.yml` (IPA), `ui-preview.yml` (builds the Swift UI and
  takes screenshots: it catches Swift errors fastest), `format.yml` (clang-format 22), `site.yml`
  (website on GitHub Pages), `worker.yml` (reports service), CodeQL, c-cpp, labeler, qt-ts.
- `ios.yml` runs on pushes to `main` except `**.md`, `dist/altstore/**`, `dist/readme/**`,
  `dist/game-fixes.txt`, `dist/mods.json`, `site/**`, `.ci/site/**`, issue templates.
- Watch a commit: `gh run list -R oledz-i/Hinoki -c $(git rev-parse HEAD)`.
  Errors: `gh run view <id> -R oledz-i/Hinoki --log-failed | grep -E "error:"`.
  A macOS runner that never starts: `gh run rerun <id> -R oledz-i/Hinoki`.
- **Swift 6 strict concurrency** is on: anything touching `@MainActor` state from a nonisolated context
  fails `ui-preview` and `iOS` (that broke the first save-state build).
- **No Mac.** Compile-check C++ locally with clang 18 `-fsyntax-only` and the repo's include paths
  (`-std=c++23 -D__cpp_concepts=202002L -DVITA3K_PLATFORM_IOS=1`, plus external includes: fmt,
  spdlog, VulkanMemoryAllocator-Hpp and its Vulkan-Headers, boost, tracy, xxHash, stb, concurrentqueue,
  ddspp, dynarmic). Initialise the submodules VulkanMemoryAllocator-Hpp, concurrentqueue, tracy, ddspp
  and xxHash first. Known Linux-only noise: `io/types.h` `st_atime` errors, and Apple QoS types in
  `util/thermal.h`. For `__APPLE__` files, empty stub headers for `AvailabilityMacros.h`,
  `TargetConditionals.h` and `mach/mach.h` are enough.
- Format with clang-format 18 locally; CI uses 22 (write `T x{}`, not `T x {}`).
- **Translations:** 7 languages in `vita3k/ios/localization/*.lproj/Localizable.strings` (de, es, fr,
  it, ja, pt-BR, zh-Hans; en is the key). Every new user-facing string gets all 7. Swift uses `L("...")`
  or `LocalizedStringKey`. Guide for human translators: `TRANSLATING.md`.
- Deployment target iOS 15.0 since 6 Dec (15 and 16 experimental). MoltenVK 1.4.1 static.

---


# Background (older notes, still accurate unless a section above says otherwise)

Older notes call the project "Vita3KiOS"/"Vita3K-iOS" and the IPA `Vita3KiOS-X.Y.Z.ipa`: it is now
Hinoki (`oledz-i/Hinoki`, `Hinoki-X.Y.Z.ipa`). The owner also runs Hinoki inside LiveContainer
(sometimes Strata) with StikDebug for JIT; the iPhone 16 is `iPhone17,3`, A18 GPU, iOS 26.5.2.

## 3. Where things are

### iOS app (`vita3k/ios/`)
- **`main_ios.cpp`:**
  - App entry and the per-game session loop.
  - Watchdog thread: memory/frame log every 10 s, notes "phone hot", force-exits 20 s after Quit
    without writing a crash report.
  - Device-lost handling.
  - Portrait unlock.
  - Pause API: `v3k_set_game_paused`, `v3k_game_paused_by_user`.
  - MoltenVK env vars.
  - Sets `thermal::keep_cool`.
- **`ios_platform.{h,mm}`:**
  - Background tracking.
  - Thermal state observer, which sets `thermal::phone_is_hot`.
  - `keep_cool_enabled`, `portrait_mode_enabled`, `interface_rotation`.
  - Save to Photos.
  - SDL scene-delegate swizzles (launch links `vita3k://`, quick actions, "Open in Vita3K" imports).
- `ios_session.cpp`: logging init, etc.
- `crash_report.cpp`: signal/terminate handlers. Writes `crash-report.txt`; the previous one is kept
  as `last-crash-report.txt`.
- **`jit/ios_jit.cpp`:**
  - JIT region pool: `IOS_JIT_POOL_TARGET = 64` regions × 16 MiB, prepared in one StikDebug request
    at launch.
  - When the pool runs out, `create_thread` fails and the game gets `SCE_KERNEL_ERROR_NO_MEMORY`.
    The app does not crash.
- `patches/0001-oaknut-ios-rwx-jit.patch`: oaknut patch for the JIT region pool. Editing it means
  fixing hunk line counts.
- `game_extras.{h,cpp}`: screenshot, rear touchpad, motion rotation, `v3k_set_portrait_top`.
- `cheats.cpp`: cheats.
- **`bridge/vita3k_bridge.{cpp,h}`:**
  - C API used by Swift: settings JSON and setters, per-game settings, game fixes, compat DB, the
    problem-report zip, session messages, launch/import requests.
  - Per-game setters live in `v3k_set_game_setting`; global ones in `v3k_set_setting_bool/string`.
- `controls/virtual_pad.{h,cpp}`: virtual gamepad, the quit request (steady clock, *not*
  SDL_GetTicks) and pause declarations.
- **`ui/*.swift`** (SwiftUI and UIKit):
  - `LibraryView`, `LibraryModel`, `LibraryHost`: library, launch, imports, quick actions,
    migrations.
  - `SettingsView`, `GameSettingsView`: settings screens.
  - `TouchControls.swift`: on-screen controls, game menu, pause button and Paused banner, layout
    editor, `PortraitMode`, `ControlsViewController`.
  - `PerformanceHUD.swift`: FPS / RAM / thermal overlay.
  - `MenuMusic`, `AnimatedBackground`.
  - The Swift↔C bridging header is `ui/Vita3K-Bridging-Header.h`.
- `Info.plist.in`:
  - Photo and motion usage strings.
  - URL scheme `vita3k`.
  - Document types: vpk, pkg, pup, zip (as Alternate).
- **`ios_target.cmake`:** sources, frameworks and the deployment target. New iOS files must be added
  here.

### Emulator core changes that matter on iOS
- **`app/src/app_init.cpp`:**
  - Game fixes: `DEFAULT_GAME_FIXES`, `find_game_fix`, `apply_fix_setting`,
    `apply_builtin_game_fixes`.
  - `apply_required_game_settings`, which applies even with custom settings: Madden async shaders
    on, Madden CPU optimisations on, FSR → Bilinear.
  - Shutdown sequence with timing logs.
  - The "Game settings:" log line.
- **`renderer/src/vulkan/`:**
  - `renderer.cpp`:
    - MoltenVK layer settings: full image view swizzle, resume lost device, async queue submits,
      concurrent compilation, fast math (precise via `V3K_PRECISE_SHADER_MATH=1`).
    - **Semaphore style 0** (single queue) and **shader compression LZFSE**.
    - Memory mapping methods and `map_memory`.
  - `screen_renderer.cpp`: swapchain, 1 s acquire and fence timeouts on Apple, semaphores renewed on
    rebuild.
  - `context.cpp`: the frame fence waits are abortable.
  - `pipeline_cache.cpp`:
    - Async compile workers (≥4 on iOS).
    - `failed_pipeline()` marker when Metal refuses a pipeline; its draws are skipped.
    - Damaged cache files are deleted.
    - The cache is not saved after device lost.
    - Atomic tmp+rename save.
    - Metal vertex layout helpers.
  - `scene.cpp`: triangle fans → lists, odd-stride restride/repack, vertex layout diagnostics.
  - `device_lost.h` (`renderer/include/renderer/vulkan/`):
    - `tolerate_device_lost` catches `vk::DeviceLostError` on Apple.
    - `count_device_lost`; after 20 errors the game is closed through a callback.
    - Include it via `vkutil.h`, never `vulkan.hpp` directly.
- **`renderer/src/batch.cpp`:**
  - The render loop.
  - The precompile progress bar is throttled to 30 fps.
  - **While paused, no GPU work at all.** iOS kills apps that use the GPU in the background.
- `renderer/include/renderer/display_layout.h`: `tall_window_top`, `tall_window_y`, `can_stretch`
  for portrait.
- **`mem/src/mem.cpp`:**
  - Write-protection tracking. Host pages are **16 KiB on Apple silicon**.
  - `align_to_page`; `release_host_page`, which notifies the segments sharing a page that has to be
    unprotected.
  - External mappings for page-table mode.
- **`kernel/src/kernel.cpp`:**
  - Guest threads use `thermal::game_thread_qos()`.
  - `process_exit` waits 5 s then leaves stuck threads (iOS).
  - Upstream fix: threads created during exit also end.
- `util/include/util/thermal.h`: `keep_cool`, `phone_is_hot`, `game_thread_qos`, `follow_render_qos`.
- `dist/game-fixes.txt`: the downloadable fixes list (format explained in its header). It is cached at
  `cache_path/game-fixes.txt`; `DEFAULT_GAME_FIXES` is the offline fallback.

---

## 4. How features work

### Game fixes
- **Built-ins:** `apply_builtin_game_fixes` applies them only when the game has **no** custom config.
  The downloaded list then overrides them. Games with custom settings get a "Use recommended
  settings" button (`v3k_apply_game_fix`). The label says "applied" when the settings already match
  (`matches` in `v3k_game_fix_json`).
- **Keys:**
  - On/off keys: memory-mapping, native-buffer, surface-sync, high-accuracy, async-shaders,
    texture-cache, shader-cache, fps-hack, cpu-opt, v-sync, stretch, fast-cpu.
  - Valued keys: resolution=X, screen-filter=Name.
  - `fast-cpu` is read on the Swift side per game (`v3k_game_fix_flag`).
- **Current fixes:**
  - Gravity Rush PCSA00011/PCSF00024: surface sync on (fixes the over-bright bloom; Vita3K
    compatibility issue #177).
  - Persona 4 Golden PCSE00120/PCSB00245: memory mapping off. It fixed vertex spikes; the owner found
    this.
  - Madden NFL 13 PCSE00084: mapping on (double buffer), surface sync off, async shaders on, Fast CPU
    off.
  - Disgaea 3: JIT pool raised from 32 to 48.

### Memory mapping and Native buffer
- Methods: `disabled`, `double-buffer` (default), `page-table`. `external-host` is refused on iOS
  because the host pointer alignment is 16K > 4K. Android's `native-buffer` doesn't exist on iOS.
- **"Native buffer"** in the UI = Vita3K's **page-table** mapping (`memory_mapping: page-table`):
  - CPU and GPU share pages. The CPU goes through a page table (a bit slower; no fastmem).
  - With CPU optimisations off, dynarmic gets no page table at all and every access is a callback
    (very slow).
  - The mapped buffer is a dedicated VMA allocation, placed at the same offset within a 16K host page
    as the guest address (fix in 6365ba1f).
- Surface sync needs memory mapping on Vulkan.
- When the GPU fails 20 times (device lost) the game is closed. On the next run the app turns
  background shaders on, or turns mapping off unless the game's fix needs it.

### Portrait mode (`v3k.portraitMode`, default on)
- Games boot in landscape. `main_ios` `on_frame` unlocks portrait 2 s after the first game frame
  (`SDL_HINT_ORIENTATIONS` + `v3k_set_portrait_unlocked`), and turns to portrait at once if the phone
  is upright.
- Why: booting upright stalled the GPU for ~5 s, then device lost (Madden, P4G). Rotating during play
  works. Root cause not found.
- The game picture sits at the top (`v3k_set_portrait_top` from `layoutPortrait`). The controls get
  the bottom, with a separate placements key `v3k.touchLayout.portrait`.

### Last build (ab84ea4f)
- **Memory mapping is one picker:** Double buffer / Native buffer (page-table) / Off.
  - Global setting key: `memory-mapping-mode` via `v3k_set_setting_string`.
  - Per-game: same key via `v3k_set_game_setting`.
  - JSON field: `mappingMode`.
  - Swift enum `MemoryMappingMode` in `GameSettingsView.swift`.
- **Background cache saves:** periodic pipeline cache saves run on a background thread
  (`save_pipeline_cache(true)`, `cache_save_thread`). Exit, background and cleanup saves still run
  synchronously after joining.
- **Texture cache:** `TextureCacheSize` is 2048 on iOS (1024 upstream).

### Pause (46fafde3)
- The top-bar pause button, and Pause/Resume in the game menu, use `v3k_set_game_paused(1, …)`.
- The game menu and the Quit prompt pause the game while open (`reason 2`). Each action calls
  `menuClosed()`. Quit unpauses, then requests exit.
- Pausing stops guest threads and audio, drops input, and `renderer.paused` makes the render loop
  sleep.

### Thermal ("Keep the phone cool", `v3k.keepCool`, default on)
- Guest threads run at QoS USER_INITIATED instead of USER_INTERACTIVE.
- When iOS thermal state is serious or critical, the render loop, GPU-wait thread, vblank and display
  thread step down to USER_INITIATED.

### Other UI features already shipped
- **Library:** compatibility badges (Vita3K compat DB, downloaded daily), quick actions, Add to Home
  Screen links (`vita3k://`), Open in Vita3K for vpk/pkg/zip.
- **Settings:** Report a problem (zip of logs, crash reports, device info and custom configs),
  system language and confirm button, shader/texture options, surface sync (off by default; a
  migration flag turns it back off).
- **Game menu:** screenshots to Photos, rear touchpad toggle, layout editor (drag/pinch),
  show/hide controls.
- **Per game:** precise shader math.
- Performance HUD.
- **FSR is not offered:** the swapchain isn't an RGBA8 storage image. Stale FSR settings are shown
  and run as Bilinear.

---

## 5. Lessons learned (do not repeat)

- **Copying every vertex stream on the CPU** (full Metal repack, b525ade) broke Persona 4 Golden's
  3D: it reads GPU-written data through mapping. It was reverted. Only odd-stride streams are
  realigned now (`metal_stream_layout`: repack only if stride%4≠0 and some offset%4≠0).
- **Surface sync on by default** crashed Madden at boot (memory access storm) and blacked out the
  field. It was reverted to off.
- **Precise shader math** did not fix Gravity Rush; surface sync did.
- Metal has no triangle fans: they are expanded to lists. Vertex strides must be multiples of 4.
- **Unbounded GPU waits** (acquire, fences) froze games and blocked Quit. They are now 1 s steps on
  Apple.
- **SDL_GetTicks restarts when SDL re-initialises.** The Quit watchdog used it and killed the app
  after every clean exit. It now uses the steady clock.
- **The pipeline cache saved after a device lost** was rejected on every later boot
  (`createPipelineCache: ErrorInitializationFailed`), and the game crashed at boot.
  - Now caught: a damaged file is deleted.
  - The cache is not saved after GPU errors.
  - Writes are atomic.
- **vulkan-hpp throws** from `createGraphicsPipeline` when Metal refuses a shader (One Piece Burning
  Blood). Uncaught on a compile thread it aborted the app. It is now caught and the draws are
  skipped.
- **The precompile progress bar drew a frame per shader** (hundreds of presents per second at boot).
  It is throttled to 30 fps.
- **The renderer kept drawing while paused** and in the background. iOS kills background GPU users
  ("crashes when you leave for a bit"). It is now fully idle when paused.
- **16 KiB host pages** break any code assuming 4 KiB `mprotect` granularity. Protections must be
  host-page aligned, and page-table buffers must be host-page congruent. Look for
  "Unhandled/Write to a protected host page" in logs.
- **`include <vulkan.hpp>` directly** (without vkutil's defines) broke designated initializers.
- **iOS-only APIs** in shared code were declared Android-only (`set_rear_touchscreen`,
  `set_display_rotation`). Extend those `#if`s to `VITA3K_PLATFORM_IOS`.

---

## 6. Open issues (most important first)

1. **Madden NFL 13 (PCSE00084):**
   - Vita3K's compatibility list rates it **"In game −", graphics bug** (compatibility issue #1328),
     including on PC.
   - Seen on iOS:
     - Faces and bodies break up without memory mapping.
     - Stray giant triangles in menus and black/missing stadium stands. The last log used Native
       buffer and had 101 unhandled protect faults; fixed in 6365ba1f but **untested on a device**.
     - Earlier, 5 s GPU hangs at boot. Two causes: shaders compiled before drawing (now forced
       async), and booting upright (now boots landscape).
     - The owner's per-game config had CPU optimisations off, giving ~21 FPS. Now forced on.
   - **Next step:** get logs with Native buffer on and off from this build and compare.
2. **Booting a game upright stalls the GPU.** It is worked around by landscape boot; the root cause is
   unknown. It is not semaphores (single-queue style didn't fix it) and not the swapchain rebuild.
   Candidates: something in the first frames with a portrait swapchain, or the precompile overlay in
   portrait.
3. **Persona 4 Golden:**
   - The street/ground renders white in a rainy "Early Morning" scene. Suggested test: per-game
     Precise shader math. Unconfirmed.
   - The hang on the way to school was really the rotation freeze (fixed).
4. **One Piece Burning Blood (PCSE00808):** Metal rejects a shader. It no longer crashes (draws
   skipped), but the cause needs a `vita3k.log`, which names the shader hashes.
5. **Street Fighter X Tekken:** a user on iOS 27 / iPhone 12 crashed earlier (device lost path).
   It is mitigated, unverified.
6. **RAM:** ~2.2–2.6 GB in play. The JIT pool reserves 768 MiB of address space. A possible future
   option is `madvise` on returned JIT regions, but it is risky with StikDebug-prepared memory.
7. **Thermals:** "Serious" in Persona and Madden even after Keep cool. Further levers: frame pacing,
   fewer guest threads at high QoS, lower internal resolution when hot.
8. Madden: per the owner, Native buffer did not fix the deformed face skin (features in place, skin
   misplaced), and the stadium jumbotron is black.
   - Log ff430259 (Native buffer, build 6365ba1): the unhandled protect faults are gone.
   - 4592fec7 decodes texture offsets inside tiled/swizzled render targets correctly. They used the
     linear formula. The theory is that the face skin is a self-drawn atlas, but this is unconfirmed.
   - 4592fec7 also logs `Texture inside a ... render target` and `overlaps a render target but is
     not taken from it: <reason>`. Use those lines from the next Madden log to chase the face and the
     jumbotron.
   - Suggested owner test: Surface sync on for Madden. It crashed at boot before the 16K protection
     fixes; it may work now and is the usual fix for black render-to-texture.
9. Mortal Kombat 9: reported crashing, no log yet.
   - Dead or Alive 5 Plus (PCSE00235): `std::bad_alloc` in `oaknut::CodeBlock` because the JIT pool
     (then 32) was exhausted. The game had 37 threads at boot, on an iPhone16,2 with iOS 27.2 and
     build v1.0.0. The pool is now 64, and newer builds also turn pool exhaustion into
     `SCE_KERNEL_ERROR_NO_MEMORY` for the game instead of a crash.
   - Madden face ("melting putty") in log 122cc30c: no `Texture inside`/`not taken from it` lines, so
     it is most likely a geometry problem (vertex/bone data), not render-to-texture. Untested
     candidates: facial bones in a uniform buffer region, vertex attribute formats, and Metal fast
     math. Quick owner test: Precise shader math on. The jumbotron also never overlapped a render
     target in that log.
   - 48268c90: the surface sync + high accuracy crash was a write to unallocated guest memory
     (0xFF000A0C). On iOS that page now gets zeroed memory instead of crashing. Madden's
     recommended settings are now Native buffer + surface sync on + high accuracy off; the owner
     reports surface sync boots with Native buffer. The face is still not fixed.
   - b2e01e04: a best-guess face fix, "Accurate CPU" (`set_ios_accurate_cpu`,
     game-fix key `accurate-cpu=on`, on for Madden). Dynarmic runs without the IR optimisations
     ConstProp, GetSetElimination and MiscIROpt; block linking, the return stack buffer and fast
     dispatch stay. The theory is that the CPU-side face animation math is mis-optimised.
     - It did not fix the face, so `accurate-cpu=on` was removed from Madden's fix. The mode
       still exists for other games. The next suspects are uniform buffer bone ranges and vertex
       formats. Precise shader math
     and high accuracy were tried; the effect on the face was not reported.
   - Earlier: Madden crashes with surface sync on (SIGTRAP from the memory handler). Since 14dc39ed the crash
     report names the faulting address (read/write, guest address or "outside guest memory"). A
     crash report from the new build is needed.
10. Unverified on a device: the pause feature, portrait unlock flow, Native buffer fixes, darker
   controls (all from 3–4 Nov).

---

## 7. Reading a user log fast

- **First lines:** `Vita3K v0.2.1 1-<commit>` tells you the build; then `Device:` and `OS:`.
- **`Game settings: …`** tells you the effective per-game settings (resolution, filter, memory
  mapping, async shaders, surface sync, CPU optimisations, V-Sync).
- **`Launching <ID>` / `Game started` / `Shutting down game` / `exited with code`** mark session
  boundaries.
- **`Motion sensors: screen rotation 0°`** means the phone was upright; 90° means landscape.
- **`count_device_lost` / `The GPU keeps failing`** means the GPU failed (Metal timeout or fault).
  Check the ~5 s silence before it.
- **`Could not wait for fences`** means a frame did not finish within 1 s (GPU stall).
- **`Watchdog: … frames, phone hot`** shows memory left and the frame counter; 0 for long means
  frozen.
- **`Unhandled write protected` / `Write to a protected host page`** points to a write-tracking
  problem (stale textures and buffers).
- **`Metal vertex layout check` / `Realigning vertex attributes`** marks odd vertex formats.
  Attribute format numbers: U8=0, S8=1, U16=2, S16=3, U8N=4, S8N=5, U16N=6, S16N=7, F16=8, F32=9.
- **`The GPU driver could not build a pipeline`** means Metal refused a shader; the line names the
  hashes.
- **Crash reports:** the first line says the reason (signal or uncaught exception). The backtrace
  names the Vita3K function.

### Useful one-liners
```sh
grep -F -e "|E|" -e "|W|" -e "|C|" vita3k.log | grep -v "open_dir\|open_file\|io_error" | cut -c16- | sed 's/0x[0-9A-Fa-f]*/X/g' | sort | uniq -c | sort -rn | head -40
grep -n "Launching\|Game settings\|rotation\|device lost\|GPU keeps\|exited" vita3k.log
```

---

## 8. Upstream

- `git fetch upstream master`; `git log HEAD..upstream/master` shows what is new.
- Cherry-pick small fixes. aca188ee (threads created during exit) was taken.
- Last looked at: upstream 2 January 2027, Vita3K-Plus `b5be59368` (1 January 2027). Section 2.37 lists what was
  taken and what was left.
- Avoid the big CPU refactors (81085af7, d8329f2b) unless you can test.
- Vita3K's compatibility DB and issues live in `Vita3K/compatibility`. Issue 155 is P4G, 1328 is
  Madden, 177 is Gravity Rush.
