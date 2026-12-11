// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI
import UniformTypeIdentifiers

/// Values of one game's settings (the global ones until the game gets its own)
struct GameSettings: Codable {
    var custom = false
    var resolutionMultiplier: Double = 1
    var anisotropicFiltering = 1
    var screenFilter = "Bilinear"
    var memoryMapping = true
    var highAccuracy = false
    var textureCache = true
    var cpuOpt = true
    var vSync = true
    var fpsHack = false
    var disableSurfaceSync = false
    var stretchDisplay = false
    var widescreen = false
    var asyncShaders = true
    var shaderCache = true
    var nativeBuffer = false
    var mappingMode = "double-buffer"
}

/// Frame generation for one PS Vita game (Settings › the game, or the game menu while playing)
enum FrameGeneration {
    static func key(_ titleId: String) -> String { "v3k.frameGen.\(titleId)" }

    static func isOn(for titleId: String) -> Bool {
        UserDefaults.standard.bool(forKey: key(titleId))
    }

    /// Saves it for the game and applies it at once if the game is being played
    static func set(_ on: Bool, for titleId: String) {
        guard !titleId.isEmpty else { return }
        UserDefaults.standard.set(on, forKey: key(titleId))
        if VitaSession.titleId == titleId { v3k_set_frame_generation(on) }
    }

    /// Continuous: a frame between every two the game draws, whatever its pace, even when the phone
    /// is hot. Off: it adapts (waits for a steady 30-ish FPS, pauses when the phone is hot).
    static func continuousKey(_ titleId: String) -> String { "v3k.frameGenContinuous.\(titleId)" }

    static func isContinuous(for titleId: String) -> Bool {
        UserDefaults.standard.bool(forKey: continuousKey(titleId))
    }

    static func setContinuous(_ on: Bool, for titleId: String) {
        guard !titleId.isEmpty else { return }
        UserDefaults.standard.set(on, forKey: continuousKey(titleId))
        if VitaSession.titleId == titleId { v3k_set_frame_generation_continuous(on) }
    }

    static func metalTarget(for titleId: String) -> UInt32 {
        let value = UserDefaults.standard.integer(forKey: "v3k.metalFGTarget.\(titleId)")
        return [60, 90, 120].contains(value) ? UInt32(value) : 0
    }

    static func setMetalTarget(_ hz: UInt32, for titleId: String) {
        UserDefaults.standard.set(Int(hz), forKey: "v3k.metalFGTarget.\(titleId)")
        if VitaSession.titleId == titleId { v3k_set_metal_frame_generation_target(hz) }
    }

    static func apply(for titleId: String) {
        v3k_set_metal_hud_mode(UInt32(clamping: UserDefaults.standard.integer(forKey: "hinoki.hudMode.\(titleId)")))
        v3k_set_metal_frame_generation_target(metalTarget(for: titleId))
        v3k_set_frame_generation_continuous(isContinuous(for: titleId))
        v3k_set_frame_generation(isOn(for: titleId))
    }
}

enum GamePerformanceProfile: String, CaseIterable, Identifiable {
    case custom, smooth, sharp, battery
    var id: String { rawValue }
    var title: String { L(rawValue.capitalized) }

    static func key(_ app: GameApp) -> String {
        "hinoki.performance.\(app.is3DS ? "3ds" : "vita").\(app.titleId)"
    }

    /// Travel mode (Settings › System): every game runs with the Battery profile while it's on
    static let travelKey = "hinoki.travelMode"
    static var travelMode: Bool { UserDefaults.standard.bool(forKey: travelKey) || ProcessInfo.processInfo.isLowPowerModeEnabled }

    static func current(for app: GameApp) -> Self {
        if travelMode { return .battery }
        return Self(rawValue: UserDefaults.standard.string(forKey: key(app)) ?? "") ?? .custom
    }
}

enum VitaRecovery: String, CaseIterable {
    case normal, clean, alternate
    @MainActor static var pending: [String: VitaRecovery] = [:]
}

private struct RecoverySection: View {
    let app: GameApp
    @State private var mode = VitaRecovery.normal

    var body: some View {
        Section {
            Picker("Next launch", selection: $mode) {
                Text("Normal").tag(VitaRecovery.normal)
                Text("Clean graphics").tag(VitaRecovery.clean)
                Text("Clean graphics and switch renderer").tag(VitaRecovery.alternate)
            }
            .onAppear { mode = VitaRecovery.pending[app.titleId] ?? .normal }
            .onValueChange(of: mode) { _, value in
                VitaRecovery.pending[app.titleId] = value == .normal ? nil : value
            }
        } header: {
            Text("Recovery launch")
        } footer: {
            Text("Applies once before closing Hinoki. Runs at 1× with bilinear filtering, surface sync and the original aspect. Skips mods, disk shader cache, 60 FPS hack and frame generation. Your settings and cache files stay intact.")
        }
    }
}

struct GamePerformanceProfilePicker: View {
    let app: GameApp
    @State private var profile: GamePerformanceProfile

    init(app: GameApp) {
        self.app = app
        // The game's own choice (Travel mode overrides it only while playing)
        _profile = State(initialValue: GamePerformanceProfile(rawValue: UserDefaults.standard.string(forKey: GamePerformanceProfile.key(app)) ?? "") ?? .custom)
    }

