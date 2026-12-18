// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

import Combine
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("v3k.theme") private var themeName = AppTheme.midnight.rawValue
    @ObservedObject private var cloud = CloudSaves.shared
    @State private var search = ""
    /// Set when the settings are shown inside the PS Vita home screen instead of as a sheet
    var onDone: (() -> Void)?

    var body: some View {
        CompatNavigationStack {
            List {
                if search.isEmpty {
                    ForEach(SettingsPage.groups, id: \.title) { group in
                        Section(L(group.title)) {
                            ForEach(group.pages) { page in row(page) }
                        }
                    }
                } else {
                    let found = SettingsPage.all.filter { $0.matches(search) }
                    if found.isEmpty {
                        Text("No settings match \u{201C}\(search)\u{201D}").foregroundStyle(.secondary)
                    }
                    ForEach(found) { page in row(page) }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search settings")
            .alert(model.lastMessage ?? "", isPresented: Binding(get: { model.lastMessage != nil }, set: { if !$0 { model.lastMessage = nil } })) {
                Button("OK", role: .cancel) { model.lastMessage = nil }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if onDone == nil {
                        Button("Done") { dismiss() }
                    }
                }
            }
            // Inside the PS Vita home screen the panel has its own title and close button
            .compatNavigationBarHidden(onDone != nil)
        }
        .tint(AppTheme(rawValue: themeName)?.accent ?? Theme.accent)
    }

    private func row(_ page: SettingsPage) -> some View {
        NavigationLink {
            page.destination
                .environmentObject(model)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: page.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(LinearGradient(colors: [page.color.opacity(0.82), page.color], startPoint: .top, endPoint: .bottom)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L(page.title))
                    Text(L(subtitle(page))).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .padding(.vertical, 2)
        }
    }

    /// A line of live state under some pages
    private func subtitle(_ page: SettingsPage) -> String {
        switch page.id {
        case "cloud":
            if let folder = cloud.folderName { return cloud.syncing ? "Syncing…" : "On · \(folder)" }
            return "Off · keep saves in iCloud Drive"
        default:
            return page.subtitle
        }
    }
}

/// One page of Settings: what it holds (for the list and the search) and what it shows
@MainActor
struct SettingsPage: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let color: Color
    let keywords: String
    let content: @MainActor () -> AnyView

    var destination: some View { content() }

    func matches(_ text: String) -> Bool {
        let words = text.lowercased().split(separator: " ")
        let haystack = (title + " " + subtitle + " " + L(title) + " " + L(subtitle) + " " + keywords).lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }

    struct Group {
        let title: String
        let pages: [SettingsPage]
    }

    static var all: [SettingsPage] { groups.flatMap(\.pages) }

    static let groups: [Group] = [
        Group(title: "General", pages: [
            page("appearance", "Appearance & music", "Theme, home screen, menu music", "paintbrush.fill", .pink,
                 "theme colour color accent home screen wallpaper background music song volume style vita bgm") {
                SettingsForm("Appearance & music") {
                    AppearanceSection()
                    MusicSection()
                }
            },
            page("storage", "Storage & files", "Where games and saves live, file picker", "externaldrive.fill", .gray,
                 "storage folder external drive usb ssd microsd built-in file picker files app location clear cache free up space temporary") {
                SettingsForm("Storage & files") {
                    StorageSection()
                    ClearCacheSection()
                }
            },
            page("mods", "Mod catalog", "The best mods for your PS Vita and 3DS games, one tap to install", "sparkles", .mint,
                 "mods mod catalog library download install translation english patch enhancement restoration rom hack layeredfs repatch luma") {
                AnyView(ModCatalogView())
            },
            page("recomp", "Recomp store", "Recompiled ports for iPhone; bring your own game files", "shippingbox.fill", .orange,
                 "recomp recompiled recompilation decompilation decomp port store native ipa sideload") {
                AnyView(RecompStoreView())
            },
            page("patcher", "Patch a game file", "xdelta, IPS, UPS and BPS patches, applied on the phone", "bandage.fill", .teal,
                 "patch patcher xdelta vcdiff ips ups bps rom hack translation apply file checksum sha") {
                AnyView(PatcherPage())
            },
            page("cloud", "Cloud saves", "", "icloud.fill", .blue,
                 "icloud drive cloud sync saves backup google drive onedrive dropbox other device ipad") {
                AnyView(CloudSavesView())
            },
        ]),
        Group(title: "PS Vita", pages: [
            page("vita-emulation", "Emulation, graphics & audio", "Resolution, filters, CPU, shaders, system language, game audio", "cpu.fill", .indigo,
                 "resolution upscale filter fsr fxaa anisotropic shader cache async cpu fast thermal keep cool textures pvrtc v-sync vsync fps 60 language enter button circle cross pstv ps tv audio volume performance overlay hud") {
                SettingsForm("Emulation, graphics & audio") { EmulationSections() }
            },
            page("vita-controls", "Controls", "Touch controls, sticks, macros, controller mapping", "gamecontroller.fill", .orange,
                 "touch controls opacity size theme sticks floating screen halves zones touch area reach macro buttons aim haptics vibrate portrait tv mode rear touchpad motion gyro controller mapping keyboard") {
                SettingsForm("PS Vita controls") { TouchControlsSection() }
            },
            page("vita-multiplayer", "Multiplayer", "Ad hoc play between phones", "person.2.fill", .green,
                 "multiplayer ad hoc adhoc network wifi local play friends ip address") {
                SettingsForm("Multiplayer") {
                    MultiplayerSection()
                    AdhocSection()
                }
            },
            page("vita-patches", "Patches", "Game patches from the Vita3K patch list", "bandage.fill", .red,
                 "patches fixes 60fps cheats mods") {
                AnyView(AllPatchesView())
            },
            page("vita-plugins", "Plugins", "taiHEN plugins: DLC loaders, ports, homebrew", "puzzlepiece.extension.fill", .purple,
                 "plugins suprx skprx taihen kubridge dlc ports homebrew") {
                AnyView(PluginsView())
            },
        ]),
        Group(title: "Nintendo 3DS", pages: [
            page("3ds", "Nintendo 3DS", "Keys, screens, controls, graphics, fast forward", "rectangle.split.1x2.fill", Color(red: 0.85, green: 0.15, blue: 0.2),
                 "3ds nintendo azahar keys aes seeddb encrypted cia screens layout swap controls circle pad resolution texture filter async presentation battery quality fast forward save states new 3ds region cpu clock jit volume stretching") {
                AnyView(N3DSSettingsView())
            },
            page("3ds-online", "Online play", "3DS local wireless over the internet", "globe", .green,
                 "3ds online play multiplayer room host join internet local wireless download play trade friends") {
                SettingsForm("Online play") { N3DSOnlineSections() }
            },
        ]),
        Group(title: "Performance", pages: [
            page("memory", "Memory & RAM helpers", "More memory for heavy games, RAM checker", "memorychip.fill", .teal,
                 "memory ram helpers extensions jetsam limit increased memory limit checker crash") {
                SettingsForm("Memory & RAM helpers") { MemorySection() }
            },
            page("jit", "JIT", "StikDebug, built-in JIT, status", "bolt.fill", .yellow,
                 "jit stikdebug debugger built-in jit livecontainer strata sidestore speed") {
                SettingsForm("JIT") { JITSection() }
            },
        ]),
        Group(title: "About", pages: [
            page("updates", "Updates", "Check for a new version, install it", "arrow.down.circle.fill", .green,
                 "update updates new version release install download github livecontainer trollstore sidestore altstore") {
                SettingsForm("Updates") { UpdatesSection() }
            },
            page("about", "About Hinoki", "Version, logs, credits, Discord", "info.circle.fill", .gray,
                 "about version logs log crash report credits vita3k tsubomi azahar discord ko-fi support") {
                SettingsForm("About Hinoki") {
                    AboutSection()
                    CreditsSection()
                }
            },
        ]),
    ]

    private static func page<Content: View>(_ id: String, _ title: String, _ subtitle: String, _ symbol: String, _ color: Color,
                                            _ keywords: String, @ViewBuilder _ content: @escaping @MainActor () -> Content) -> SettingsPage {
        SettingsPage(id: id, title: title, subtitle: subtitle, symbol: symbol, color: color, keywords: keywords, content: { AnyView(content()) })
    }
}

