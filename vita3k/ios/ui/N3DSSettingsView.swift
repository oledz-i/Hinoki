// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

// Settings › Nintendo 3DS: the 3DS core's own settings, the player's keys, and a 3DS game's page.

import SwiftUI
import UniformTypeIdentifiers

struct N3DSKeysInfo: Codable {
    var aesKeys = false
    var ncch = false
    var ticket = false
    var seeds = 0
    var summary = ""
}

struct N3DSSettingsView: View {
    @EnvironmentObject var model: LibraryModel
    @State private var keys = N3DSKeysInfo()
    @State private var status = ""
    @State private var available = false
    @State private var picking = false
    @State private var builtInPicker = false
    @State private var message: String?
    @State private var confirmRemoveKeys = false
    @State private var values: [String: String] = [:]
    @AppStorage("n3ds.controlsOpacity") private var opacity = 0.9
    @AppStorage("n3ds.controlsScale") private var controlsScale = 1.0
    @AppStorage("n3ds.touchReach") private var touchReach = "near"
    @AppStorage("n3ds.floatingStick") private var floatingStick = true
    @State private var controlStyle = N3DSSettings.controlStyle
    @AppStorage("n3ds.adaptiveResolution") private var adaptiveResolution = false
    @AppStorage("n3ds.coolDown") private var coolDown = true
    @AppStorage("n3ds.ffSpeed") private var fastForwardSpeed = "200"
    @State private var landscapeLayout = N3DSSettings.landscapeLayout
    @State private var steamGridKey = N3DSArt.steamGridKey
    @AppStorage("n3ds.hideWithController") private var hideWithController = true
    @AppStorage("n3ds.haptics") private var haptics = true
    @AppStorage("n3ds.motion") private var motion = true
    @AppStorage("n3ds.padByLabel") private var padByLabel = false
    @AppStorage("n3ds.slideKeepsFirst") private var slideKeepsFirst = true
    @AppStorage("v3k.builtInPicker") private var preferBuiltInPicker = false