    var body: some View {
        Section {
            NavigationLink {
                SceneLab(app: app)
            } label: {
                Label("Performance lab", systemImage: "chart.bar.xaxis")
            }
            NavigationLink {
                SetupLibrary(app: app)
            } label: {
                Label("Game setups", systemImage: "square.stack.3d.up")
            }
            Picker("Performance profile", selection: $profile) {
                ForEach(GamePerformanceProfile.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .onAppear {
                profile = GamePerformanceProfile(rawValue: UserDefaults.standard.string(forKey: GamePerformanceProfile.key(app)) ?? "") ?? .custom
            }
            .onValueChange(of: profile) { _, value in
                UserDefaults.standard.set(value.rawValue, forKey: GamePerformanceProfile.key(app))
            }
            ForEach(GamePerformanceProfile.allCases) { item in
                if let result = UserDefaults.standard.string(forKey: GameSceneBenchmark.key(titleId: app.titleId, is3DS: app.is3DS, profile: item)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                        Text(result).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            if app.is3DS {
                Text("Smooth and Battery use native resolution. Sharp uses 2× resolution. Use Benchmark scene in the game menu to compare profiles. Profiles apply on the next launch.")
            } else {
                Text("Smooth uses native resolution and continuous frame generation. Sharp uses 2× resolution. Battery uses native resolution and turns frame generation off. Use Benchmark scene in the game menu to compare profiles.")
            }
        }
    }
}

struct GamePatch: Codable, Identifiable {
    let key: String
    let name: String
    let author: String
    let note: String
    let version: String
    let appVersion: String
    var enabled: Bool
    let versionMatches: Bool

    var id: String { key }
}

struct GameCheat: Codable, Identifiable {
    let key: String
    let name: String
    let author: String
    let file: String
    let gameVersion: String
    let supported: Bool
    var enabled: Bool
    let versionMatches: Bool

    var id: String { key }
}

struct GameContent: Codable {
    var update = ""
    var updateBytes: Double = 0
    var dlc = 0
    var dlcBytes: Double = 0
}

struct ModInfo: Codable {
    var path = ""
    var files = 0
    var bytes: Double = 0
    var enabled = true
    var hasBackup = false
}

/// What the shared zip picker is choosing a file for
private enum ZipImport {
    case save, mod, content, cheat, patch

    var types: [UTType] {
        switch self {
        case .save: [.zip, .folder, .item]
        case .mod: [.zip, .folder] + [UTType(filenameExtension: "7z")].compactMap { $0 }
        case .content: [.item, .folder]
        case .cheat, .patch: [.item]
        }
    }

    var purpose: HinokiFilePicker.Purpose {
        switch self {
        case .save: .save
        case .mod: .mod
        case .content: .install
        case .cheat: .cheat
        case .patch: .patch
        }
    }
}

/// Everything about one game: its own settings, patches, shader cache and save data
struct GameSettingsView: View {
    let app: GameApp
    @EnvironmentObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var preciseMath = false
    @State private var frameGeneration = false
    @State private var frameGenerationContinuous = false
    @State private var hudMode = 0
    @State private var metalFrameTarget: UInt32 = 0
    @State private var vertexRealignOff = false
    @State private var pstvChoice = 0
    @State private var rendererChoice = ""
    @State private var gameFix: GameFixInfo?
    @State private var fixBackupAvailable = false
    @State private var showingShortcutHelp = false
    @State private var settings = GameSettings()
    @State private var patches: [GamePatch] = []
    @State private var patchesDownloaded = false
    @State private var downloadingPatches = false
    @State private var shaderCacheBytes: Double = 0
    @State private var message: String?
    @State private var exportedSave: URL?
    @State private var zipImport: ZipImport = .content
    @State private var importing = false
    @State private var cheats: [GameCheat] = []
    @State private var cheatsDownloaded = false
    @State private var showUnsupportedCheats = false
    @State private var mod = ModInfo()
    @State private var content = GameContent()
    @State private var confirmDeleteMods = false
    @State private var zrifInput = ""
    @State private var confirmDeleteSave = false
    @State private var confirmDeleteGame = false
    @StateObject private var compression: GameCompressionModel

    init(app: GameApp) {
        self.app = app
        _compression = StateObject(wrappedValue: GameCompressionModel(system: .vita, id: app.titleId))
    }

    private let resolutions: [Double] = [0.5, 0.75, 1, 1.5, 2, 2.5, 3, 4]
    private let anisotropy = [1, 2, 4, 8, 16]
    private let filters = ["Nearest", "Bilinear", "Bicubic", "FXAA", "SMAA", "FSR", "MetalFX"]

    var body: some View {
        CompatNavigationStack {
            Form {
                header
                Section {
                    GameTrophiesRow(titleId: app.titleId)
                }
                CommunityCompatSection(app: app) {
                    load()
                    model.reload()
                }
                if app.category != "3ds" && SaveStates.hasAny(app.titleId) {
                    SaveStatesSection(app: app)
                }
                GamePerformanceProfilePicker(app: app)
                if !app.is3DS { RecoverySection(app: app) }
                settingsSection
                contentSection
                patchesSection
                cheatsSection
                modsSection
                if app.category != "3ds" { macrosSection }
                storageSection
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
                    Button(role: .destructive) { confirmDeleteGame = true } label: {
                        Label("Delete game", systemImage: "trash")
                    }
                }
            }
            .navigationTitle(app.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear(perform: load)
            .onAppear { compression.refresh() }
            .modifier(GameCompressionPresenters(model: compression) { model.reload() })
            .hinokiImporter(isPresented: $importing, types: zipImport.types, purpose: zipImport.purpose) { urls in
                guard let url = urls.first else { return }
                let kind = zipImport
                if kind == .content {
                    // updates and DLC go through the library's installer (.pkg with the game's license, .vpk, .zip, folders)
                    model.enqueue(urls)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { load() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { load() }
                    return
                }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                var text: UnsafeMutablePointer<CChar>?
                switch kind {
                case .save: _ = v3k_import_save_data(app.titleId, url.path, &text)
                case .mod:
                    if v3k_import_mod(app.titleId, url.path, &text), v3k_mod_matching_files(app.titleId) == 0 {
                        let installed = takeString(text) ?? ""
                        message = installed + "\n\n" + L("None of the mod's files match a file of this game, so it won't change anything. It may be for another version or region of the game.")
                        load()
                        return
                    }
                case .cheat:
                    // a Vita3K patch .txt picked here (the picker offers both) goes to the patches
                    if url.pathExtension.lowercased() == "txt" {
                        _ = v3k_import_patch_file(app.titleId, url.path, &text)
                    } else {
                        _ = v3k_import_cheat_file(app.titleId, url.path, &text)
                    }
                case .patch: _ = v3k_import_patch_file(app.titleId, url.path, &text)
                case .content: break
                }
                message = takeString(text)
                load()
            }
            .alert("Delete the mods of \(app.title)?", isPresented: $confirmDeleteMods) {
                Button("Delete", role: .destructive) {
                    _ = v3k_delete_mods(app.titleId)
                    load()
                }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(item: Binding(get: { exportedSave.map(ShareItem.init) }, set: { if $0 == nil { exportedSave = nil } })) { item in
                ShareSheet(items: [item.url])
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            }
            .alert("Delete the save data of \(app.title)?", isPresented: $confirmDeleteSave) {
                Button("Delete", role: .destructive) { model.deleteSaveData(app) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Export a backup first if you might want it back.")
            }
            .alert("Delete \(app.title)?", isPresented: $confirmDeleteGame) {
                Button("Delete", role: .destructive) {
                    model.delete(app)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The game is removed from the device. Its save data is kept.")
            }
        }
    }

    // MARK: Sections

    private var header: some View {
        Section {
            HStack(spacing: 14) {
                Group {
                    if let icon = app.icon {
                        Image(uiImage: icon).resizable().scaledToFill()
                    } else {
                        Image(systemName: "gamecontroller.fill").font(.title).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.title).font(.headline)
                    Text("\(app.titleId) · v\(app.version)").font(.caption).foregroundStyle(.secondary)
                    Text(app.playTimeText).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let compatibility = app.compatibility {
                Link(destination: URL(string: "https://github.com/Vita3K/compatibility/issues/\(app.compatIssue)")!) {
                    HStack {
                        CompatibilityBadge(compatibility: compatibility)
                        Text(compatibility.detail).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "arrow.up.right.square").foregroundStyle(.secondary)
                    }
                }
            }
            if let fix = gameFix {
                VStack(alignment: .leading, spacing: 4) {
                    let applied = !settings.custom || fix.matches == true
                    Label(applied ? "Fix pack settings applied" : "Fix pack available", systemImage: "wand.and.stars")
                        .font(.subheadline.weight(.semibold))
                    Text(fix.note.isEmpty ? fix.settings : "\(fix.note) (\(fix.settings))")
                        .font(.caption).foregroundStyle(.secondary)
                    if !applied {
                        Text("This game has settings of its own, so they're not used automatically.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Apply fix pack settings") {
                            if !v3k_apply_game_fix(app.titleId) { message = L("The fix pack settings couldn't be applied.") }
                            load()
                            model.reload()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
            if fixBackupAvailable {
                Button {
                    if !v3k_restore_game_fix_backup(app.titleId) { message = L("The previous game settings couldn't be restored.") }
                    load()
                    model.reload()
                } label: {
                    Label("Restore settings from before the fix pack", systemImage: "arrow.uturn.backward")
                }
            }
            Button {
                dismiss()
                model.launchRequested = app
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            Button {
                UIPasteboard.general.string = "vita3k://launch/\(app.titleId)"
                showingShortcutHelp = true
            } label: {
                Label("Add to Home Screen…", systemImage: "plus.app")
            }
        }
        .alert("Launch link copied", isPresented: $showingShortcutHelp) {
            Button("Open Shortcuts") {
                if let url = URL(string: "shortcuts://create-shortcut") { UIApplication.shared.open(url) }
            }
            Button("Done", role: .cancel) {}
        } message: {
            Text("vita3k://launch/\(app.titleId) is on the clipboard. In Shortcuts, add the Open URLs action, paste the link, then tap Share › Add to Home Screen and pick the game's icon. Vita3K also lists your recent games when you long-press its icon.")
        }
    }

    private var settingsSection: some View {
        Section {
            Toggle("Use settings for this game only", isOn: Binding(get: { settings.custom }, set: { on in
                if on {
                    // Writing any value creates the game's own settings, starting from the global ones
                    store("v-sync", settings.vSync ? "true" : "false")
                } else {
                    _ = v3k_reset_game_settings(app.titleId)
                }
                load()
                model.reload()
            }))

            if settings.custom {
                Picker("Resolution", selection: bind(\.resolutionMultiplier, "resolution-multiplier") { String($0) }) {
                    ForEach(resolutions, id: \.self) { Text(resolutionLabel($0)).tag($0) }
                }
                Picker("Screen filter", selection: bind(\.screenFilter, "screen-filter") { $0 }) {
                    ForEach(filters, id: \.self) { Text($0).tag($0) }
                }
                Picker("Anisotropic filtering", selection: bind(\.anisotropicFiltering, "anisotropic-filtering") { String($0) }) {
                    ForEach(anisotropy, id: \.self) { Text("\($0)×").tag($0) }
                }
                Picker(selection: Binding(get: { settings.mappingMode }, set: { mode in
                    settings.mappingMode = mode
                    settings.memoryMapping = mode != "disabled"
                    settings.nativeBuffer = mode == "page-table"
                    store("memory-mapping-mode", mode)
                })) {
                    ForEach(MemoryMappingMode.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Memory mapping")
                        Text(MemoryMappingMode(rawValue: settings.mappingMode)?.detail ?? "")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                toggle("High accuracy", \.highAccuracy, "high-accuracy", "Draws blending and effects more exactly. Fixes some graphics, costs speed.")
                toggle("Texture cache", \.textureCache, "texture-cache", "Reuses textures instead of reloading them. Faster; turn off only if textures look wrong or stale.")
                toggle("Compile shaders in the background", \.asyncShaders, "async-shaders", "Less stutter. New objects can be missing for a moment.")
                toggle("Shader cache", \.shaderCache, "shader-cache", "Saves compiled shaders, so the next launch stutters less.")
                toggle("CPU optimisations", \.cpuOpt, "cpu-opt", "Much faster. Turn off only to test a game that breaks.")
                toggle("V-Sync", \.vSync, "v-sync", "On: frames wait for the screen. Off: the game never waits for it (a frame the screen can't take yet is skipped). Off helps games that slow down or stutter with it on.")
                toggle("60 FPS mode", \.fpsHack, "fps-hack", "Runs 30 FPS games at 60 when possible. Some games then run 2× too fast: turn it off for those.")
                Toggle(isOn: Binding(get: { !settings.disableSurfaceSync }, set: { on in
                    settings.disableSurfaceSync = !on
                    store("disable-surface-sync", on ? "false" : "true")
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Surface sync")
                        Text(settings.memoryMapping
                             ? "Lets the game read back what it drew (bloom, reflections, lighting). Fixes those effects, costs speed."
                             : "Needs GPU memory mapping (above).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                toggle("Stretch to screen", \.stretchDisplay, "stretch-display", "Fills the whole screen instead of keeping the Vita's shape.")
                toggle("Widescreen (experimental)", \.widescreen, "widescreen", "Expands compatible 3D views on wide displays. For fixed artwork or movies, turn off both stretch and widescreen to preserve the original picture. Relaunch to apply.")
                if settings.widescreen {
                    Picker("Metal HUD protection", selection: Binding(get: { hudMode }, set: { value in
                        hudMode = value
                        UserDefaults.standard.set(value, forKey: "hinoki.hudMode.\(app.titleId)")
                        if VitaSession.titleId == app.titleId { v3k_set_metal_hud_mode(UInt32(value)) }
                    })) {
                        Text("Standard").tag(0)
                        Text("Extended").tag(2)
                        Text("Off").tag(1)
                    }
                    Text("Standard centers flat, blended overlays. Try Extended for stretched dialogue or icons. Turn protection off if effects or touch targets shift.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(get: { frameGeneration }, set: { on in
                frameGeneration = on
                FrameGeneration.set(on, for: app.titleId)
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Frame generation (experimental)")
                    Text("Interpolates game frames. Targets 60 FPS on a 60 Hz display with a 30 FPS game. On a 120 Hz display, it can target 90 FPS from 30 or 120 FPS from 60. Adds some display delay.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if frameGeneration {
                Picker("Metal frame generation target", selection: Binding(get: { metalFrameTarget }, set: { hz in
                    metalFrameTarget = hz
                    FrameGeneration.setMetalTarget(hz, for: app.titleId)
                })) {
                    Text("Automatic").tag(UInt32(0))
                    Text("60 FPS").tag(UInt32(60))
                    Text("90 FPS").tag(UInt32(90))
                    Text("120 FPS").tag(UInt32(120))
                }
                Toggle(isOn: Binding(get: { frameGenerationContinuous }, set: { on in
                    frameGenerationContinuous = on
                    FrameGeneration.setContinuous(on, for: app.titleId)
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Continuous frame generation")
                        Text("Keeps interpolating through uneven pacing and heat whenever the display has room. Uses more power.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Toggle(isOn: Binding(get: { preciseMath }, set: { on in
                preciseMath = on
                UserDefaults.standard.set(on, forKey: "v3k.preciseMath.\(app.titleId)")
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Precise shader math")
                    Text("Character models always use precise math. This also turns off fast math for lighting and effects: try it when they look too bright or flicker. A little slower.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(get: { !vertexRealignOff }, set: { on in
                vertexRealignOff = !on
                UserDefaults.standard.set(!on, forKey: "v3k.vertexRealignOff.\(app.titleId)")
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Vertex realignment")
                    Text("Fixes stretched or bent character models on iPhone. Turn it off if a character or object is missing or broken in this game.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker(selection: Binding(get: { rendererChoice }, set: { v in
                rendererChoice = v
                UserDefaults.standard.set(v, forKey: "v3k.renderer.\(app.titleId)")
            })) {
                Text("Same as Settings").tag("")
                Text("Vulkan (MoltenVK)").tag("vulkan")
                Text("Metal (experimental)").tag("metal")
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Renderer")
                    Text(Renderer.note)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker(selection: Binding(get: { pstvChoice }, set: { v in
                pstvChoice = v
                UserDefaults.standard.set(v, forKey: "v3k.pstv.\(app.titleId)")
            })) {
                Text("Same as Settings").tag(0)
                Text("On").tag(1)
                Text("Off").tag(2)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PS TV mode")
                    Text("Some games show a broken or oversized HUD in PS TV mode. Turn it off here for just this game.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Settings")
        } footer: {
            Text(settings.custom
                 ? "These settings apply only to \(app.title), from its next launch."
                 : "\(app.title) uses the global settings.")
        }
    }

    private var patchesSection: some View {
        Section {
            if !patchesDownloaded {
                Text("Download the community patches and cheats to see what's available for this game.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if patches.isEmpty {
                Text("There are no community patches for \(app.title) (\(app.titleId)). Settings › Patches lists every game that has one.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach($patches) { $patch in
                Toggle(isOn: Binding(get: { patch.enabled }, set: { on in
                    patch.enabled = on
                    _ = v3k_set_patch_enabled(patch.key, on)
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(patch.name)
                        Text(patch.appVersion.isEmpty ? "Any game version" : "For game version \(patch.appVersion)")
                            .font(.caption)
                            .foregroundStyle(patch.versionMatches ? Color.secondary : Color.orange)
                        if !patch.versionMatches {
                            Text("You have version \(app.version), so this patch won't apply. Install the matching game update.")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        if !patch.note.isEmpty { Text(patch.note).font(.caption2).foregroundStyle(.secondary) }
                    }
                }
            }
            downloadButton
            Button {
                zipImport = .patch
                importing = true
            } label: {
                Label("Import a patch file (.txt)", systemImage: "doc.badge.plus")
            }
        } header: {
            Text("Patches")
        } footer: {
            Text("Patches come from github.com/Vita3K/vita3k-patches and apply the next time the game starts. An imported patch file (Vita3K's .txt format) is always on; delete it from Files › Hinoki › patch to turn it off.")
        }
    }

    private var contentSection: some View {
        Section {
            LabeledRow("Update", value: content.update.isEmpty ? "None" : "v\(content.update) · \(size(content.updateBytes))")
            LabeledRow("DLC", value: content.dlc == 0 ? L("None") : "\(content.dlc) · \(size(content.dlcBytes))")
            if let progress = model.installProgress {
                // The library shows its own progress, but it is under this sheet
                VStack(alignment: .leading, spacing: 4) {
                    Text(progress.name).font(.footnote).lineLimit(1)
                    ProgressView(value: min(max(progress.percent, 0), 100), total: 100)
                }
            }
            Button {
                zipImport = .content
                importing = true
            } label: {
                Label("Install update or DLC", systemImage: "arrow.down.app")
            }
            .disabled(model.installProgress != nil)
            if !content.update.isEmpty {
                Button("Delete update", role: .destructive) {
                    _ = v3k_delete_game_content(app.titleId, true)
                    load()
                }
            }
            if content.dlc > 0 {
                Button("Delete all DLC", role: .destructive) {
                    _ = v3k_delete_game_content(app.titleId, false)
                    load()
                }
            }
        } header: {
            Text("Updates & DLC")
        } footer: {
            Text("Install update or DLC takes a .pkg, .vpk, .zip or a dumped folder (also + › Files in the library). Updates don't need a zRIF: they use the game's license.")
        }
        // The library asks for a DLC's license and reports the result, but the library is under this sheet,
        // and an alert there never showed: a DLC waited for an answer forever, an update finished unseen
        .alert("License needed", isPresented: Binding(get: { model.packageNeedingLicense != nil }, set: { _ in })) {
            TextField("zRIF", text: $zrifInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Install") {
                model.provideLicense(zrifInput)
                zrifInput = ""
            }
            Button("Install without", role: .cancel) {
                model.provideLicense("")
                zrifInput = ""
            }
        } message: {
            Text(licenseMessage)
        }
        .alert(model.lastMessage ?? "", isPresented: Binding(get: { model.lastMessage != nil && model.packageNeedingLicense == nil },
                                                             set: { if !$0 { model.lastMessage = nil } })) {
            Button("OK", role: .cancel) {
                model.lastMessage = nil
                load()
            }
        }
    }

    private var licenseMessage: String {
        guard let item = model.packageNeedingLicense else { return "" }
        let what = item.packageTitle.isEmpty ? item.name : item.packageTitle
        let text = item.packageKind == "dlc"
            ? L("This DLC needs its zRIF license key (updates don't need one). You can also put it in a .zrif file next to the .pkg, or add its work.bin first (+ › License file).")
            : L("This game needs its zRIF license key (updates don't need one). You can also put it in a .zrif file next to the .pkg, or add its work.bin first (+ › License file).")
        return "\(what)\n\(text)"
    }

    private func size(_ bytes: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private var downloadButton: some View {
        Button {
            downloadPatches()
        } label: {
            HStack {
                Label(patchesDownloaded ? "Update patches & cheats" : "Download patches & cheats", systemImage: "arrow.down.circle")
                if downloadingPatches { Spacer(); ProgressView() }
            }
        }
        .disabled(downloadingPatches)
    }

    private var cheatsSection: some View {
        Section {
            let shown = cheats.filter { $0.supported || showUnsupportedCheats }
            if !cheatsDownloaded {
                Text("Download the community patches and cheats (above) to see cheats for this game.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if cheats.isEmpty {
                Text("There are no cheats for \(app.title) (\(app.titleId)) in the database. You can add your own VitaCheat .psv file to Files › Hinoki › patch › cheats.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if let version = cheats.first(where: { !$0.versionMatches })?.gameVersion {
                Text("These cheats were written for game version \(version); you have \(app.version). They may do nothing, or the wrong thing.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            ForEach(shown) { cheat in
                Toggle(isOn: Binding(get: { cheat.enabled }, set: { on in
                    if let index = cheats.firstIndex(where: { $0.key == cheat.key }) { cheats[index].enabled = on }
                    _ = v3k_set_cheat_enabled(app.titleId, cheat.key, on)
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cheat.name)
                        if !cheat.supported {
                            Text("Uses a code type Hinoki can't run yet").font(.caption2).foregroundStyle(.orange)
                        } else if !cheat.author.isEmpty {
                            Text("by \(cheat.author)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!cheat.supported)
            }
            let unsupported = cheats.filter { !$0.supported }.count
            if unsupported > 0 {
                Toggle("Show \(unsupported) unsupported cheat\(unsupported == 1 ? "" : "s")", isOn: $showUnsupportedCheats)
                    .font(.footnote)
            }
            Button {
                zipImport = .cheat
                importing = true
            } label: {
                Label("Import a cheat file (.psv)", systemImage: "doc.badge.plus")
            }
        } header: {
            Text(cheats.isEmpty ? "Cheats" : "Cheats (\(cheats.filter(\.supported).count))")
        } footer: {
            Text("Cheats run while the game plays and apply the next time it starts. Back up your save first: a wrong cheat can corrupt it.")
        }
    }

    /// Macro buttons: the shared ones, or this game's own
    private var macrosSection: some View {
        Section {
            NavigationLink {
                MacroButtonsView(titleId: app.titleId, gameName: app.title)
            } label: {
                HStack {
                    Label("Macro buttons", systemImage: "square.grid.2x2")
                    Spacer()
                    Text(TouchMacro.gameHasOwn(app.titleId) ? "This game only" : "Shared")
                        .foregroundStyle(.secondary)
                }
            }
            NavigationLink {
                VitaButtonMapView(titleId: app.titleId)
            } label: {
                HStack {
                    Label(L("Controller buttons"), systemImage: "gamecontroller")
                    Spacer()
                    Text(UserDefaults.standard.array(forKey: VitaButtonMapView.gameKey(app.titleId)) != nil ? "This game only" : "Shared")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var modsSection: some View {
        Section {
            if mod.files > 0 {
                Toggle(isOn: Binding(get: { mod.enabled }, set: { on in
                    _ = v3k_set_mods_enabled(app.titleId, on)
                    load()
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use mods")
                        Text("\(mod.files) file\(mod.files == 1 ? "" : "s"), \(ByteCountFormatter.string(fromByteCount: Int64(mod.bytes), countStyle: .file))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            NavigationLink {
                ModCatalogView(titleId: app.titleId).environmentObject(model)
            } label: {
                Label("Find mods in the catalog", systemImage: "sparkles")
            }
            Button {
                zipImport = .mod
                importing = true
            } label: {
                Label("Install mod (zip or folder)", systemImage: "puzzlepiece.extension")
            }
            if mod.hasBackup {
                Button {
                    if !v3k_rollback_mods(app.titleId) { message = L("The previous mod setup couldn't be restored.") }
                    load()
                } label: {
                    Label("Restore previous mod setup", systemImage: "arrow.uturn.backward")
                }
            }
            if mod.files > 0 || mod.hasBackup {
                Button(role: .destructive) { confirmDeleteMods = true } label: {
                    Label("Delete mods", systemImage: "trash")
                }
            }
        } header: {
            Text("Mods")
        } footer: {
            Text("Files of a mod replace the game's files, like rePatch on a PS Vita: Vita rePatch mods work as they are. You can also copy files into Files › Hinoki › vita › ux0 › rePatch › \(app.titleId). Changes apply the next time the game starts.")
        }
    }

    private var storageSection: some View {
        Section {
            LabeledRow("Shader cache", value: shaderCacheBytes > 0 ? ByteCountFormatter.string(fromByteCount: Int64(shaderCacheBytes), countStyle: .file) : "Empty")
            if shaderCacheBytes > 0 {
                Button("Delete shader cache", role: .destructive) {
                    _ = v3k_delete_shader_cache(app.titleId)
                    load()
                }
            }
            Button {
                var text: UnsafeMutablePointer<CChar>?
                if let path = takeString(v3k_export_save_data(app.titleId, &text)) {
                    _ = takeString(text)
                    exportedSave = URL(fileURLWithPath: path)
                } else {
                    message = takeString(text)
                }
            } label: {
                Label("Export save data", systemImage: "square.and.arrow.up")
            }
            Button {
                zipImport = .save
                importing = true
            } label: {
                Label("Import save data (zip, folder or file)", systemImage: "square.and.arrow.down")
            }
            Button(role: .destructive) { confirmDeleteSave = true } label: {
                Label("Delete save data", systemImage: "externaldrive.badge.minus")
            }
        } header: {
            Text("Data")
        } footer: {
            Text("Deleting the shader cache only makes the next launch stutter while shaders compile again; do it if graphics break after an update. Exported saves are also kept in Files › Hinoki › Save Backups.\n\nImport takes a save from another Vita3K or a modded Vita, as a zip or a folder. From a Vita, export it decrypted first (VitaShell: \"Open decrypted\" on the save, or Vita Save Manager). The current save is backed up to Save Backups before it is replaced.")
        }
    }

    // MARK: Helpers

    private func load() {
        fixBackupAvailable = v3k_has_game_fix_backup(app.titleId)
        if let json = takeString(v3k_game_fix_json(app.titleId)), let data = json.data(using: .utf8) {
            gameFix = try? JSONDecoder().decode(GameFixInfo.self, from: data)
        }
        preciseMath = UserDefaults.standard.bool(forKey: "v3k.preciseMath.\(app.titleId)")
        frameGeneration = FrameGeneration.isOn(for: app.titleId)
        frameGenerationContinuous = FrameGeneration.isContinuous(for: app.titleId)
        hudMode = UserDefaults.standard.integer(forKey: "hinoki.hudMode.\(app.titleId)")
        metalFrameTarget = FrameGeneration.metalTarget(for: app.titleId)
        vertexRealignOff = UserDefaults.standard.bool(forKey: "v3k.vertexRealignOff.\(app.titleId)")
        pstvChoice = UserDefaults.standard.integer(forKey: "v3k.pstv.\(app.titleId)")
        rendererChoice = UserDefaults.standard.string(forKey: "v3k.renderer.\(app.titleId)") ?? ""
        if let json = takeString(v3k_game_settings_json(app.titleId)), let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(GameSettings.self, from: data) {
            settings = decoded
        }
        if let json = takeString(v3k_patches_json(app.titleId)), let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([GamePatch].self, from: data) {
            patches = decoded
        }
        patchesDownloaded = v3k_patches_downloaded()
        cheatsDownloaded = v3k_cheats_downloaded()
        if let json = takeString(v3k_cheats_json(app.titleId)), let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([GameCheat].self, from: data) {
            cheats = decoded
        }
        if let json = takeString(v3k_game_content_json(app.titleId)), let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(GameContent.self, from: data) {
            content = decoded
        }
        if let json = takeString(v3k_mod_info_json(app.titleId)), let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(ModInfo.self, from: data) {
            mod = decoded
        }
        shaderCacheBytes = v3k_shader_cache_bytes(app.titleId)
    }

    private func downloadPatches() {
        downloadingPatches = true
        Task.detached {
            var text: UnsafeMutablePointer<CChar>?
            _ = v3k_download_patches(&text)
            let summary = takeString(text)
            await MainActor.run {
                downloadingPatches = false
                load()
                message = summary
            }
        }
    }

    private func store(_ key: String, _ value: String) {
        _ = v3k_set_game_setting(app.titleId, key, value)
    }

    private func bind<T>(_ keyPath: WritableKeyPath<GameSettings, T>, _ key: String, _ text: @escaping (T) -> String) -> Binding<T> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in
            settings[keyPath: keyPath] = value
            store(key, text(value))
        })
    }

    @ViewBuilder
    private func toggle(_ title: String, _ keyPath: WritableKeyPath<GameSettings, Bool>, _ key: String, _ detail: String?) -> some View {
        Toggle(isOn: bind(keyPath, key) { $0 ? "true" : "false" }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func resolutionLabel(_ value: Double) -> String {
        let native = value == 1 ? " (native)" : (value == 4 ? " (4K)" : "")
        return "\(value.formatted())× — \(Int(960 * value))×\(Int(544 * value))\(native)"
    }
}

// MARK: - Sharing

struct ShareItem: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension GameApp {
    var playTimeText: String {
        guard playTime > 0 else { return "Not played yet" }
        let hours = playTime / 3600
        let minutes = (playTime % 3600) / 60
        if hours > 0 { return "Played \(hours) h \(minutes) min" }
        return "Played \(max(minutes, 1)) min"
    }
}

// MARK: - Every patch

struct PatchGame: Codable, Identifiable {
    let title: String
    let titleIds: [String]
    let installedTitleId: String
    let installedVersion: String
    var patches: [GamePatch]

    var id: String { title }
    var installed: Bool { !installedTitleId.isEmpty }
}

/// Every community patch, one section per game, with the games you have first
struct AllPatchesView: View {
    @State private var games: [PatchGame] = []
    @State private var downloaded = false
    @State private var downloading = false
    @State private var onlyInstalled = false
    @State private var search = ""
    @State private var message: String?

    private var shown: [PatchGame] {
        games.filter { game in
            (!onlyInstalled || game.installed)
                && (search.isEmpty || game.title.localizedCaseInsensitiveContains(search)
                    || game.titleIds.contains { $0.localizedCaseInsensitiveContains(search) })
        }
        .sorted { ($0.installed ? 0 : 1, $0.title) < ($1.installed ? 0 : 1, $1.title) }
    }

    var body: some View {
        List {
            Section {
                Button {
                    download()
                } label: {
                    HStack {
                        Label(downloaded ? "Update patches & cheats" : "Download patches & cheats", systemImage: "arrow.down.circle")
                        if downloading { Spacer(); ProgressView() }
                    }
                }
                .disabled(downloading)
                if downloaded {
                    Toggle("Only games I have", isOn: $onlyInstalled)
                    let total = games.reduce(0) { $0 + $1.patches.count }
                    let installed = games.filter(\.installed).count
                    Text("\(total) patches for \(games.count) games. You have \(installed) of these games.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("A patch applies only to the game version it was made for. Turn patches on here or from a game's settings; they apply the next time the game starts.")
            }

            ForEach($games) { $game in
                if shown.contains(where: { $0.id == game.id }) {
                    Section {
                        ForEach($game.patches) { $patch in
                            Toggle(isOn: Binding(get: { patch.enabled }, set: { on in
                                patch.enabled = on
                                _ = v3k_set_patch_enabled(patch.key, on)
                            })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(patch.name)
                                    Text(patch.appVersion.isEmpty ? "Any game version" : "For game version \(patch.appVersion)")
                                        .font(.caption)
                                        .foregroundStyle(!game.installed || patch.versionMatches ? Color.secondary : Color.orange)
                                    if game.installed && !patch.versionMatches {
                                        Text("You have version \(game.installedVersion): it won't apply")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text(game.title)
                            Spacer()
                            if game.installed {
                                Text("INSTALLED").font(.caption2.weight(.bold)).foregroundStyle(.green)
                            }
                        }
                    } footer: {
                        Text(game.titleIds.joined(separator: " · "))
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Game or title ID")
        .navigationTitle("Patches")
        .onAppear(perform: load)
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private func load() {
        downloaded = v3k_patches_downloaded()
        if let json = takeString(v3k_all_patches_json()), let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([PatchGame].self, from: data) {
            games = decoded
        }
    }

    private func download() {
        downloading = true
        Task.detached {
            var text: UnsafeMutablePointer<CChar>?
            _ = v3k_download_patches(&text)
            let summary = takeString(text)
            await MainActor.run {
                downloading = false
                load()
                message = summary
            }
        }
    }
}

/// This game's line in the downloadable game fixes list
struct GameFixInfo: Decodable {
    let note: String
    let settings: String
    var matches: Bool? = nil
}

/// How the GPU sees the game's memory (Settings › Graphics and per game)
enum MemoryMappingMode: String, CaseIterable, Identifiable {
    case doubleBuffer = "double-buffer"
    case nativeBuffer = "page-table"
    case off = "disabled"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .doubleBuffer: return "Double buffer"
        case .nativeBuffer: return "Native buffer"
        case .off: return "Off"
        }
    }
    var detail: String {
        switch self {
        case .doubleBuffer: return "Default and fastest. Use this unless a game looks wrong."
        case .nativeBuffer: return "Game and GPU share memory. Can fix stretched or broken 3D models; a little slower."
        case .off: return "Slowest. Only for games that break with the other two. Surface sync won't work."
        }
    }
}

struct SceneRun: Codable, Identifiable {
    struct Reading: Codable {
        let fps: Double
        let output: Double?
        let gap: Double
        let mib: Double
        let skips: Double?
        let shaders: Int?
        let thermal: Int
    }

    let id: UUID
    let date: Date
    let setup: String
    let build: String
    let report: String
    let readings: [Reading]
    var average: Double { readings.map(\.fps).reduce(0, +) / Double(max(1, readings.count)) }
    var peak: Double { readings.map(\.mib).max() ?? 0 }
    var gap: Double { readings.map(\.gap).max() ?? 0 }

    static func key(_ id: String, _ is3DS: Bool) -> String {
        "hinoki.runs.\(is3DS ? "3ds" : "vita").\(id)"
    }

    static func load(_ key: String) -> [Self] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SceneRun].self, from: data)) ?? []
    }

    static func save(_ runs: [Self], _ key: String) {
        if let data = try? JSONEncoder().encode(runs) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

private struct SceneLab: View {
    let app: GameApp
    @State private var runs: [SceneRun] = []
    @State private var reference: SceneRun?
    @State private var copied: UUID?
    private var key: String { SceneRun.key(app.titleId, app.is3DS) }

    var body: some View {
        List {
            Section {
                Text("Choose Benchmark scene in the game menu. Repeat the same scene after changing one setting. The last 12 runs stay here.")
                if let reference {
                    Text(reference.setup).bold()
                    Text(reference.report).font(.caption)
                    Button("Clear baseline") {
                        self.reference = nil
                        UserDefaults.standard.removeObject(forKey: key + ".baseline")
                    }
                }
            } header: { Text("Baseline") }
            ForEach(runs) { run in
                Section {
                    Text(run.setup).font(.headline)
                    Text(run.report).font(.subheadline)
                    if let reference, reference.id != run.id {
                        Text(delta(run, reference)).font(.caption.monospacedDigit())
                    }
                    SceneTrace(run: run)
                    Button("Use as baseline") {
                        reference = run
                        SceneRun.save([run], key + ".baseline")
                    }
                    Button(copied == run.id ? "Copied" : "Copy run as JSON") {
                        if let data = try? JSONEncoder().encode(run) {
                            UIPasteboard.general.string = String(decoding: data, as: UTF8.self)
                            copied = run.id
                        }
                    }
                } header: { Text(run.date.formatted()) }
                  footer: { Text(run.build) }
            }
        }
        .navigationTitle("Performance lab")
        .onAppear {
            runs = SceneRun.load(key)
            reference = SceneRun.load(key + ".baseline").first
        }
    }

    private func delta(_ run: SceneRun, _ baseline: SceneRun) -> String {
        var text = String(format: "%+.1f FPS · %+.1f MiB", run.average - baseline.average, run.peak - baseline.peak)
        if run.gap > 0 && baseline.gap > 0 {
            text += String(format: " · %+.1f ms peak gap", run.gap - baseline.gap)
        }
        return text
    }
}

private struct SceneTrace: View {
    let run: SceneRun
    @State private var index = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let ceiling = max(1, run.readings.map(\.fps).max() ?? 1)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(run.readings.indices, id: \.self) { i in
                    let value = run.readings[i].fps
                    Button { index = i } label: {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(index == i ? Color.accentColor : Color.secondary.opacity(0.45))
                            .frame(height: CGFloat(64 * value / ceiling))
                            .frame(maxWidth: .infinity, minHeight: 64, alignment: .bottom)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Sample \(i + 1), \(Int(value)) FPS")
                }
            }
            if run.readings.indices.contains(index) {
                let point = run.readings[index]
                Text(details(point)).font(.caption.monospacedDigit())
            }
        }
    }

    private func details(_ point: SceneRun.Reading) -> String {
        var parts = [String(format: "#%d  %.1f FPS", index + 1, point.fps), String(format: "%.0f MiB", point.mib)]
        if let output = point.output { parts.append(String(format: "%.0f presented", output)) }
        if point.gap > 0 { parts.append(String(format: "%.1f ms peak gap", point.gap)) }
        if let skips = point.skips { parts.append(String(format: "%.1f skipped/s", skips)) }
        if let shaders = point.shaders { parts.append("\(shaders) shaders") }
        let thermal = ["Nominal", "Fair", "Serious", "Critical"]
        if thermal.indices.contains(point.thermal) { parts.append(thermal[point.thermal]) }
        return parts.joined(separator: " · ")
    }
}

// A setup contains only allowlisted per-game preferences. No paths, saves or mod data.
private struct GameSetup: Codable {
    let format: Int
    let game: String
    let version: String
    let is3DS: Bool
    let profile: String
    let settings: [String: String]
    let controls: [String: String]
    let buttons: [Int]?
    let renderer: String
    let target: UInt32
    let generation: Bool
    let continuous: Bool
    let hud: Int

    static let graphics: [String: Set<String>] = [
        "graphics_api": ["2", "3"], "resolution_factor": Set((1...10).map { String($0) }),
        "texture_filter": ["0", "1", "2", "3", "4", "5"],
        "async_shader_compilation": ["0", "1"], "use_disk_shader_cache": ["0", "1"],
        "shaders_accurate_mul": ["0", "1"], "custom_textures": ["0", "1"]
    ]

    @MainActor static func capture(_ app: GameApp) -> Self? {
        let defaults = UserDefaults.standard
        let id = app.titleId
        var values: [String: String] = [:]
        if app.is3DS {
            for key in graphics.keys { values[key] = N3DSSettings.gameValue(key, for: id) }
        } else {
            guard let json = takeString(v3k_game_settings_json(id)),
                  let s = try? JSONDecoder().decode(GameSettings.self, from: Data(json.utf8)) else { return nil }
            if s.custom {
                values = ["resolution-multiplier": String(s.resolutionMultiplier),
                          "anisotropic-filtering": String(s.anisotropicFiltering),
                          "screen-filter": s.screenFilter, "widescreen": String(s.widescreen),
                          "stretch-display": String(s.stretchDisplay), "shader-cache": String(s.shaderCache),
                          "async-shaders": String(s.asyncShaders), "v-sync": String(s.vSync)]
            }
        }
        let result = Self(format: 1, game: id, version: app.version, is3DS: app.is3DS,
                          profile: defaults.string(forKey: GamePerformanceProfile.key(app)) ?? "custom",
                          settings: values, controls: app.is3DS ? N3DSControllerMapping.read(id) : [:],
                          buttons: app.is3DS ? nil : (defaults.array(forKey: VitaButtonMapView.gameKey(id)) as? [Int]),
                          renderer: app.is3DS ? "" : (defaults.string(forKey: Renderer.gameKey(id)) ?? ""),
                          target: app.is3DS ? 0 : FrameGeneration.metalTarget(for: id),
                          generation: !app.is3DS && FrameGeneration.isOn(for: id),
                          continuous: !app.is3DS && FrameGeneration.isContinuous(for: id),
                          hud: app.is3DS ? 0 : defaults.integer(forKey: "hinoki.hudMode.\(id)"))
        return result.valid(for: app) ? result : nil
    }

    @MainActor func valid(for app: GameApp) -> Bool {
        guard format == 1, !game.isEmpty, game == app.titleId, version == app.version,
              is3DS == app.is3DS, GamePerformanceProfile(rawValue: profile) != nil else { return false }
        if is3DS {
            guard settings.allSatisfy({ Self.graphics[$0.key]?.contains($0.value) == true }) else { return false }
            return controls.allSatisfy { key, value in
                if ["swapSticks", "invertCircle", "invertCStick"].contains(key) { return value == "1" }
                guard N3DSControllerMapping.Input(rawValue: key) != nil, let code = UInt32(value) else { return false }
                return code == 0 || N3DSKey(rawValue: code) != nil
            }
        }
        let keys: Set<String> = ["resolution-multiplier", "anisotropic-filtering", "screen-filter", "widescreen",
                                 "stretch-display", "shader-cache", "async-shaders", "v-sync"]
        guard settings.isEmpty || Set(settings.keys) == keys,
              CommunityCompat.applicable(settings, for: app).count == settings.count,
              ["", "metal", "vulkan"].contains(renderer), [0, 60, 90, 120].contains(target),
              (0...2).contains(hud) else { return false }
        if let buttons { return buttons.count == 15 && buttons.allSatisfy { (0...14).contains($0) } }
        return true
    }

    @MainActor func apply(_ app: GameApp) -> Bool {
        guard valid(for: app) else { return false }
        let defaults = UserDefaults.standard
        if is3DS {
            for key in Self.graphics.keys {
                v3k_n3ds_set_game_setting(game, key, settings[key] ?? "")
                guard N3DSSettings.gameValue(key, for: game) == settings[key] else { return false }
            }
            defaults.set(controls, forKey: N3DSControllerMapping.key(game))
        } else {
            for (key, value) in CommunityCompat.applicable(settings, for: app) {
                guard v3k_set_game_setting(game, key, value) else { return false }
            }
            defaults.set(buttons, forKey: VitaButtonMapView.gameKey(game))
            defaults.set(renderer, forKey: Renderer.gameKey(game))
            defaults.set(Int(target), forKey: "v3k.metalFGTarget.\(game)")
            defaults.set(continuous, forKey: FrameGeneration.continuousKey(game))
            defaults.set(generation, forKey: FrameGeneration.key(game))
            defaults.set(hud, forKey: "hinoki.hudMode.\(game)")
        }
        defaults.set(profile, forKey: GamePerformanceProfile.key(app))
        return true
    }
}

private struct SetupLibrary: View {
    let app: GameApp
    @State private var message = ""
    @State private var pending: GameSetup?
    @State private var revision = 0
    private var key: String { SceneRun.key(app.titleId, app.is3DS) + ".setup." }

    var body: some View {
        List {
            Section {
                Button("Copy current setup") {
                    guard let data = capture() else { return }
                    UIPasteboard.general.string = String(decoding: data, as: UTF8.self)
                    message = "Copied setup for \(app.titleId)."
                }
                Button("Preview from clipboard") {
                    guard let text = UIPasteboard.general.string, text.utf8.count <= 16384,
                          let setup = decode(Data(text.utf8)) else {
                        pending = nil
                        message = "Choose a valid setup for this game, console and version."
                        return
                    }
                    pending = setup
                    message = ""
                }
                if !message.isEmpty { Text(message).font(.caption) }
            } footer: {
                Text("Transfer profiles, graphics overrides and physical controller mappings. Vita also includes frame generation and HUD protection. Global settings, saves and mods stay on your device.")
            }
            if let setup = pending {
                Section {
                    Text(setup.profile.capitalized)
                    ForEach(setup.settings.keys.sorted(), id: \.self) { name in
                        Text("\(name)  ·  \(setup.settings[name] ?? "")").font(.caption)
                    }
                    if !app.is3DS {
                        Text(setup.renderer.isEmpty ? "Default renderer" : setup.renderer.capitalized)
                        Text(setup.generation ? "Frame generation · \(setup.target == 0 ? "Auto" : String(setup.target))" : "Frame generation off")
                    }
                    Text("Replaces the game's controller mapping. Applies on the next launch.")
                    Button("Apply and back up current setup") { install(setup) }
                    Button("Cancel", role: .cancel) { pending = nil }
                } header: { Text("Preview") }
            }
            ForEach(["A", "B", "Previous"], id: \.self) { slot in
                Section {
                    if let data = UserDefaults.standard.data(forKey: key + slot), let saved = decode(data) {
                        Button("Preview \(slot)") { pending = saved; message = "" }
                    }
                    if slot != "Previous" {
                        Button("Save current setup to \(slot)") {
                            guard let data = capture() else { return }
                            UserDefaults.standard.set(data, forKey: key + slot)
                            message = "Saved to \(slot)."
                            revision += 1
                        }
                    }
                } header: { Text(slot) }
            }.id(revision)
        }
        .navigationTitle("Game setups")
    }

    private func capture() -> Data? {
        guard let current = GameSetup.capture(app), let data = try? JSONEncoder().encode(current) else {
            message = "Unable to read this game's settings."
            return nil
        }
        return data
    }

    private func decode(_ data: Data) -> GameSetup? {
        guard let setup = try? JSONDecoder().decode(GameSetup.self, from: data), setup.valid(for: app) else { return nil }
        return setup
    }

    private func install(_ setup: GameSetup) {
        guard let data = capture(), let old = decode(data) else { return }
        if !app.is3DS && old.settings.isEmpty != setup.settings.isEmpty {
            message = "Match the Use settings for this game only switch first. This protects your other custom options."
            return
        }
        UserDefaults.standard.set(data, forKey: key + "Previous")
        if setup.apply(app) {
            message = "Setup applied for the next launch."
        } else {
            message = old.apply(app) ? "Unable to apply. Restored the previous setup." : "Restore failed. Check the Previous slot."
        }
        pending = nil
        revision += 1
    }
}