/// A settings page made of the sections below, with the library's message alert
struct SettingsForm<Content: View>: View {
    @EnvironmentObject var model: LibraryModel
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Form { content }
            .navigationTitle(L(title))
            .navigationBarTitleDisplayMode(.inline)
            .alert(model.lastMessage ?? "", isPresented: Binding(get: { model.lastMessage != nil }, set: { if !$0 { model.lastMessage = nil } })) {
                Button("OK", role: .cancel) { model.lastMessage = nil }
            }
    }
}

// MARK: - Appearance

struct AppearanceSection: View {
    @AppStorage("v3k.theme") private var themeName = AppTheme.midnight.rawValue
    @AppStorage("v3k.animatedBackground") private var animatedBackground = true
    @AppStorage("v3k.vitaHome") private var vitaHome = false
    @AppStorage("v3k.vitaHome.lockScreen") private var vitaLockScreen = true
    @AppStorage("v3k.vitaHome.theme") private var vitaTheme = VitaTheme.defaultId

    var body: some View {
        Section("Appearance") {
            Toggle(isOn: $vitaHome) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PS Vita home screen (beta)")
                    Text("The Vita's home screen in landscape: bubbles on pages you swipe sideways, the start screen and LiveArea you peel away from the top-right corner, each game's own LiveArea, gate and manual, and the Vita's font and themes from your firmware.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if vitaHome {
                Toggle("Start screen", isOn: $vitaLockScreen)
                Picker("Vita theme", selection: $vitaTheme) {
                    ForEach(VitaTheme.installed()) { theme in
                        Text(theme.name).tag(theme.id)
                    }
                }
                .onValueChange(of: vitaTheme) { _, _ in MenuMusic.shared.settingsChanged() }
                Text("Themes installed in Hinoki (ux0/theme) show up here, with their wallpapers.")
                    .font(.caption).foregroundStyle(.secondary)
                VitaCustomThemeButtons(selection: $vitaTheme)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 12)], spacing: 12) {
                ForEach(AppTheme.allCases) { theme in
                    ThemeSwatch(theme: theme, selected: themeName == theme.rawValue) {
                        themeName = theme.rawValue
                    }
                }
            }
            .padding(.vertical, 4)
            Toggle(isOn: $animatedBackground) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Animated background")
                    Text("Moving light and particles for each theme, with a little tilt. Off when Reduce Motion is on.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ThemeSwatch: View {
    let theme: AppTheme
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(theme.background)
                    .overlay(Circle().fill(theme.accentGradient).frame(width: 22, height: 22))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(selected ? theme.accent : Color.white.opacity(0.15), lineWidth: selected ? 2.5 : 1)
                    )
                    .frame(height: 54)
                Text(theme.name).font(.caption2).foregroundStyle(.primary)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Music

struct MusicSection: View {
    @AppStorage("v3k.musicEnabled") private var musicEnabled = true
    @AppStorage("v3k.musicVolume") private var musicVolume = 0.6
    @AppStorage("v3k.musicStyle") private var musicStyle = -1
    @AppStorage("v3k.vitaMusic") private var vitaMusic = false

    var body: some View {
        Section {
            Toggle("Menu music", isOn: $musicEnabled)
            if musicEnabled {
                Toggle(isOn: $vitaMusic) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use the PS Vita home music")
                        Text("Plays the home music from your firmware (or from the selected Vita theme) instead of the songs made on your device. Needs the firmware installed; the other songs come back when it isn't found.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker("Style", selection: $musicStyle) {
                    Text("Mix of everything").tag(-1)
                    ForEach(musicStyles.indices, id: \.self) { index in
                        Text(musicStyles[index].name).tag(index)
                    }
                }
                VStack(alignment: .leading) {
                    Text("Volume: \(Int(musicVolume * 100))%")
                    Slider(value: $musicVolume, in: 0...1, step: 0.05)
                }
                Button {
                    MenuMusic.shared.skip()
                } label: {
                    Label("Next song", systemImage: "forward.fill")
                }
            }
        } header: {
            Text("Music")
        } footer: {
            Text("Original songs composed on your device, a new one every time. Music stops when a game starts and stays quiet while another app is playing audio.")
        }
        .onValueChange(of: musicEnabled) { _, _ in MenuMusic.shared.settingsChanged() }
        .onValueChange(of: musicVolume) { _, _ in MenuMusic.shared.settingsChanged() }
        .onValueChange(of: vitaMusic) { _, _ in MenuMusic.shared.settingsChanged() }
        .onValueChange(of: musicStyle) { _, _ in
            MenuMusic.shared.settingsChanged()
            MenuMusic.shared.skip()
        }
    }
}

// MARK: - Storage

struct StorageSection: View {
    @EnvironmentObject var model: LibraryModel
    @State private var picking = false
    @AppStorage("v3k.builtInPicker") private var builtInPicker = false

    private var locationName: String {
        guard model.storage.custom else { return "This device" }
        let url = URL(fileURLWithPath: model.storage.path)
        return url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent
    }

    var body: some View {
        Section {
            LabeledRow("Location", value: locationName)
            if model.storage.totalBytes > 0 {
                LabeledRow("Free", value: model.storage.freeText)
                LabeledRow("Used", value: model.storage.usedText)
            }
            if !model.storage.note.isEmpty {
                Label(model.storage.note, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            Button {
                picking = true
            } label: {
                Label("Choose folder or drive…", systemImage: "externaldrive.badge.plus")
            }
            .disabled(model.storageBusy)
            if model.storage.custom {
                Button {
                    model.useInternalStorage()
                } label: {
                    Label("Use this device's storage", systemImage: "iphone")
                }
                .disabled(model.storageBusy)
            }
            if model.storageBusy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Moving storage…").foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $builtInPicker) {
                Label("Built-in file picker", systemImage: "folder.badge.gearshape")
            }
        } header: {
            Text("Storage")
        } footer: {
            Text("Games, saves and firmware live here. Pick a folder on this device or on an external drive (USB-C SSD, thumb drive, microSD reader). Firmware is copied over automatically. You can also copy an existing Vita3K folder (with ux0 inside) onto the drive and pick it. Keep the drive connected while playing.\n\nBuilt-in file picker: imports pick from Hinoki's folder (Files app › On My iPhone › Hinoki) instead of the system picker. Turn it on if the system picker doesn't open or won't import, which happens with some developer-certificate signing.")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                model.chooseStorage(url)
            }
        }
    }
}

// MARK: - Clear cache

/// The iOS side of "Clear cache"; the emulator's own folders are listed in the bridge
private enum SystemCache {
    static func items() -> [URL] {
        let fm = FileManager.default
        func contents(_ folder: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
        var list = contents(fm.temporaryDirectory)
        // Metal's own cache in this folder is left alone: it is in use while the app runs
        for url in contents(fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]) {
            let name = url.lastPathComponent
            if name == "VitaMusic" || (name.hasPrefix("libretro-3ds-") && name.hasSuffix(".txt")) {
                list.append(url)
            }
        }
        // Copies iOS makes of files opened in Hinoki from other apps
        list += contents(fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox"))
        return list
    }

    static func size(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        func fileSize(_ file: URL) -> Int64 {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { return 0 }
            return Int64(values.totalFileAllocatedSize ?? 0)
        }
        var total = fileSize(url)
        if let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let file as URL in walk { total += fileSize(file) }
        }
        return total
    }