    var body: some View {
        Form {
            Section {
                LabeledRow("Core") {
                    Text(available ? status : "Not available")
                        .foregroundStyle(available ? Color.secondary : Color.orange)
                }
                if !available && !status.isEmpty {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("3DS games run on Azahar, built into Hinoki. Import .3ds, .cci, .cia (games, updates, DLC) or .3dsx homebrew with the + button, like PS Vita games. They show up on the home screen with their own icons.")
            }

            keysSection

            Section {
                NavigationLink {
                    XdeltaPatcherView(model: model)
                } label: {
                    Label("Patch a game file", systemImage: "bandage")
                }
            } footer: {
                Text("Applies a patch (xdelta, IPS, UPS or BPS: translations, restorations, enhanced versions) to the original game file, right on the phone, and checks the result. The patched file can go straight into the library.")
            }

            Section {
                Picker("Landscape layout", selection: Binding(get: { landscapeLayout }, set: {
                    landscapeLayout = $0
                    N3DSSettings.landscapeLayout = $0
                })) {
                    ForEach(N3DSSettings.landscapeLayouts.indices, id: \.self) { index in
                        Text(L(N3DSSettings.landscapeLayouts[index].1)).tag(N3DSSettings.landscapeLayouts[index].0)
                    }
                }
                Picker("Portrait layout", selection: text("portrait_layout_option")) {
                    Text("Top screen full width").tag("0")
                    Text("Original size").tag("2")
                }
                Toggle("Swap screens", isOn: flag("swap_screen"))
                NavigationLink {
                    N3DSScreenSizeView()
                } label: {
                    Label("Screen size", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                NavigationLink {
                    N3DSLayoutPresetsView()
                } label: {
                    Label("Share or import a layout", systemImage: "rectangle.2.swap")
                }
                if landscapeLayout == "2" {
                    VStack(alignment: .leading) {
                        Text("Large screen size: \(String(format: "%.1f", Double(current("large_screen_proportion")) ?? 4))×")
                        Slider(value: number("large_screen_proportion"), in: 1...6, step: 0.5)
                    }
                }
            } header: {
                Text("Screens")
            } footer: {
                Text("Big screen + small screen: the big screen sits between two columns of controls, the other small beside them; tap the small one (or ⇅) to swap. Side by side, controls below: both screens across the top with every control in a band underneath, nothing covered. Side by side at the top: both screens as large as the width allows, flush with the top. The overlay layouts are Azahar's, with the controls drawn over the screens. ⇅ swaps the screens in every layout.")
            }

            Section {
                Picker("Renderer", selection: text("graphics_api")) {
                    Text("Vulkan").tag("2")
                    Text("Metal (experimental)").tag("3")
                }
                Toggle(isOn: Binding(get: { current("metalfx_upscale") == "1" }, set: {
                    store("metalfx_upscale", $0 ? "1" : "0")
                    if $0 { store("graphics_api", "3") }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("MetalFX upscaling"))
                        Text(L("Apple's upscaler takes the screens from the internal resolution to your display's: set the internal resolution low (1× or 2×) for sharp, cool and fast. Uses the Metal renderer."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker(selection: Binding(get: { current("frame_generation") }, set: {
                    store("frame_generation", $0)
                    if $0 != "0" { store("graphics_api", "3") }
                })) {
                    Text(L("Off")).tag("0")
                    Text(L("Games below 40 FPS")).tag("1")
                    Text(UIScreen.main.maximumFramesPerSecond >= 100 ? L("Every game") : L("Every game below 60 FPS")).tag("2")
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Frame generation"))
                        Text(L("Makes a frame between each pair of the game's own: 30 FPS games look like 60, and 60 like 120 on ProMotion. Pauses by itself when the phone can't keep up. Needs iOS 26 and the Metal renderer."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(!N3DSFeatures.frameGeneration)
                if current("frame_generation") != "0" {
                    Picker(L("Frame generation quality"), selection: text("frame_generation_size")) {
                        Text(L("Adaptive")).tag("5")
                        Text(L("Full")).tag("0")
                        Text(L("Three quarters")).tag("4")
                        Text(L("Half")).tag("1")
                        Text(L("Quarter")).tag("3")
                    }
                }
                Picker("Internal resolution", selection: text("resolution_factor")) {
                    ForEach(1...10, id: \.self) { factor in
                        Text(N3DSResolution.label(factor)).tag(String(factor))
                    }
                }
                Picker("Texture filter", selection: text("texture_filter")) {
                    Text("None").tag("0")
                    Text("Anime4K").tag("1")
                    Text("Bicubic").tag("2")
                    Text("ScaleForce").tag("3")
                    Text("xBRZ").tag("4")
                    Text("MMPX").tag("5")
                }
                Picker(selection: text("render_3d")) {
                    Text(L("Off")).tag("0")
                    Text(L("Side by side (AR glasses, 3D TV)")).tag("2")
                    Text(L("Side by side, half width")).tag("1")
                    Text(L("Red-cyan glasses")).tag("3")
                    Text(L("Cardboard VR")).tag("6")
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Stereoscopic 3D"))
                        Text(L("Draws both eyes like the 3DS's 3D screen, for AR glasses (Xreal, Viture) or a 3D TV in side-by-side mode over a cable. Costs about twice the GPU work."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if current("render_3d") != "0" {
                    LabeledRow(L("3D depth")) {
                        Slider(value: number("factor_3d"), in: 0...100, step: 5).frame(maxWidth: 180)
                    }
                }
                if current("graphics_api") == "3" {
                    Toggle(isOn: flag("display_sync")) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Display sync"))
                            Text(L("Makes each frame in step with the screen's refreshes: no frame shown twice or skipped, and a steady 30 for games that run at 30. Metal renderer."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: flag("metal_fast")) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Fast shader math"))
                            Text(L("Faster lighting and shading on Apple GPUs. Turn off only if a game draws wrong (odd colours or lighting). Applies to the next game."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle("Smooth screen scaling", isOn: flag("filter_mode"))
                Toggle("Async shader compilation", isOn: flag("async_shader_compilation"))
                Toggle("Async presentation", isOn: flag("async_presentation"))
                Toggle("Keep compiled shaders", isOn: flag("use_disk_shader_cache"))
                Toggle("V-Sync", isOn: flag("use_vsync"))
                Toggle("Accurate shader multiplication", isOn: flag("shaders_accurate_mul"))
                Toggle("Custom textures", isOn: flag("custom_textures"))
                Button("Clear 3DS shader cache", role: .destructive) {
                    v3k_n3ds_clear_shader_cache()
                    message = "3DS shader cache cleared: games build their shaders again the next time."
                }
            } header: {
                Text("Graphics")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Renderer: Metal draws straight on Apple's GPU, without the Vulkan layer in between. Experimental, from Neroli. It applies to the next game you start.")
                    Text("2× looks sharp on a phone and 3× matches its screen; higher costs battery and heat, and is for a TV over AirPlay or a cable (9× is 4K). Async shader compilation avoids stutter the first time effects appear; async presentation shows frames on their own thread (smoother on older devices). Custom textures load from Documents/3DS/azahar/load/textures/<title ID>.")
                }
            }

            Section {
                HStack(spacing: 8) {
                    presetButton("Battery", "leaf.fill", resolution: "1")
                    presetButton("Balanced", "circle.lefthalf.filled", resolution: "2")
                    presetButton("Quality", "sparkles", resolution: "3")
                }
                .buttonStyle(.borderless)
                Toggle("Draw one eye only (no 3D)", isOn: flag("disable_right_eye_render"))
                Toggle("Match the screen's refresh", isOn: flag("match_display"))
                Toggle("Shader JIT", isOn: flag("use_shader_jit"))
                Toggle("Adaptive resolution", isOn: $adaptiveResolution)
                if adaptiveResolution {
                    Text("Uses your custom resolution as a ceiling. After sustained slowdown, steps down one level at a time and tests a higher level after 30 seconds at full speed. Your saved resolution stays the same.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Cool down when hot", isOn: $coolDown)
                Picker("Fast forward speed", selection: $fastForwardSpeed) {
                    Text("150%").tag("150")
                    Text("200%").tag("200")
                    Text("300%").tag("300")
                    Text("As fast as possible").tag("0")
                }
                Picker("Rewind", selection: text("rewind_interval")) {
                    Text("Off").tag("0")
                    Text("Every 10 seconds").tag("10")
                    Text("Every 20 seconds").tag("20")
                    Text("Every 30 seconds").tag("30")
                }
            } header: {
                Text("Performance and battery")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Battery: 1×, the coolest and longest-lasting. Balanced: 2×. Quality: 3× on newer phones. The phone has no 3D screen, so drawing one eye only is free speed. Match the screen's refresh: the 3DS draws 59.83 frames a second, the screen shows 60; running 0.3 percent faster gives every refresh a new frame instead of a small hitch every few seconds. Shader JIT: effects the GPU can't draw by itself are computed several times faster (applies at the next game start). Cool down when hot drops to 1× while iOS reports the phone as hot, then goes back. Fast forward: the » button in game, or click the right stick on a controller.")
                    Text("Rewind keeps the last six moments in memory (a minute or more back) and Rewind… in the game menu goes back to one. Each moment costs a few milliseconds and some memory; Hinoki skips one when memory is short. Off during online play.")
                }
            }

            Section {
                SecureField("SteamGridDB API key (optional)", text: Binding(get: { steamGridKey }, set: {
                    steamGridKey = $0
                    N3DSArt.steamGridKey = $0
                }))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Link("Get a free key at steamgriddb.com", destination: URL(string: "https://www.steamgriddb.com/profile/preferences/api")!)
                Button {
                    for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("n3ds.artTried.") {
                        UserDefaults.standard.removeObject(forKey: key)
                    }
                    model.fetch3DSArt()
                    message = "Looking for artwork in the background: it appears on the home screen as it arrives."
                } label: {
                    Label("Find missing artwork now", systemImage: "photo.badge.arrow.down")
                }
            } header: {
                Text("Artwork")
            } footer: {
                Text("3DS games get box art by themselves: from GameTDB (by the game's code), then libretro's 3DS set, then SteamGridDB if you add a key. To choose a different picture, open the game's LiveArea › Artwork. PS Vita games keep their own LiveAreas.")
            }

            Section {
                Toggle("New 3DS", isOn: flag("is_new_3ds"))
                Toggle(L("Camera"), isOn: flag("camera"))
                Toggle(L("Microphone"), isOn: flag("microphone"))
                Picker("Region", selection: text("region_value")) {
                    Text("Automatic").tag("-1")
                    Text("Japan").tag("0")
                    Text("USA").tag("1")
                    Text("Europe").tag("2")
                    Text("Australia").tag("3")
                    Text("China").tag("4")
                    Text("Korea").tag("5")
                    Text("Taiwan").tag("6")
                }
                Picker(L("System language"), selection: text("system_language")) {
                    Text(L("Automatic")).tag("-1")
                    ForEach(N3DSSettings.systemLanguages, id: \.0) { language in
                        Text(language.1).tag(language.0)
                    }
                }
                VStack(alignment: .leading) {
                    Text("CPU clock: \(current("cpu_clock_percentage"))%")
                    Slider(value: number("cpu_clock_percentage"), in: 25...200, step: 5)
                }
                Toggle("JIT (much faster)", isOn: flag("use_cpu_jit"))
                Toggle("Compress CIA installs", isOn: flag("compress_cia_installs"))
            } header: {
                Text("System")
            } footer: {
                Text("New 3DS mode adds the C-stick and ZL/ZR and runs New 3DS-only games. A lower CPU clock can speed up heavy games (some run too fast or glitch); higher fixes slowdowns that the real 3DS also had. At 100%, games made for the New 3DS get a faster clock by themselves while the phone has time to spare. Compress CIA installs stores games, updates and DLC installed from now on in compressed form (they play the same; installing takes longer).")
            }

            Section("Audio") {
                VStack(alignment: .leading) {
                    Text("Volume: \(Int((Double(current("volume")) ?? 1) * 100))%")
                    Slider(value: number("volume"), in: 0...1, step: 0.05)
                }
                Toggle("Stretch audio when slow", isOn: flag("enable_audio_stretching"))
            }

            Section {
                VStack(alignment: .leading) {
                    Text("Touch controls opacity: \(Int(opacity * 100))%")
                    Slider(value: $opacity, in: 0.3...1, step: 0.05)
                }
                VStack(alignment: .leading) {
                    Text("Touch controls size: \(Int(controlsScale * 100))%")
                    Slider(value: $controlsScale, in: 0.8...1.3, step: 0.05)
                }
                Picker("Control layout", selection: $controlStyle) {
                    Text("Comfort").tag("comfort")
                    Text("PS Vita style").tag("vita")
                    Text("Classic").tag("classic")
                }
                .onValueChange(of: controlStyle) { _, style in N3DSSettings.controlStyle = style }
                Picker("Button touch area", selection: $touchReach) {
                    Text("On the button").tag("exact")
                    Text("Near the button").tag("near")
                    Text("Generous").tag("generous")
                }
                Toggle("Floating Circle Pad", isOn: $floatingStick)
                Toggle("Hide touch controls with a controller", isOn: $hideWithController)
                Toggle("Vibrate on touch", isOn: $haptics)
                Toggle("Motion controls (gyroscope)", isOn: $motion)
                Toggle(isOn: $slideKeepsFirst) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Slide keeps the first button")
                        Text("The button your thumb lands on stays held while you slide to the others: hold A to drive, roll onto X or B, A never lets go.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker("Controller A B X Y", selection: $padByLabel) {
                    Text("By position (like a 3DS)").tag(false)
                    Text("By letter (A is A)").tag(true)
                }
                NavigationLink {
                    StickDeadZoneView()
                } label: {
                    Label("Stick dead zones", systemImage: "dot.circle.and.hand.point.up.left.fill")
                }
            } header: {
                Text("Controls")
            } footer: {
                Text("Comfort places the controls along your thumbs' reach, off the screen edges; Classic is the earlier layout. Each keeps its own moved controls. Touch the bottom screen directly. Near the button: a tap just beside a button still presses it. Floating Circle Pad: it starts where your thumb lands near it. Controllers: A, B, X and Y by position (where they sit on a 3DS) or by letter, triggers are ZL/ZR, the right stick click is fast forward, the guide button opens the menu.")
            }
        }
        .navigationTitle("Nintendo 3DS")
        .onAppear(perform: reload)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importKeys(urls)
            case .failure: builtInPicker = true
            }
        }
        .sheet(isPresented: $builtInPicker) {
            HinokiFilePicker(purpose: .keys) { importKeys($0) }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        }
        .confirmationDialog("Remove your 3DS keys?", isPresented: $confirmRemoveKeys, titleVisibility: .visible) {
            Button("Remove keys", role: .destructive) {
                _ = v3k_n3ds_remove_keys()
                reload()
            }
        } message: {
            Text("Games already imported keep working. Encrypted games can't be imported until you add them again.")
        }
    }

    private var keysSection: some View {
        Section {
            LabeledRow("aes_keys.txt") {
                Label(keys.ncch ? "Added" : (keys.aesKeys ? "Incomplete" : "Not added"),
                      systemImage: keys.ncch ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(keys.ncch ? .green : .orange)
            }
            LabeledRow("seeddb.bin") {
                Text(keys.seeds > 0 ? "\(keys.seeds) seeds" : "Not added")
                    .foregroundStyle(keys.seeds > 0 ? Color.green : Color.secondary)
            }
            if !keys.summary.isEmpty {
                Text(keys.summary).font(.caption).foregroundStyle(.secondary)
            }
            Button {
                if preferBuiltInPicker { builtInPicker = true } else { picking = true }
            } label: {
                Label("Add keys (aes_keys.txt, seeddb.bin)", systemImage: "key.fill")
            }
            Button {
                builtInPicker = true
            } label: {
                Label("Add from Hinoki's folder", systemImage: "folder")
            }
            if keys.aesKeys || keys.seeds > 0 {
                Button("Remove keys", role: .destructive) { confirmRemoveKeys = true }
            }
        } header: {
            Text("Keys")
        } footer: {
            Text("Only needed for encrypted games and CIAs (dumps you didn't decrypt). Dump the keys from your own 3DS with GodMode9 (Scripts › \"GM9Megascript\" › Dump options, or [0:]/gm9/support/aes_keys.txt), and seeddb.bin for newer games. Encrypted games are decrypted once, when you import them.")
        }
    }

    private func presetButton(_ title: String, _ symbol: String, resolution: String) -> some View {
        let active = current("resolution_factor") == resolution
        return Button {
            store("resolution_factor", resolution)
            store("async_shader_compilation", "1")
            store("async_presentation", "1")
            store("disable_right_eye_render", "1")
            store("match_display", "1")
            store("use_shader_jit", "1")
            coolDown = true
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                Text(title).font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(active ? Theme.accent.opacity(0.25) : Color.secondary.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(active ? Theme.accent : Color.clear, lineWidth: 1.5))
        }
        .foregroundStyle(active ? Theme.accent : Color.primary)
    }

    private func current(_ key: String) -> String {
        values[key] ?? N3DSSettings.value(key)
    }

    private func store(_ key: String, _ value: String) {
        values[key] = value
        N3DSSettings.set(key, value)
    }

    private func flag(_ key: String) -> Binding<Bool> {
        Binding(get: { current(key) == "1" }, set: { store(key, $0 ? "1" : "0") })
    }

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { current(key) }, set: { store(key, $0) })
    }

    private func number(_ key: String) -> Binding<Double> {
        Binding(get: { Double(current(key)) ?? 0 }, set: { store(key, String(format: "%g", $0)) })
    }

    private func reload() {
        available = v3k_n3ds_available()
        status = takeString(v3k_n3ds_status()) ?? ""
        if let json = takeString(v3k_n3ds_keys_json()), let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(N3DSKeysInfo.self, from: data) {
            keys = decoded
        }
    }

    private func importKeys(_ urls: [URL]) {
        var lines: [String] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            var text: UnsafeMutablePointer<CChar>?
            _ = v3k_n3ds_import_keys(url.path, &text)
            if accessing { url.stopAccessingSecurityScopedResource() }
            if let line = takeString(text), !line.isEmpty { lines.append(line) }
        }
        message = lines.isEmpty ? "No keys were found there." : lines.joined(separator: "\n")
        reload()
    }
}

/// Importing and exporting a 3DS game's save (Azahar keeps it in its virtual SD card)
@MainActor
enum N3DSSaves {
    private static let junk: Set<String> = [".DS_Store", "__MACOSX", "Thumbs.db", "desktop.ini"]

    static func importSave(_ picked: URL, into app: GameApp) -> String {
        guard !v3k_n3ds_running() else { return "Close the game first, then import its save." }
        guard let path = takeString(v3k_n3ds_save_folder(app.titleId)) else { return "This game has no save folder." }
        let target = URL(fileURLWithPath: path)
        let fm = FileManager.default
        let access = picked.startAccessingSecurityScopedResource()
        defer { if access { picked.stopAccessingSecurityScopedResource() } }
        let work = fm.temporaryDirectory.appendingPathComponent("3ds-save-import-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }

        var source = picked
        if picked.pathExtension.lowercased() == "zip" {
            var text: UnsafeMutablePointer<CChar>?
            let ok = v3k_unzip(picked.path, work.path, &text)
            let problem = takeString(text) ?? ""
            guard ok else { return problem.isEmpty ? "That zip couldn't be read." : problem }
            source = work
        }
        // The save's files may be wrapped in folders (a Checkpoint export: <title>/<date>/files)
        for _ in 0..<6 {
            let entries = ((try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { !junk.contains($0.lastPathComponent) }
            let folders = entries.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            guard entries.count == 1, folders.count == 1 else { break }
            source = folders[0]
        }
        let files = ((try? fm.contentsOfDirectory(atPath: source.path)) ?? []).filter { !junk.contains($0) }
        guard !files.isEmpty else { return "No save files were found there." }

        // Copied next to the save first, then swapped in: a failed copy changes nothing
        let incoming = target.deletingLastPathComponent().appendingPathComponent("data.importing")
        do {
            try? fm.removeItem(at: incoming)
            try fm.createDirectory(at: incoming, withIntermediateDirectories: true)
            for name in files {
                try fm.copyItem(at: source.appendingPathComponent(name), to: incoming.appendingPathComponent(name))
            }
        } catch {
            try? fm.removeItem(at: incoming)
            return "The save couldn't be copied: \(error.localizedDescription)"
        }
        var kept = ""
        if let current = try? fm.contentsOfDirectory(atPath: target.path), !current.isEmpty {
            let backup = saveBackupsFolder().appendingPathComponent("\(safeName(app.title)) (\(app.titleId)) before import \(stamp())")
            do {
                try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: target, to: backup)
                kept = " The previous save is in Files › Hinoki › Save Backups."
            } catch {
                try? fm.removeItem(at: incoming)
                return "The current save couldn't be backed up, so nothing was changed: \(error.localizedDescription)"
            }
        }
        do {
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.moveItem(at: incoming, to: target)
        } catch {
            return "The save couldn't be put in place: \(error.localizedDescription)"
        }
        v3k_log_ui("3DS: imported the save of \(app.titleId) (\(files.count) files)")
        return "Save imported (\(files.count) file\(files.count == 1 ? "" : "s")).\(kept)"
    }

    /// A copy of the save in Save Backups, to share
    static func exportSave(_ app: GameApp) -> (URL?, String?) {
        guard let path = takeString(v3k_n3ds_save_folder(app.titleId)) else { return (nil, "This game has no save folder.") }
        let source = URL(fileURLWithPath: path)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: source.path), !files.isEmpty else {
            return (nil, "There's no save yet: play the game and save first.")
        }
        let copy = saveBackupsFolder().appendingPathComponent("\(safeName(app.title)) (\(app.titleId)) \(stamp())")
        do {
            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: copy)
            return (copy, nil)
        } catch {
            return (nil, "The save couldn't be copied: \(error.localizedDescription)")
        }
    }

    private static func saveBackupsFolder() -> URL {
        URL(fileURLWithPath: NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true)[0]).appendingPathComponent("Save Backups")
    }

    private static func safeName(_ title: String) -> String {
        title.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|")).joined(separator: " ")
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        return formatter.string(from: Date())
    }
}

/// A 3DS game's page (long-press or Information on the home screen)
struct N3DSGameDetailsView: View {
    let app: GameApp
    @EnvironmentObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var confirmDelete = false
    @State private var showingShortcutHelp = false
    @StateObject private var extras: N3DSExtrasModel
    @StateObject private var compression: GameCompressionModel

    init(app: GameApp) {
        self.app = app
        _extras = StateObject(wrappedValue: N3DSExtrasModel(app: app))
        _compression = StateObject(wrappedValue: GameCompressionModel(system: .n3ds, id: app.titleId))
    }

    var body: some View {
        CompatNavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        if let icon = app.icon {
                            Image(uiImage: icon)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 72, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.title).font(.headline)
                            Text(app.version == "Homebrew" ? "3DS homebrew" : "Nintendo 3DS · \(app.titleId)")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(app.playTimeText).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button {
                        dismiss()
                        model.launchRequested = app
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    // A Home Screen icon or Siri shortcut that starts this game (as for PS Vita games)
                    Button {
                        UIPasteboard.general.string = "vita3k://launch/\(app.titleId)"
                        showingShortcutHelp = true
                    } label: {
                        Label("Add to Home Screen…", systemImage: "plus.app")
                    }
                    .alert("Launch link copied", isPresented: $showingShortcutHelp) {
                        Button("Open Shortcuts") {
                            if let url = URL(string: "shortcuts://create-shortcut") { openURL(url) }
                        }
                        Button("Done", role: .cancel) {}
                    } message: {
                        Text("vita3k://launch/\(app.titleId) is on the clipboard. In Shortcuts, add the Open URLs action, paste the link, then tap Share › Add to Home Screen and pick the game's icon. Vita3K also lists your recent games when you long-press its icon.")
                    }
                }
                Section {
                    NavigationLink {
                        N3DSGameSettingsView(app: app)
                    } label: {
                        Label("Game settings", systemImage: "slider.horizontal.3")
                    }
                    NavigationLink {
                        N3DSSettingsView()
                    } label: {
                        Label("3DS settings", systemImage: "gearshape")
                    }
                } footer: {
                    Text("Saves are kept by the 3DS core in Documents/3DS/azahar (Files app › Hinoki › 3DS).")
                }
                if app.version != "Homebrew" && app.version != "Artic Base" {
                    CommunityCompatSection(app: app)
                }
                if app.version != "Homebrew" {
                    N3DSGameExtrasSections(extras: extras)
                }
                GameCompressionSection(model: compression) { model.reload() }
                Section {
                    Button {
                        if let prepared = GitHubReport.prepare(game: (app.title, app.titleId)) { openURL(prepared.url) }
                    } label: {
                        Label("Report a problem with this game", systemImage: "ladybug")
                    }
                } footer: {
                    Text("Play until the problem happens, then come here: it opens a GitHub issue with this game, your device and the end of the log filled in.")
                }
                Section {
                    Button("Delete game", role: .destructive) { confirmDelete = true }
                } footer: {
                    Text("Removes the game and its updates and DLC. Save data stays.")
                }
            }
            .navigationTitle("Game")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            // once, for the whole page: on the rows these were copied onto every section
            .modifier(N3DSExtrasPresenters(extras: extras))
            .modifier(GameCompressionPresenters(model: compression) { model.reload() })
            .onAppear {
                extras.load()
                compression.refresh()
            }
            .confirmationDialog("Delete \(app.title)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    _ = v3k_n3ds_remove(app.titleId)
                    model.reload()
                    dismiss()
                }
            }
        }
    }
}

/// One 3DS game's own settings (its page › Game settings): each one follows the 3DS settings unless the
/// game has its own value, which the core takes at the game's next start
struct N3DSGameSettingsView: View {
    let app: GameApp
    @State private var values: [String: String] = [:]
    @State private var confirmReset = false

    private struct Row {
        let key: String
        let title: LocalizedStringKey
        let options: [(String, String)]
    }

    private var graphics: [Row] {
        [
            Row(key: "graphics_api", title: "Renderer",
                options: [("2", "Vulkan"), ("3", L("Metal (experimental)"))]),
            Row(key: "resolution_factor", title: "Internal resolution",
                options: (1...10).map { (String($0), N3DSResolution.label($0)) }),
            Row(key: "texture_filter", title: "Texture filter",
                options: [("0", L("None")), ("1", "Anime4K"), ("2", "Bicubic"), ("3", "ScaleForce"), ("4", "xBRZ"), ("5", "MMPX")]),
            Row(key: "async_shader_compilation", title: "Async shader compilation", options: onOff),
            Row(key: "use_disk_shader_cache", title: "Keep and preload shaders", options: onOff),
            Row(key: "shaders_accurate_mul", title: "Accurate shader multiplication", options: onOff),
            Row(key: "custom_textures", title: "Custom textures", options: onOff),
        ]
    }

    private var system: [Row] {
        [
            Row(key: "is_new_3ds", title: "New 3DS", options: onOff),
            Row(key: "region_value", title: "Region",
                options: [("-1", L("Automatic")), ("0", L("Japan")), ("1", L("USA")), ("2", L("Europe")), ("3", L("Australia")),
                          ("4", L("China")), ("5", L("Korea")), ("6", L("Taiwan"))]),
            Row(key: "system_language", title: "System language",
                options: [("-1", L("Automatic"))] + N3DSSettings.systemLanguages),
            Row(key: "cpu_clock_percentage", title: "CPU clock",
                options: [25, 50, 75, 100, 125, 150, 200].map { (String($0), "\($0)%") }),
        ]
    }

    private var onOff: [(String, String)] { [("1", L("On")), ("0", L("Off"))] }

    var body: some View {
        Form {
            GamePerformanceProfilePicker(app: app)
            Section {
                NavigationLink {
                    N3DSControllerMappingView(titleId: app.titleId)
                } label: {
                    Label("Controller mapping", systemImage: "gamecontroller")
                }
            }
            Section {
                ForEach(graphics, id: \.key) { row in picker(row) }
            } header: {
                Text("Graphics")
            }
            Section {
                ForEach(system, id: \.key) { row in picker(row) }
            } header: {
                Text("System")
            } footer: {
                Text("Settings left on “3DS settings” follow Settings › Nintendo 3DS. The game's own values apply from its next start.")
            }
            if !values.isEmpty {
                Section {
                    Button("Use the 3DS settings for everything", role: .destructive) { confirmReset = true }
                }
            }
        }
        .navigationTitle("Game settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .confirmationDialog("Remove this game's own settings?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                v3k_n3ds_reset_game_settings(app.titleId)
                load()
            }
        }
    }

    private func picker(_ row: Row) -> some View {
        let global = N3DSSettings.value(row.key)
        let globalLabel = row.options.first { $0.0 == global }?.1 ?? global
        return Picker(row.title, selection: Binding(get: { values[row.key] ?? "" }, set: { newValue in
            v3k_n3ds_set_game_setting(app.titleId, row.key, newValue)
            if newValue.isEmpty { values[row.key] = nil } else { values[row.key] = newValue }
        })) {
            Text(String(format: L("3DS settings (%@)"), globalLabel)).tag("")
            ForEach(row.options, id: \.0) { option in
                Text(option.1).tag(option.0)
            }
        }
    }

    private func load() {
        var loaded: [String: String] = [:]
        for key in N3DSSettings.perGameKeys {
            if let own = N3DSSettings.gameValue(key, for: app.titleId) { loaded[key] = own }
        }
        values = loaded
    }
}

/// The 3DS internal resolution picker's labels: the top screen's size at each factor
struct N3DSLayoutPresetsView: View {
    @State private var export: URL?
    @State private var importing = false
    @State private var message: String?
    @State private var pending: Preset?

    private struct Preset: Codable {
        var format = 1
        var landscape: String
        var portrait: String
        var swap: String
        var proportion: String
        var sizes: [Double]
        var style: String
        var scale: Double
        var opacity: Double
        var landscapeControls: [String: N3DSGameViewController.Placement]
        var portraitControls: [String: N3DSGameViewController.Placement]

        var valid: Bool {
            let allowed = Set(N3DSGameViewController.ControlGroup.allCases.map(\.rawValue))
            let limits = [0.5...1.0, 0.5...1.6, 0.5...1.0, 0.5...1.25]
            return format == 1 && N3DSSettings.landscapeLayouts.contains { $0.0 == landscape }
                && ["0", "2"].contains(portrait) && ["0", "1"].contains(swap)
                && (Double(proportion).map { (1...6).contains($0) } ?? false)
                && ["comfort", "classic", "vita"].contains(style)
                && (0.5...2).contains(scale) && (0...1).contains(opacity)
                && sizes.count == limits.count && zip(limits, sizes).allSatisfy { $0.0.contains($0.1) }
                && [landscapeControls, portraitControls].allSatisfy { controls in
                    controls.allSatisfy { key, value in
                        allowed.contains(key) && (-1...1).contains(value.dx) && (-1...1).contains(value.dy)
                            && (0.4...3).contains(value.scale)
                    }
                }
        }

        static func controlsKey(style: String, layout: String) -> String {
            "n3ds.controls." + (style == "classic" ? "" : style + ".") + layout
        }

        static func capture() -> Self {
            let landscape = N3DSSettings.landscapeLayout
            let style = N3DSSettings.controlStyle
            func controls(_ layout: String) -> [String: N3DSGameViewController.Placement] {
                guard let file = UserDefaults.standard.data(forKey: controlsKey(style: style, layout: layout)),
                      let positions = try? JSONDecoder().decode([String: N3DSGameViewController.Placement].self, from: file)
                else { return [:] }
                return positions
            }
            return Self(landscape: landscape, portrait: N3DSSettings.value("portrait_layout_option"),
                        swap: N3DSSettings.value("swap_screen"), proportion: N3DSSettings.value("large_screen_proportion"),
                        sizes: [N3DSSettings.bigScreenSize, N3DSSettings.smallScreenSize, N3DSSettings.portraitTopSize, N3DSSettings.portraitTouchSize].map { Double($0) },
                        style: style, scale: N3DSSettings.controlsScale, opacity: N3DSSettings.controlsOpacity,
                        landscapeControls: controls(landscape), portraitControls: controls("portrait"))
        }

        func apply() throws {
            let encoder = JSONEncoder()
            let landscapeData = try encoder.encode(landscapeControls)
            let portraitData = try encoder.encode(portraitControls)
            N3DSSettings.landscapeLayout = landscape
            N3DSSettings.set("portrait_layout_option", portrait)
            N3DSSettings.set("swap_screen", swap)
            N3DSSettings.set("large_screen_proportion", proportion)
            N3DSSettings.controlStyle = style
            let defaults = UserDefaults.standard
            for (key, size) in zip(N3DSSettings.screenSizeKeys, sizes) { defaults.set(size, forKey: key) }
            defaults.set(scale, forKey: "n3ds.controlsScale")
            defaults.set(opacity, forKey: "n3ds.controlsOpacity")
            defaults.set(landscapeData, forKey: Self.controlsKey(style: style, layout: landscape))
            defaults.set(portraitData, forKey: Self.controlsKey(style: style, layout: "portrait"))
        }
    }

    var body: some View {
        Form {
            Section {
                if let export {
                    CompatShareLink(item: export) { Label("Share current 3DS layout", systemImage: "square.and.arrow.up") }
                }
                Button { importing = true } label: {
                    Label("Import a 3DS layout", systemImage: "square.and.arrow.down")
                }
            } footer: {
                Text("Layout files include screen sizes and control positions for portrait and landscape.")
            }
        }
        .navigationTitle("3DS layout presets")
        .onAppear(perform: prepareExport)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
                guard size <= 65_536 else { message = L("This layout file is too large."); return }
                let preset = try JSONDecoder().decode(Preset.self, from: Data(contentsOf: url))
                guard preset.valid else { message = L("This layout has unsupported settings."); return }
                pending = preset
            } catch {
                message = L("This 3DS layout couldn't be read.")
            }
        }
        .confirmationDialog("Replace your current 3DS layout?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { preset in
            Button("Apply layout") {
                do { try preset.apply(); prepareExport() }
                catch { message = L("This 3DS layout couldn't be applied.") }
            }
        }
        .alert(L("3DS layout"), isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func prepareExport() {
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Hinoki-3DS-Layout.json")
            try JSONEncoder().encode(Preset.capture()).write(to: url, options: .atomic)
            export = url
        } catch {
            export = nil
            message = L("This 3DS layout couldn't be exported.")
        }
    }
}

enum N3DSResolution {
    static func label(_ factor: Int) -> String {
        let size = "\(400 * factor)×\(240 * factor)"
        return factor == 9 ? "\(factor)× (\(size), 4K)" : "\(factor)× (\(size))"
    }
}

/// What this device can do for the 3DS core
enum N3DSFeatures {
    /// Apple's low-latency frame interpolation (iOS 26, newer chips)
    /// Looked up by name: the class is only in the iOS 26 SDK
    static var frameGeneration: Bool {
        guard #available(iOS 26.0, *), let type = NSClassFromString("VTLowLatencyFrameInterpolationConfiguration") else { return false }
        return (type as AnyObject).value(forKey: "supported") as? Bool ?? false
    }
}

/// Overrides are stored by physical control, so both the legacy face-button defaults and gamepad hotplug still work.
struct N3DSControllerMapping {
    enum Input: String, CaseIterable {
        case a = "A", b = "B", x = "X", y = "Y", l1 = "L1", r1 = "R1", l2 = "L2", r2 = "R2"
        case up = "D-pad up", down = "D-pad down", left = "D-pad left", right = "D-pad right"
        case menu = "Start / Menu", options = "Select / Options"
    }

    static let targets: [(N3DSKey, String)] = [
        (.a, "A"), (.b, "B"), (.x, "X"), (.y, "Y"), (.l, "L"), (.r, "R"), (.zl, "ZL"), (.zr, "ZR"),
        (.up, "D-pad up"), (.down, "D-pad down"), (.left, "D-pad left"), (.right, "D-pad right"),
        (.select, "Select"), (.start, "Start"), (.home, "3DS HOME"),
    ]

    static func key(_ titleId: String) -> String { "n3ds.controllerMapping.\(titleId)" }
    static func touchKey(_ titleId: String) -> String { "n3ds.perGameTouch.\(titleId)" }

    static func read(_ titleId: String) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key(titleId)) as? [String: String] ?? [:]
    }

    static func mask(for input: Input, default guest: N3DSKey, overrides: [String: String]) -> UInt32 {
        guard let raw = overrides[input.rawValue], let value = UInt32(raw) else { return guest.rawValue }
        return value == 0 || N3DSKey(rawValue: value) != nil ? value : guest.rawValue
    }
}

struct N3DSControllerMappingView: View {
    let titleId: String
    var done: (() -> Void)? = nil
    @State private var mapping: [String: String] = [:]
    @State private var gameTouchLayout = false

    var body: some View {
        Form {
            Section {
                ForEach(N3DSControllerMapping.Input.allCases, id: \.self) { input in
                    Picker(L(input.rawValue), selection: setting(input.rawValue, default: "")) {
                        Text("Default").tag("")
                        Text("Unassigned").tag("0")
                        ForEach(N3DSControllerMapping.targets, id: \.0) { target in
                            Text(L(target.1)).tag(String(target.0.rawValue))
                        }
                    }
                }
            } header: {
                Text("Physical buttons")
            } footer: {
                Text("Guide, quick-state chords and the fast-forward shortcut keep their existing bindings.")
            }
            Section {
                Toggle("Swap Circle Pad and C-stick", isOn: flag("swapSticks"))
                Toggle("Invert Circle Pad Y", isOn: flag("invertCircle"))
                Toggle("Invert C-stick Y", isOn: flag("invertCStick"))
            } header: {
                Text("Analog sticks")
            }
            Section {
                Toggle("Use a touch layout for this game", isOn: $gameTouchLayout)
                    .onValueChange(of: gameTouchLayout) { _, value in
                        UserDefaults.standard.set(value, forKey: N3DSControllerMapping.touchKey(titleId))
                    }
                Button("Reset controller mapping", role: .destructive) {
                    mapping = [:]
                    UserDefaults.standard.removeObject(forKey: N3DSControllerMapping.key(titleId))
                }
            } footer: {
                Text("With the game layout on, use Edit layout from the in-game menu to move or resize its touch controls.")
            }
        }
        .navigationTitle("Controller mapping")
        .onAppear {
            mapping = N3DSControllerMapping.read(titleId)
            gameTouchLayout = UserDefaults.standard.bool(forKey: N3DSControllerMapping.touchKey(titleId))
        }
        .navigationBarItems(trailing: Group {
            if let done {
                Button("Done", action: done)
            }
        })
    }

    private func setting(_ key: String, default fallback: String) -> Binding<String> {
        Binding(get: { mapping[key] ?? fallback }, set: { value in
            mapping[key] = value == fallback ? nil : value
            UserDefaults.standard.set(mapping, forKey: N3DSControllerMapping.key(titleId))
        })
    }

    private func flag(_ key: String) -> Binding<Bool> {
        let value = setting(key, default: "0")
        return Binding(get: { value.wrappedValue == "1" }, set: { value.wrappedValue = $0 ? "1" : "0" })
    }
}