    /// Bytes that can be cleared, or nil while the emulator is busy
    static func measure() -> Int64? {
        let core = v3k_cache_bytes()
        guard core >= 0 else { return nil }
        return items().reduce(Int64(core)) { $0 + size($1) }
    }

    /// Bytes freed, or nil (and nothing removed) while the emulator is busy
    static func clear() -> Int64? {
        let core = v3k_clear_cache()
        guard core >= 0 else { return nil }
        var freed = Int64(core)
        for url in items() {
            let bytes = size(url)
            if (try? FileManager.default.removeItem(at: url)) != nil { freed += bytes }
        }
        return freed
    }
}

struct ClearCacheSection: View {
    @EnvironmentObject var model: LibraryModel
    @State private var found: Int64?
    @State private var working = false
    @State private var confirming = false
    @State private var result = ""

    private static func text(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        Section {
            LabeledRow("Can be cleared", value: found.map(Self.text) ?? "—")
            Button(role: .destructive) {
                confirming = true
            } label: {
                Label("Clear cache", systemImage: "trash")
            }
            .disabled(working || model.storageBusy || model.isImporting)
            if working {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Working…").foregroundStyle(.secondary)
                }
            }
            if !result.isEmpty {
                Text(result).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Cache")
        } footer: {
            Text("Removes compiled shaders, temporary files, copies of files opened from other apps, and leftovers of interrupted installs. Games, updates, DLC, saves, save backups, licenses, keys, mods, texture packs and settings are kept.")
        }
        .alert("Clear cache?", isPresented: $confirming) {
            Button("Clear", role: .destructive) { clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your games and saves are kept. Games compile their shaders again, so expect some stutter at first. A file you sent to Hinoki from another app and haven't imported yet is removed too.")
        }
        .onAppear { measure() }
    }

    private func measure() {
        guard !working, !model.isImporting else { return }
        Task {
            found = await Task.detached(priority: .utility) { SystemCache.measure() }.value
        }
    }

    private func clear() {
        guard !model.isImporting, !model.storageBusy else { return }
        working = true
        result = ""
        Task {
            let freed = await Task.detached(priority: .userInitiated) { SystemCache.clear() }.value
            working = false
            if let freed {
                result = "Freed \(Self.text(freed))."
                measure()
            } else {
                result = "Hinoki is busy. Try again when the install or compression is done."
            }
        }
    }
}

// MARK: - Touch controls

struct TouchControlsSection: View {
    @AppStorage("v3k.touchOpacity") private var touchOpacity = 0.6
    @AppStorage("v3k.touchScale") private var touchScale = 1.0
    @AppStorage("v3k.touchHideWithController") private var hideWithController = true
    @AppStorage("v3k.touchHaptics") private var touchHaptics = true
    @AppStorage("v3k.portraitMode") private var portraitMode = true
    @AppStorage("v3k.tvMode") private var tvMode = true
    @AppStorage("v3k.controllerTheme") private var controllerTheme = ControllerTheme.classic.rawValue
    @AppStorage("v3k.touchStickStyle") private var stickStyle = StickStyle.fixed.rawValue
    @AppStorage("v3k.touchReach") private var touchReach = TouchReach.exact.rawValue
    @EnvironmentObject var model: LibraryModel
    @State private var layoutCustomized = TouchLayout.isCustomized

    @AppStorage("v3k.quickStateShortcuts") private var quickStateShortcuts = false

    var body: some View {
        Section {
            Picker("Theme", selection: $controllerTheme) {
                ForEach(ControllerTheme.allCases) { theme in
                    Text(theme.name).tag(theme.rawValue)
                }
            }
            VStack(alignment: .leading) {
                Text("Opacity: \(Int(touchOpacity * 100))%")
                Slider(value: $touchOpacity, in: 0.2...1, step: 0.05)
            }
            VStack(alignment: .leading) {
                Text("Size: \(Int(touchScale * 100))%")
                Slider(value: $touchScale, in: 0.7...1.4, step: 0.05)
            }
            Picker(selection: $stickStyle) {
                ForEach(StickStyle.allCases) { style in
                    Text(style.name).tag(style.rawValue)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sticks")
                    Text(stickStyle == StickStyle.zones.rawValue
                         ? "No sticks drawn: drag anywhere on the left or right half. Those halves no longer touch the Vita screen; switch back for games that need it."
                         : stickStyle == StickStyle.floating.rawValue
                         ? "The stick starts wherever your thumb lands near it."
                         : "The sticks stay where they're drawn.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker(selection: $touchReach) {
                ForEach(TouchReach.allCases) { reach in
                    Text(reach.name).tag(reach.rawValue)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Button touch area")
                    Text("How close to a button a tap must land. Near or generous: a tap just beside a button presses the closest one.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            NavigationLink {
                MacroButtonsView()
            } label: {
                Label("Macro buttons", systemImage: "square.stack.3d.up")
            }
            NavigationLink {
                AdvancedTouchView()
            } label: {
                Label("Advanced touch", systemImage: "hand.draw")
            }
            NavigationLink {
                StickDeadZoneView()
            } label: {
                Label("Stick dead zones", systemImage: "dot.circle.and.hand.point.up.left.fill")
            }
            Toggle("Hide when a controller is connected", isOn: $hideWithController)
            Toggle("Vibrate on press", isOn: $touchHaptics)
            Toggle(isOn: Binding(get: { DualSenseExtras.enabled }, set: {
                UserDefaults.standard.set($0, forKey: DualSenseExtras.key)
                DualSenseExtras.shared.settingChanged()
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("DualSense light and triggers")
                    Text("In a game, a DualSense's light bar takes the system's colour (blue for PS Vita, red for 3DS) and its triggers give a light click where the press registers.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $tvMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("TV mode")
                    Text("With a TV connected (Screen Mirroring / AirPlay or a cable), a PS Vita game plays on the TV only and the phone becomes the controller. A 3DS game puts its top screen on the TV and keeps the bottom (touch) screen on the phone. Off: the TV mirrors the phone. Takes effect when a game starts; after turning it on, reconnect the TV if it is already mirroring.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $portraitMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Portrait mode")
                    Text("Hold the phone upright to play with the game at the top and the controls below it. Landscape stays as it is; each has its own control layout.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(get: { model.settings.motion }, set: { value in
                model.settings.motion = value
                model.setBool("motion", value)
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Motion controls")
                    Text("Tilting the iPhone (or a controller with motion sensors) moves the Vita's gyroscope and accelerometer.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if layoutCustomized {
                Button("Reset control layout") {
                    TouchLayout.resetAll()
                    layoutCustomized = false
                }
            }
            NavigationLink {
                VitaButtonMapView()
            } label: {
                Label("Button mapping", systemImage: "gamecontroller")
            }
            NavigationLink {
                TurboButtonsView()
            } label: {
                LabeledRow(L("Turbo buttons"), value: TurboButtonsView.mask == 0 && TurboButtonsView.stickyMask == 0 ? L("Off") : L("On"))
            }
            Picker(selection: Binding(get: { UserDefaults.standard.object(forKey: "v3k.touchpadPort") as? Int ?? -1 }, set: {
                UserDefaults.standard.set($0, forKey: "v3k.touchpadPort")
                v3k_set_touchpad_port(Int32($0))
            })) {
                Text(L("Same as the screen")).tag(-1)
                Text(L("Front touchscreen")).tag(0)
                Text(L("Rear touchpad")).tag(1)
            } label: {
                described("Controller touchpad", "Where a DualSense or DualShock 4 touchpad touches the Vita. Rear lets you use the front on the screen and the rear on the pad at the same time.")
            }
            Toggle("Quick-state shortcuts", isOn: $quickStateShortcuts)
        } header: {
            Text("Controls")
        } footer: {
            Text("Quick-state shortcuts, with a controller, in PS Vita and 3DS games: hold Select + L to save the quick state or Select + R to load it. Holding Select + Start opens the menu in both.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Touch control changes apply the next time a game starts. In game, HOME (bottom left, where a Vita's PS button is) opens the quick menu: pause, screenshot, rear touchpad, hide or show the controls, edit the layout (drag and pinch to move and resize buttons), performance overlay and quit. With a controller, press Home/PS or hold Select + Start.")
        }
    }
}

// MARK: - Multiplayer

/// Local (ad hoc) play between phones. Games find each other by broadcasting on the network, which
/// iOS blocks for sideloaded apps, so each phone also sends straight to the addresses typed here.
struct MultiplayerSection: View {
    @AppStorage("v3k.adhocPeers") private var peers = ""
    @State private var ownAddress = MultiplayerSection.wifiAddress()

    var body: some View {
        Section {
            LabeledRow("This phone", value: ownAddress ?? "Not on Wi-Fi")
            TextField("Other player's IP, e.g. 192.168.1.23", text: $peers)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("Multiplayer (experimental)")
        } footer: {
            Text("Local ad hoc play with other Hinoki players: both phones on the same Wi-Fi, or one joined to the other's Personal Hotspot. Type the other phone's address (shown above on that phone) on at least one of them; several addresses can be separated by commas. Then start the game's ad hoc / local mode on both, and allow Local Network access when iOS asks. Games that use Sony's ad hoc matching library don't connect yet.")
        }
        .onAppear { ownAddress = MultiplayerSection.wifiAddress() }
    }

    /// The phone's Wi-Fi address (or its Personal Hotspot address when it shares one)
    static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var found: [String: String] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let sa = entry.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                found[name] = String(cString: host)
            }
        }
        return found["en0"] ?? found.first(where: { $0.key.hasPrefix("bridge") })?.value
    }
}

// MARK: - Emulation

struct EmulationSections: View {
    @EnvironmentObject var model: LibraryModel
    @AppStorage(Renderer.globalKey) private var renderer = "vulkan"
    @AppStorage("v3k.keepCool") private var keepCool = true
    @AppStorage("v3k.nativeTextures") private var nativeTextures = true
    @State private var confirmClearShaders = false

    private let resolutions = VitaResolution.factors
    private let anisotropy = [1, 2, 4, 8, 16]
    private let filters = ["Nearest", "Bilinear", "Bicubic", "FXAA", "SMAA", "FSR", "MetalFX"]

    var body: some View {
        Section {
            Picker("Internal resolution", selection: binding(\.resolutionMultiplier) { model.setNumber("resolution-multiplier", $0) }) {
                ForEach(resolutions, id: \.self) { value in
                    Text(label(for: value)).tag(value)
                }
            }
            Toggle(isOn: binding(\.fpsHack) { model.setBool("fps-hack", $0) }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("60 FPS mode")
                    Text("Runs 30 FPS games at 60 when possible. Some games then run 2× too fast: turn it off for those (per game). A game's own 60 FPS patch is safer when there is one.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Resolution & frame rate")
        } footer: {
            Text("Try 1.5× or 2× for speed. For a sharper picture at lower cost, pair a lower resolution with MetalFX. At 10× the GPU draws 100 times as many pixels as at 1×. Above 4×, available memory can limit the scale at launch. Check the performance overlay for the active scale.")
        }

        Section("Graphics") {
            Picker(selection: $renderer) {
                Text("Vulkan (MoltenVK)").tag("vulkan")
                Text("Metal (experimental)").tag("metal")
            } label: {
                described("Renderer", Renderer.note)
            }
            Picker(selection: binding(\.screenFilter) { model.setString("screen-filter", $0) }) {
                ForEach(filters, id: \.self) { Text($0).tag($0) }
            } label: {
                described("Screen filter", "How the picture is scaled to your screen. Nearest: sharp pixels. Bilinear: smooth. Bicubic: smoother. FXAA: smooths jagged edges. SMAA: smooths jagged edges more cleanly than FXAA, a little more GPU work. FSR: AMD upscaling, sharper than Bilinear at a small GPU cost. MetalFX: Apple's upscaler, made for iPhone and iPad GPUs.")
            }
            Picker(selection: binding(\.anisotropicFiltering) { model.setNumber("anisotropic-filtering", Double($0)) }) {
                ForEach(anisotropy, id: \.self) { Text("\($0)×").tag($0) }
            } label: {
                described("Anisotropic filtering", "Sharper floors and walls seen at an angle. Higher costs a little GPU.")
            }
            Toggle(isOn: binding(\.vSync) { model.setBool("v-sync", $0) }) {
                described("V-Sync", "On: every frame waits for the screen (smoothest, no skipped frames). Off: the game never waits for the screen; a frame the screen can't take yet is skipped. Turn off for games that slow down or stutter with it on. Applies from the next game launch.")
            }
            Toggle(isOn: binding(\.textureCache) { model.setBool("texture-cache", $0) }) {
                described("Texture cache", "Reuses textures instead of reloading them. Faster; turn off only if textures look wrong.")
            }
            Toggle(isOn: binding(\.highAccuracy) { model.setBool("high-accuracy", $0) }) {
                described("High accuracy", "Draws blending and effects more exactly. Fixes some graphics, costs speed.")
            }
            Picker(selection: binding(\.mappingMode) { mode in
                model.settings.memoryMapping = mode != "disabled"
                model.settings.nativeBuffer = mode == "page-table"
                model.setString("memory-mapping-mode", mode)
            }) {
                ForEach(MemoryMappingMode.allCases) { Text($0.title).tag($0.rawValue) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Memory mapping")
                    Text(MemoryMappingMode(rawValue: model.settings.mappingMode)?.detail ?? "")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: binding(\.stretchDisplay) { model.setBool("stretch-display", $0) }) {
                described("Stretch to screen", "Fills the whole screen instead of keeping the Vita's shape.")
            }
            Toggle(isOn: binding(\.surfaceSync) { model.setBool("surface-sync", $0) }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Surface sync")
                    Text(model.settings.memoryMapping
                         ? "Lets games read back what they drew (bloom, reflections, lighting). Costs speed and breaks some games, so it's best turned on per game."
                         : "Needs GPU memory mapping, which is off: turn that on for surface sync to work.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }

        Section {
            Toggle(isOn: binding(\.asyncShaders) { model.setBool("async-shaders", $0) }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compile shaders in the background")
                    Text("Less stutter when new things appear. They can be missing for a moment.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $nativeTextures) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Native compressed textures")
                    Text("The GPU reads the PS Vita's compressed (PVRTC) textures as they are, instead of a copy 8 to 16 times larger: less memory, less stutter when new areas load, less heat. Turn off if textures look wrong in a game. Applies from the next game launch.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $keepCool) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep the phone cool")
                    Text("Less heat and battery use, a bit less top speed. The game's background threads and shader compiling stay on the efficiency cores. At the first sign of warmth (or in Low Power Mode) it eases off more, before the phone gets hot: the renderer steps down and FSR, Bicubic, FXAA or SMAA become Bilinear until it cools. Applies from the next game launch.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Performance")
        } footer: {
            Text("Game Mode and the fast CPU cores are used automatically.")
        }

        Section {
            Toggle(isOn: binding(\.shaderCache) { model.setBool("shader-cache", $0) }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shader cache")
                    Text("Saves compiled shaders, so the next launch stutters less.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: binding(\.showCompileShaders) { model.setBool("show-compile-shaders", $0) }) {
                described("Show shader compile progress", "Shows a bar while saved shaders load at game start.")
            }
            Toggle(isOn: binding(\.importTextures) { model.setBool("import-textures", $0) }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Texture packs")
                    Text("Uses HD or translation texture packs from the textures › <title ID> folder.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("Clear all shader caches", role: .destructive) { confirmClearShaders = true }
        } header: {
            Text("Shaders & textures")
        } footer: {
            Text("Clearing the caches can fix games whose graphics broke after an update; each game compiles its shaders again the next time.")
        }
        .alert("Clear all shader caches?", isPresented: $confirmClearShaders) {
            Button("Clear", role: .destructive) {
                for app in model.apps { _ = v3k_delete_shader_cache(app.titleId) }
            }
            Button("Cancel", role: .cancel) {}
        }

        Section("System") {
            Picker("System language", selection: binding(\.sysLang) { model.setNumber("sys-lang", Double($0)) }) {
                ForEach(Self.languages, id: \.0) { Text($0.1).tag($0.0) }
            }
            Picker("Confirm button", selection: binding(\.sysButton) { model.setNumber("sys-button", Double($0)) }) {
                Text("✕ (Western games)").tag(1)
                Text("○ (Japanese games)").tag(0)
            }
            Toggle(isOn: binding(\.cpuOpt) { model.setBool("cpu-opt", $0) }) {
                described("CPU optimisations", "Much faster. Turn off only to test a game that breaks.")
            }
            Toggle(isOn: binding(\.pstvMode) { model.setBool("pstv-mode", $0) }) {
                described("PS TV mode", "Tells games they run on a PS TV. Some then use the controller's extra buttons: the touch controls add L2, R2, L3 and R3 while it's on. Touch-only games may refuse to start, and some games draw their HUD wrong. Applies to every game; a game's own page can turn it off for that game.")
            }
            Toggle(isOn: Binding(get: { UserDefaults.standard.bool(forKey: GamePerformanceProfile.travelKey) }, set: {
                UserDefaults.standard.set($0, forKey: GamePerformanceProfile.travelKey)
            })) {
                described("Travel mode", "Every game runs with the Battery profile (less heat, longer play), Instant replay pauses. Low Power Mode turns it on by itself. Turn it off to go back to each game's own profile.")
            }
            Toggle(isOn: Binding(get: { UserDefaults.standard.bool(forKey: InstantReplay.key) }, set: {
                UserDefaults.standard.set($0, forKey: InstantReplay.key)
                if !$0 { InstantReplay.shared.gameEnded() }
            })) {
                described("Instant replay", "Keeps the last 30 seconds of play so Save clip in the game menu can turn them into a video. Uses a little more battery.")
            }
            NavigationLink {
                PerformanceOverlaySettings()
            } label: {
                LabeledRow("Performance overlay", value: UserDefaults.standard.bool(forKey: "v3k.hud.enabled") ? "On" : "Off")
            }
        }

        Section("Game audio") {
            VStack(alignment: .leading) {
                Text("Volume: \(model.settings.audioVolume)%")
                Slider(value: Binding(
                    get: { Double(model.settings.audioVolume) },
                    set: { model.settings.audioVolume = Int($0) }
                ), in: 0...100, step: 5, onEditingChanged: { editing in
                    if !editing { model.setNumber("audio-volume", Double(model.settings.audioVolume)) }
                })
            }
            Toggle(isOn: binding(\.ngsEnable) { model.setBool("ngs-enable", $0) }) {
                described("NGS audio", "The Vita's sound mixer, used by many games for music and effects. Turn off only if a game hangs on audio (it will be silent).")
            }
        }
    }

    private static let languages: [(Int, String)] = [
        (1, "English (US)"), (18, "English (UK)"), (0, "Japanese"), (2, "French"), (3, "Spanish"), (4, "German"),
        (5, "Italian"), (6, "Dutch"), (7, "Portuguese (Portugal)"), (17, "Portuguese (Brazil)"), (8, "Russian"),
        (9, "Korean"), (10, "Chinese (Traditional)"), (11, "Chinese (Simplified)"), (12, "Finnish"), (13, "Swedish"),
        (14, "Danish"), (15, "Norwegian"), (16, "Polish"), (19, "Turkish"),
    ]

    private func label(for value: Double) -> String {
        let native = "\(Int(960 * value))×\(Int(544 * value))"
        let factor = value == value.rounded() ? "\(Int(value))×" : "\(value)×"
        return "\(factor) (\(native)\(value == 4 ? ", 4K" : ""))"
    }

    /// Binds a settings field and saves it to the core whenever it changes
    private func binding<T>(_ keyPath: WritableKeyPath<EmulatorSettings, T>, save: @escaping (T) -> Void) -> Binding<T> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { newValue in
                model.settings[keyPath: keyPath] = newValue
                save(newValue)
            })
    }
}

// MARK: - Ad hoc over the internet

/// Ad hoc over the internet through a Hinoki relay server (tools/adhoc-relay)
struct AdhocSection: View {
    @EnvironmentObject var model: LibraryModel
    @State private var server = ""
    @State private var room = ""
    @State private var key = ""
    @State private var name = ""
    @State private var status = "Off"
    @State private var loaded = false
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Section {
            LabeledRow("Player name") {
                TextField("3-16 letters or digits", text: $name)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(saveAll)
            }
            Toggle("Emulated PSN sign-in", isOn: Binding(get: { model.settings.psnSignedIn }, set: { value in
                model.settings.psnSignedIn = value
                model.setBool("psn-signed-in", value)
            }))
            Text("Reports a signed-in status to Vita games for offline compatibility.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle(isOn: Binding(get: { model.settings.adhocRelay }, set: { value in
                model.settings.adhocRelay = value
                model.setBool("adhoc-relay", value)
                refresh()
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use a relay server")
                    Text("Sends a game's ad hoc (local wireless) multiplayer through a relay server, so friends anywhere can play together. Everyone needs the same server, room and game.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.settings.adhocRelay {
                LabeledRow("Server") {
                    TextField("myserver.duckdns.org", text: $server)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onSubmit(saveAll)
                }
                LabeledRow("Room") {
                    TextField("public", text: $room)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(saveAll)
                }
                LabeledRow("Key") {
                    SecureField("none", text: $key)
                        .multilineTextAlignment(.trailing)
                        .onSubmit(saveAll)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Status")
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Ad hoc over the internet (experimental)")
        } footer: {
            Text("Player name is your PS Vita user name, which games show to other players. Give each device its own name (letters, digits, - and _). The server runs from tools/adhoc-relay in the Hinoki repo (Docker). Add :port if it isn't 27360. The key is only needed if the server sets one. Hinoki connects when a game starts its network.")
        }
        .onAppear {
            if !loaded {
                server = model.settings.adhocRelayServer
                room = model.settings.adhocRelayRoom
                key = model.settings.adhocRelayKey
                name = model.settings.userName
                loaded = true
            }
            refresh()
        }
        .onDisappear(perform: saveAll)
        .onReceive(timer) { _ in refresh() }
    }

    private func saveAll() {
        guard loaded else { return }
        if server != model.settings.adhocRelayServer {
            model.settings.adhocRelayServer = server
            model.setString("adhoc-relay-server", server)
        }
        if room != model.settings.adhocRelayRoom {
            model.settings.adhocRelayRoom = room
            model.setString("adhoc-relay-room", room)
        }
        let cleanName = String(name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }.prefix(16))
        if cleanName != model.settings.userName && cleanName.count >= 3 {
            model.settings.userName = cleanName
            model.setString("user-name", cleanName)
        }
        if cleanName != name { name = cleanName.count >= 3 ? cleanName : model.settings.userName }
        if key != model.settings.adhocRelayKey {
            model.settings.adhocRelayKey = key
            model.setString("adhoc-relay-key", key)
        }
    }

    private func refresh() {
        let text = takeString(v3k_adhoc_relay_status()) ?? "off"
        status = text == "off" ? "Not connected (connects when a game starts ad hoc)" : String(text.prefix(1)).uppercased() + String(text.dropFirst())
    }
}

// MARK: - JIT, credits, about

/// Inside LiveContainer/Strata the container starts the helpers: what (if anything) to change there
struct ContainerHelperSetupNote: View {
    static var placeDescription: String {
        switch v3k_ram_helpers_container_setup() {
        case Int32(V3K_RAM_SETUP_CONTAINER_READY): return "Container, helpers supported"
        case Int32(V3K_RAM_SETUP_SEPARATE_PROCESS): return "Container, separate process"
        case Int32(V3K_RAM_SETUP_OPTION_OFF): return "Container, helpers off"
        case Int32(V3K_RAM_SETUP_NEEDS_REINSTALL): return "Container, reinstall needed"
        default: return "Container"
        }
    }

    var body: some View {
        let hint = String(cString: v3k_ram_helpers_container_hint())
        if !hint.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("Your container needs attention for RAM helpers", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        } else if v3k_ram_helpers_container_setup() == Int32(V3K_RAM_SETUP_CONTAINER_READY) {
            Label("Your container supports RAM helpers", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        }
    }
}

struct MemorySection: View {
    @AppStorage("v3k.ramHelpers") private var ramHelpers = false
    @AppStorage("v3k.ramHelpers.count") private var helperCount = 2

    var body: some View {
        Section {
            Toggle(isOn: $ramHelpers) {
                Label("RAM helpers (beta)", systemImage: "memorychip")
            }
            .onValueChange(of: ramHelpers) { _, on in
                if on { v3k_ram_helpers_prepare() }
            }
            if ramHelpers {
                Stepper(value: $helperCount, in: 1...4) {
                    LabeledRow("Helper processes", value: "\(helperCount)")
                }
                ContainerHelperSetupNote()
            }
            NavigationLink {
                RAMCheckerView()
            } label: {
                Label("RAM checker", systemImage: "gauge.with.dots.needle.33percent")
            }
        } header: {
            Text("Memory")
        } footer: {
            Text("Helper processes, each with its own iOS memory limit, lend memory for the PS Vita's RAM, so big games are less likely to be closed by iOS. Takes effect at the next game launch. Some signers remove app extensions; the RAM checker shows whether the helper is there.")
        }
    }
}

/// Live memory numbers: the device, Vita3K's own use and limit, and what the RAM helpers lend
struct RAMCheckerView: View {
    @AppStorage("v3k.ramHelpers") private var ramHelpers = false
    @State private var probing = false
    @State private var probeResult: String?

    private func mib(_ bytes: UInt64) -> String {
        bytes >= 1024 * 1024 * 1024
            ? String(format: "%.2f GB", Double(bytes) / 1_073_741_824)
            : "\(bytes / (1024 * 1024)) MB"
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let footprint = v3k_memory_footprint()
            let available = v3k_memory_available()
            let limit = footprint + available
            let backed = v3k_ram_helpers_backed()
            let inUse = v3k_ram_helpers_in_use()
            Form {
                Section("This device") {
                    LabeledRow("Installed RAM", value: mib(v3k_memory_physical()))
                }
                Section {
                    LabeledRow("Using now", value: mib(footprint))
                    LabeledRow("Left before iOS closes it", value: mib(available))
                    LabeledRow("Limit", value: mib(limit))
                    ProgressView(value: limit > 0 ? Double(footprint) / Double(limit) : 0)
                        .tint(available < 300 * 1024 * 1024 ? .red : available < 800 * 1024 * 1024 ? .orange : .green)
                } header: {
                    Text("Hinoki")
                } footer: {
                    Text(limit < 3 * 1024 * 1024 * 1024
                         ? "A limit under 3 GB usually means the Increased Memory Limit entitlement isn't active. Signing tools like Impactor or GetMoreRam can add it."
                         : "The Increased Memory Limit entitlement looks active.")
                }
                Section {
                    LabeledRow("Setting", value: ramHelpers ? "On" : "Off")
                    LabeledRow("Helper extension", value: v3k_ram_helpers_bundled() ? "Included" : "Missing")
                    if v3k_ram_helpers_in_livecontainer() {
                        LabeledRow("Running in", value: ContainerHelperSetupNote.placeDescription)
                        ContainerHelperSetupNote()
                    }
                    LabeledRow("Helpers running", value: "\(v3k_ram_helpers_live())")
                    LabeledRow("Lent this game", value: mib(backed))
                    LabeledRow("Of that, in use", value: mib(inUse))
                    Text(String(cString: v3k_ram_helpers_status()))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        probing = true
                        probeResult = nil
                        DispatchQueue.global(qos: .userInitiated).async {
                            let lend = v3k_ram_helpers_probe()
                            DispatchQueue.main.async {
                                probing = false
                                probeResult = lend > 0 ? "A helper started and can lend about \(mib(lend))." : String(cString: v3k_ram_helpers_status())
                            }
                        }
                    } label: {
                        HStack {
                            Text("Test the RAM helper")
                            if probing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(probing || !v3k_ram_helpers_bundled())
                    if let probeResult {
                        Text(probeResult).font(.footnote)
                    }
                } header: {
                    Text("RAM helpers")
                } footer: {
                    Text("Helpers start with a game and lend memory for its RAM; after that iOS doesn't count it against Hinoki. The numbers update every second.")
                }
            }
        }
        .navigationTitle("RAM checker")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct JITSection: View {
    @EnvironmentObject var model: LibraryModel

    var body: some View {
        BuiltinJITSection()
        Section("JIT") {
            LabeledRow("Status", value: model.jitEnabled ? "Ready" : "Not ready")
            Text(model.jitStatus)
                .font(.footnote)
            if !model.jitEnabled {
                EnableJITButtons()
            }
            NavigationLink {
                JITDoctorView()
            } label: {
                Label(L("JIT doctor"), systemImage: "stethoscope")
            }
            Text("Enable JIT opens your JIT app (StikDebug, StosDebug or TrollStore; through LiveContainer when Hinoki runs inside it) and passes Hinoki's own JIT script where needed, so there's no script to set up. Vita3K notices when JIT attaches, at any time while it's open, and gets ready by itself.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

struct CreditsSection: View {
    var body: some View {
        Section {
            CreditRow(name: "Vita3K", detail: "The PS Vita emulator this app is built on, by the Vita3K team and contributors.", url: "https://github.com/Vita3K/Vita3K")
            CreditRow(name: "Azahar", detail: "The Nintendo 3DS emulator behind Hinoki's 3DS side, by the Azahar and Citra teams and contributors.", url: "https://github.com/azahar-emu/azahar")
            CreditRow(name: "Tsubomi by 125hz", detail: "iOS 26 JIT (dynarmic/oaknut patch and region pool), guest memory pre-reservation, audio session and display fixes.", url: "https://github.com/125hz/Tsubomi")
            CreditRow(name: "MrBouza", detail: "Fixed FSR on iOS, added the on-screen keyboard for game text input, and fixed the 16 MB JIT cache limit.", url: "https://github.com/MrBouza")
            CreditRow(name: "Vita3K-Plus by nckstwrt", detail: "Many game compatibility fixes (graphics, audio, saves, timing) ported from this Vita3K fork.", url: "https://github.com/nckstwrt/Vita3K-Plus")
            CreditRow(name: "Vita3K Enhanced (Unofficial) by mohawku-bit", detail: "The experimental quick states PS Vita save states build on.", url: "https://github.com/mohawku-bit/Vita3K-Enhanced-Unofficial")
            CreditRow(name: "Neroli by JMillz269", detail: "The native Metal renderer of the 3DS core.", url: "https://github.com/JMillz269/Neroli")
            CreditRow(name: "MeloNX by Stossy11", detail: "The RAM donor technique behind RAM helpers (memory lent by helper extension processes).", url: "https://github.com/stossy11")
            CreditRow(name: "StikJIT by the StikDebug team", detail: "Built-in JIT: StikDebug's JIT engine as a library (MPL-2.0), with jkcoxson's idevice.", url: "https://github.com/StikDebug/StikJIT")
            CreditRow(name: "dynarmic & oaknut", detail: "ARM recompiler and arm64 assembler, by merryhime and contributors.", url: "https://github.com/merryhime/dynarmic")
            CreditRow(name: "MoltenVK", detail: "Vulkan on Apple's Metal, by the Khronos Group.", url: "https://github.com/KhronosGroup/MoltenVK")
            CreditRow(name: "SDL", detail: "Windowing, input and audio.", url: "https://github.com/libsdl-org/SDL")
        } header: {
            Text("Credits")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Hinoki is free software under the GNU GPL v2 or later.")
                Text("The 3DS core's Metal renderer, from Neroli, is under the GNU GPL v3 or later.")
            }
        }
    }
}

struct AboutSection: View {
    @EnvironmentObject var model: LibraryModel
    @Environment(\.openURL) private var openURL
    @State private var report: URL?

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let commit = info?["V3KCommit"] as? String
        return "\(version) (\(build)\(commit.map { ", " + $0 } ?? ""))"
    }

    private var previousLog: String {
        URL(fileURLWithPath: String(cString: v3k_log_path())).deletingLastPathComponent()
            .appendingPathComponent("vita3k-previous.log").path
    }

    var body: some View {
        Section("About") {
            HinokiLockup()
                .padding(.vertical, 6)
            LabeledRow("Version", value: appVersion)
            LabeledRow("Core", value: model.version)
            NavigationLink {
                SetupCheckView()
            } label: {
                Label("Setup check", systemImage: "stethoscope")
            }
            if !WhatsNew.items().isEmpty {
                NavigationLink {
                    WhatsNewView(pushed: true)
                } label: {
                    Label("What's new", systemImage: "sparkles")
                }
            }
            CompatShareLink(item: URL(fileURLWithPath: String(cString: v3k_log_path()))) {
                Label("Share log", systemImage: "square.and.arrow.up")
            }
            if FileManager.default.fileExists(atPath: previousLog) {
                CompatShareLink(item: URL(fileURLWithPath: previousLog)) {
                    Label("Share previous session's log", systemImage: "clock.arrow.circlepath")
                }
            }
            Button {
                var message: UnsafeMutablePointer<CChar>?
                if let path = takeString(v3k_make_problem_report(&message)) {
                    report = URL(fileURLWithPath: path)
                }
                _ = takeString(message)
            } label: {
                Label("Report a problem…", systemImage: "ladybug")
            }
            .sheet(item: Binding(get: { report.map(ShareItem.init) }, set: { if $0 == nil { report = nil } })) { item in
                ShareSheet(items: [item.url])
            }
            Button {
                if let prepared = GitHubReport.prepare(appVersion: appVersion) {
                    openURL(prepared.url)
                }
            } label: {
                Label("Report on GitHub", systemImage: "arrow.up.forward.app")
            }
            Link(destination: URL(string: "https://discord.gg/qSRVgWz4q")!) {
                Label("Join the Discord", systemImage: "bubble.left.and.bubble.right")
            }
            Text("Report a problem bundles the logs, the last crash report, your device and settings into one file to post on the Discord. Report on GitHub opens an issue with your device and the end of the log filled in, and saves that file in Files › Hinoki › Reports to attach. Say which game and what went wrong.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

struct CreditRow: View {
    let name: String
    let detail: String
    let url: String

    var body: some View {
        Link(destination: URL(string: url)!) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Button mapping

/// Chooses which controller button triggers each Vita button. Applies to physical controllers; the
/// on-screen buttons follow it automatically so their labels stay right.
struct ControllerMappingView: View {
    private struct Slot: Identifiable {
        let id: Int32 // SDL_GamepadButton number of the slot
        let name: String
    }

    private let slots: [Slot] = [
        Slot(id: 0, name: "✕ Cross"), Slot(id: 1, name: "○ Circle"), Slot(id: 2, name: "□ Square"), Slot(id: 3, name: "△ Triangle"),
        Slot(id: 9, name: "L"), Slot(id: 10, name: "R"), Slot(id: 4, name: "Select"), Slot(id: 6, name: "Start"),
        Slot(id: 5, name: "PS button"), Slot(id: 7, name: "L3 (PS TV)"), Slot(id: 8, name: "R3 (PS TV)"),
        Slot(id: 11, name: "D-pad up"), Slot(id: 12, name: "D-pad down"), Slot(id: 13, name: "D-pad left"), Slot(id: 14, name: "D-pad right"),
    ]

    private let physicalNames: [Int32: String] = [
        0: "Bottom face (A / ✕)", 1: "Right face (B / ○)", 2: "Left face (X / □)", 3: "Top face (Y / △)",
        4: "View / Select / Share", 5: "Home / PS", 6: "Menu / Start / Options",
        7: "Left stick press", 8: "Right stick press", 9: "Left shoulder", 10: "Right shoulder",
        11: "D-pad up", 12: "D-pad down", 13: "D-pad left", 14: "D-pad right",
    ]

    @State private var binds: [Int32] = Array(0..<15)

    var body: some View {
        Form {
            Section {
                ForEach(slots) { slot in
                    Picker(slot.name, selection: Binding(
                        get: { binds[Int(slot.id)] },
                        set: { newValue in
                            binds[Int(slot.id)] = newValue
                            _ = v3k_set_controller_bind(slot.id, newValue)
                        })) {
                        ForEach(0..<15, id: \.self) { physical in
                            Text(physicalNames[Int32(physical)] ?? "Button \(physical)").tag(Int32(physical))
                        }
                    }
                }
            } footer: {
                Text("Pick the controller button for each PS Vita button. The on-screen controls follow this mapping automatically.")
            }

            Section {
                Button("Swap ✕ and ○ (Japanese style)") {
                    let cross = binds[0]
                    binds[0] = binds[1]
                    binds[1] = cross
                    _ = v3k_set_controller_bind(0, binds[0])
                    _ = v3k_set_controller_bind(1, binds[1])
                }
                Button("Reset to default", role: .destructive) {
                    v3k_reset_controller_binds()
                    load()
                }
            }
        }
        .navigationTitle("Button mapping")
        .onAppear(perform: load)
    }

    private func load() {
        guard let pointer = v3k_controller_binds_json() else { return }
        let json = String(cString: pointer)
        v3k_free_string(pointer)
        if let data = json.data(using: .utf8), let decoded = try? JSONDecoder().decode([Int32].self, from: data), decoded.count >= 15 {
            binds = decoded
        }
    }
}

// MARK: - Performance overlay

struct PerformanceOverlaySettings: View {
    @AppStorage("v3k.hud.enabled") private var enabled = false
    @AppStorage("v3k.hud.position") private var position = 0
    @AppStorage("v3k.hud.size") private var size = 1
    @AppStorage("v3k.hud.opacity") private var opacity = 0.35
    @AppStorage("hinoki.sessionRecap") private var sessionRecap = true
    @State private var refresh = false

    var body: some View {
        Form {
            Section {
                Toggle("Show performance overlay", isOn: $enabled)
            } footer: {
                Text("A small see-through panel over the game. It applies the next time a game starts.")
            }
            Section {
                Toggle("Session recap", isOn: $sessionRecap)
            } footer: {
                Text("After you play for a couple of minutes, a card in the library says how it went: time played, frame rate, hitches, battery used and how warm the phone got. A game's details keep its last one.")
            }
            if enabled {
                Section("Show") {
                    ForEach(HUDSettings.items) { item in
                        Toggle(isOn: Binding(
                            get: { _ = refresh; return HUDSettings.isOn(item.key) },
                            set: { UserDefaults.standard.set($0, forKey: "v3k.hud.\(item.key)"); refresh.toggle() }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                Text(item.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    Picker("Position", selection: $position) {
                        ForEach(HUDSettings.positions.indices, id: \.self) { Text(HUDSettings.positions[$0]).tag($0) }
                    }
                    Picker("Text size", selection: $size) {
                        ForEach(HUDSettings.sizes.indices, id: \.self) { Text(HUDSettings.sizes[$0]).tag($0) }
                    }
                    VStack(alignment: .leading) {
                        Text("Background: \(Int(opacity * 100))%")
                        Slider(value: $opacity, in: 0...0.8, step: 0.05)
                    }
                } header: {
                    Text("Layout")
                } footer: {
                    Text("Thermal state is what iOS reports (it doesn't give apps a temperature). When it reaches Serious, iOS slows the chip down, and frame rates drop.")
                }
            }
        }
        .navigationTitle("Performance overlay")
    }
}

/// A setting's name with a short explanation under it
@ViewBuilder
func described(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(L(title))
        Text(L(detail)).font(.caption).foregroundStyle(.secondary)
    }
}

/// Settings › Patch a game file (the same patcher as Settings › Nintendo 3DS, for files of either system)
private struct PatcherPage: View {
    @EnvironmentObject var model: LibraryModel
    var body: some View { XdeltaPatcherView(model: model) }
}

/// Settings › Controls › Turbo buttons: held buttons that press themselves again and again (accessibility,
/// and games that want a button mashed). Touch controls and controllers alike.
struct TurboButtonsView: View {
    static let key = "v3k.turboMask"
    // SCE_CTRL_* bits; L and R cover both the Vita's and the PS TV's bits
    static let buttons: [(String, Int)] = [("✕", 0x4000), ("○", 0x2000), ("□", 0x8000), ("△", 0x1000), ("L", 0x100 | 0x400), ("R", 0x200 | 0x800)]
    static var mask: Int { UserDefaults.standard.integer(forKey: key) }
    static var summary: String { buttons.filter { mask & $0.1 != 0 }.map(\.0).joined(separator: " ") }

    static let stickyKey = "v3k.stickyMask"
    static var stickyMask: Int { UserDefaults.standard.integer(forKey: stickyKey) }

    @State private var current = TurboButtonsView.mask
    @State private var sticky = TurboButtonsView.stickyMask

    var body: some View {
        List {
            Section {
                ForEach(Self.buttons, id: \.1) { button in
                    Toggle(button.0, isOn: Binding(get: { current & button.1 != 0 }, set: {
                        current = $0 ? current | button.1 : current & ~button.1
                        UserDefaults.standard.set(current, forKey: Self.key)
                        v3k_set_turbo_buttons(UInt32(current))
                    }))
                }
            } header: {
                Text(L("Turbo"))
            } footer: {
                Text(L("While you hold a turbo button, the game sees it pressed and released about 12 times a second. 3DS games use the same buttons by position (✕ is B, ○ is A, □ is Y, △ is X)."))
            }
            Section {
                ForEach(Self.buttons, id: \.1) { button in
                    Toggle(button.0, isOn: Binding(get: { sticky & button.1 != 0 }, set: {
                        sticky = $0 ? sticky | button.1 : sticky & ~button.1
                        UserDefaults.standard.set(sticky, forKey: Self.stickyKey)
                        v3k_set_sticky_buttons(UInt32(sticky))
                    }))
                }
            } header: {
                Text(L("Sticky"))
            } footer: {
                Text(L("Press a sticky button once and it stays held; press it again to let go. For playing with one hand, or games that want a button held for a long time."))
            }
        }
        .navigationTitle(L("Turbo buttons"))
    }
}
