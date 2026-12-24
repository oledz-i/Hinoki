// UI preview harness (CI only): shows the PS Vita home screen in fixed states with fake games, so
// changes to it can be looked at in the iOS simulator before they ship. Not part of the app.

import SwiftUI
import UIKit

@main
struct PreviewApp: App {
    @StateObject private var model = LibraryModel()
    private let scenario: String
    private let apps: [GameApp]

    init() {
        let args = ProcessInfo.processInfo.arguments
        let requested = args.firstIndex(of: "-scenario").map { args[$0 + 1] } ?? "home"
        // "+promo" on the end: made-up game names and symbol icons, for promotional pictures
        PreviewApp.promo = requested.hasSuffix("+promo")
        scenario = PreviewApp.promo ? String(requested.dropLast(6)) : requested
        let defaults = UserDefaults.standard
        defaults.set(!requested.hasPrefix("lib"), forKey: "v3k.vitaHome")
        defaults.set(false, forKey: "v3k.musicEnabled")
        defaults.set(scenario == "lock", forKey: "v3k.vitaHome.lockScreen")
        defaults.set(scenario.hasPrefix("theme:") ? "style." + scenario.dropFirst(6) : "default", forKey: "v3k.vitaHome.theme")
        apps = PreviewApp.makeApps(count: scenario == "many" ? 23 : 8)
        // the simulator says a controller is connected: keep the touch controls on screen
        defaults.set(false, forKey: "n3ds.hideWithController")
        defaults.set(false, forKey: "v3k.touchHideWithController")
        // "@sizes" on the end of a 3DS scenario: screen sizes other than 100%
        let sized = scenario.hasSuffix("@sizes")
        for key in N3DSSettings.screenSizeKeys { defaults.removeObject(forKey: key) }
        if sized {
            defaults.set(0.8, forKey: "n3ds.bigScreenSize")
            defaults.set(1.4, forKey: "n3ds.smallScreenSize")
            defaults.set(0.75, forKey: "n3ds.portraitTopSize")
            defaults.set(1.25, forKey: "n3ds.portraitTouchSize")
        }
        let scene = sized ? String(scenario.dropLast(6)) : scenario
        if scene.hasPrefix("n3ds") {
            N3DSGameViewController.layoutPreview = true
            defaults.set(true, forKey: "n3ds.layoutReset3")
            defaults.set(true, forKey: "n3ds.sbsMigrated")
            defaults.set("1", forKey: "n3ds.is_new_3ds")
            // "+classic" on the end: the classic control style (comfort otherwise)
            let parts = scene.split(separator: "+")
            defaults.set(parts.count > 1 ? String(parts[1]) : "comfort", forKey: "n3ds.controlStyle")
            if scene.hasPrefix("n3ds:") { defaults.set(String(parts[0].dropFirst(5)), forKey: "n3ds.screenLayout") }
        }
    }

    /// Upright scenarios turn the simulator's window to portrait (the rest stay landscape)
    private var portrait: Bool { scenario.hasPrefix("n3ds-portrait") || scenario.hasPrefix("setup") || scenario.hasPrefix("switch") || scenario.hasPrefix("lib") }

    var body: some Scene {
        WindowGroup {
            content
                .onAppear {
                    // after the 3DS screen's own request on appearing (any orientation), which would undo it
                    let mask: UIInterfaceOrientationMask = portrait ? .portrait : .landscapeRight
                    for delay in [0.0, 1.0] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
                            if #available(iOS 16.0, *) { scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in } }
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
            if scenario.hasPrefix("n3ds") {
                // 3DS touch controls: "n3ds:<landscape layout>", "n3ds-portrait" (in a phone-sized frame)
                N3DSPreviewHost(app: apps[0], portrait: scenario.hasPrefix("n3ds-portrait"))
                    .ignoresSafeArea()
            } else if scenario.hasPrefix("setup") {
                // The first-run setup guide ("setup:<step>")
                SetupGuideView(startAt: Int(scenario.split(separator: ":").last ?? "") ?? 0).environmentObject(model)
            } else if scenario.hasPrefix("lib") {
                LibraryPreview(part: String(scenario.split(separator: ":").last ?? ""), apps: apps).environmentObject(model)
            } else if scenario == "hud" {
                HUDPreview().ignoresSafeArea()
            } else if scenario.hasPrefix("menu:vita") {
                VitaPadPreview(openMenu: true).ignoresSafeArea().onAppear { Self.section(scenario) }
            } else if scenario.hasPrefix("menu:switch") {
                // the quick menu over a Switch game (the core itself isn't in this app)
                EdenHost(game: nil).ignoresSafeArea().onAppear {
                    Self.section(scenario)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        guard let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first else { return }
                        let command: (String) -> Void = { _ in }
                        NotificationCenter.default.post(name: Notification.Name("HinokiSwitchQuickMenu"), object: window, userInfo: [
                            "command": command, "profile": "NX00000000000000AA", "title": "Kite Island", "started": Date().addingTimeInterval(-900),
                            "fps": "60 FPS", "pads": "1"])
                    }
                }
            } else if scenario.hasPrefix("switch") {
                // A Switch game's page ("switch:end" scrolled down), its updates and DLC, and its cheats
                SwitchPagePreview(part: String(scenario.split(separator: ":").dropFirst().first ?? "")).environmentObject(model)
            } else if scenario == "deadzones" {
                // Settings › Controls › Stick dead zones
                CompatNavigationStack { StickDeadZoneView() }
            } else if scenario == "xdelta" {
                CompatNavigationStack { XdeltaPatcherView(model: model) }
            } else if scenario == "screensize" {
                CompatNavigationStack { N3DSScreenSizeView() }
            } else if scenario == "vitamenu" {
                // the quick menu HOME opens, over the Vita controls
                VitaPadPreview(openMenu: true).ignoresSafeArea()
            } else if scenario == "vitapad" {
                // PS Vita touch controls over a black game
                VitaPadPreview().ignoresSafeArea()
            } else if scenario == "brand" {
                // The in-app Hinoki mark and lockup (Settings › About)
                VStack(spacing: 40) {
                    HinokiMark().frame(width: 220, height: 220)
                    HinokiLockup(markSize: 64)
                    HStack(spacing: 24) {
                        HinokiMark().frame(width: 60, height: 60)
                        HinokiMark().frame(width: 40, height: 40)
                        HinokiMark().frame(width: 29, height: 29)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.96))
            } else {
            VitaHomeView(apps: apps, onLaunch: { _ in }, onDetails: { _ in }, onDelete: { _ in }, onDeleteSave: { _ in },
                         onImportFiles: {}, onImportFolder: {}, onEnterZrif: {}, preview: scenario)
                .environmentObject(model)
                .onAppear {
                    if scenario == "themechange" {
                        // The bug this guards against: changing the theme while the home screen is up
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            UserDefaults.standard.set("style.meadow", forKey: "v3k.vitaHome.theme")
                        }
                    }
                }
            }
    }

    static var promo = false

    /// "menu:switch:tools": the tab the quick menu opens on
    static func section(_ scenario: String) {
        let sections: [String: GameQuickMenuView.Section] = ["perf": .performance, "tools": .tools, "controls": .controls]
        GameQuickMenuView.lastSection = sections[String(scenario.split(separator: ":").last ?? "")] ?? .game
    }

    static func makeApps(count: Int) -> [GameApp] {
        let promoNames = ["Night Line", "Kite Island", "Plot 12", "Low Tide", "Owl Post", "Red Lantern", "Moth Hour", "Salt Road"]
        let promoArt = ["night", "kite", "plot", "tide", "owl", "lantern", "moth", "salt"]
        let symbols = ["paperplane.fill", "flame.fill", "moon.stars.fill", "leaf.fill", "bolt.fill", "sailboat.fill",
                       "sparkles", "drop.fill", "lamp.desk.fill", "cloud.fill", "snowflake", "mountain.2.fill"]
        let realNames = ["Gravity Rush", "LittleBigPlanet PlayStation Vita", "Danganronpa Another Episode: Ultra Despair Girls",
                     "Danganronpa 2: Goodbye Despair", "Minecraft: PlayStation Vita Edition", "Netflix", "Stardew Valley",
                     "Persona 4 Golden", "Killzone Mercenary", "Uncharted: Golden Abyss", "Tearaway", "WipEout 2048"]
        let names = promo ? promoNames : realNames
        let colors: [UIColor] = [.systemTeal, .systemPurple, .systemPink, .systemRed, .systemGreen, .systemOrange, .systemBlue, .systemYellow]
        let root = (NSHomeDirectory() as NSString).appendingPathComponent("Documents/vita/ux0/app")
        return (0..<count).map { i in
            let id = String(format: "PCSA%05d", 100 + i)
            let folder = (root as NSString).appendingPathComponent(id)
            try? FileManager.default.createDirectory(atPath: folder + "/sce_sys", withIntermediateDirectories: true)
            let color = colors[i % colors.count]
            let icon = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128)).image { ctx in
                color.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
                if promo, let glyph = UIImage(systemName: symbols[i % symbols.count],
                                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 52, weight: .semibold)) {
                    let tinted = glyph.withTintColor(.white, renderingMode: .alwaysOriginal)
                    let size = tinted.size
                    tinted.draw(in: CGRect(x: (128 - size.width) / 2, y: (128 - size.height) / 2, width: size.width, height: size.height))
                } else {
                    (id.suffix(3) as NSString).draw(at: CGPoint(x: 30, y: 44), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 34), .foregroundColor: UIColor.white])
                }
            }
            let iconPath = folder + "/sce_sys/icon0.png"
            let art = promo ? UIImage(contentsOfFile: Bundle.main.bundlePath + "/promo/\(promoArt[i % promoArt.count]).png") : nil
            try? (art ?? icon).pngData()?.write(to: URL(fileURLWithPath: iconPath))
            if i % 2 == 0 {
                let pic = UIGraphicsImageRenderer(size: CGSize(width: 960, height: 544)).image { ctx in
                    color.withAlphaComponent(0.8).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 960, height: 544))
                    UIColor.white.withAlphaComponent(0.3).setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 520, y: 80, width: 380, height: 380))
                }
                try? pic.pngData()?.write(to: URL(fileURLWithPath: folder + "/sce_sys/pic0.png"))
            }
            return GameApp(titleId: id, title: names[i % names.count], version: "01.00", category: promo && (i == 1 || i == 5) ? "switch" : promo && (i == 2 || i == 6) ? "3ds" : "gd", iconPath: iconPath, path: id,
                           lastPlayed: Int64(Date().timeIntervalSince1970) - Int64(i * 3600), playTime: Int64(i * 2700), customConfig: false,
                           compat: promo ? 6 : i % 7, compatIssue: 0)
        }
    }
}

/// The 3DS game screen without a game: its controls laid out (portrait inside a phone-sized frame, the
/// harness only runs landscape)
struct N3DSPreviewHost: UIViewControllerRepresentable {
    let app: GameApp
    let portrait: Bool

    func makeUIViewController(context: Context) -> UIViewController {
        // the window itself turns upright for the portrait scenario
        N3DSGameViewController(app: app, jit: true, onEnd: { _ in })
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

struct VitaPadPreview: UIViewRepresentable {
    var openMenu = false

    /// Keeps the pad the size of the window as it turns to landscape
    final class Host: UIView {
        let pad = ControlsOverlayView(frame: .zero)
        var openMenu = false
        override func layoutSubviews() {
            super.layoutSubviews()
            if pad.superview == nil {
                addSubview(pad)
                if openMenu {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.pad.showMenu(fromController: false) }
                }
            }
            pad.frame = bounds
        }
    }

    func makeUIView(context: Context) -> UIView {
        let host = Host()
        host.openMenu = openMenu
        host.backgroundColor = .black
        return host
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// A made-up Switch game with an update, DLC, cheats and a save
struct SwitchPagePreview: View {
    let part: String
    private let game: GameApp

    init(part: String) {
        self.part = part
        let id = "NX00000000000000AA", title = "0100ABCDE0010000", files = FileManager.default
        let folder = SwitchFolders.root.appendingPathComponent("roms", isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Kite Island [\(title)].nsp")
        try? Data(count: 3_000_000).write(to: file)
        SwitchAddons.removeAll(id)
        let addons = SwitchAddons.folder(id)
        try? files.createDirectory(at: addons, withIntermediateDirectories: true)
        try? Data(count: 900_000).write(to: addons.appendingPathComponent("Kite Island [0100ABCDE0010800][v131072].nsp"))
        try? Data(count: 400_000).write(to: addons.appendingPathComponent("Kite Island Winter Pack [0100ABCDE0011001][v0].nsp"))
        try? SwitchCheats.save(SwitchCheats.parse("[Infinite hearts]\n04000000 00123456 00000063\n\n[All kites]\n04000000 00123460 00000001\n", name: "Cheats"), for: id)
        let save = SwitchFolders.root.appendingPathComponent("nand/user/save/0000000000000000/\(String(repeating: "A", count: 32))/\(title)")
        try? files.createDirectory(at: save, withIntermediateDirectories: true)
        try? Data(count: 20_000).write(to: save.appendingPathComponent("save.dat"))
        game = GameApp(titleId: id, title: "Kite Island", version: "", category: "switch", iconPath: PreviewApp.promo ? Bundle.main.bundlePath + "/promo/kite.png" : "", path: file.path,
                       lastPlayed: Int64(Date().timeIntervalSince1970) - 7200, playTime: 9_000, customConfig: false, compat: -1, compatIssue: 0)
    }

    var body: some View {
        Group {
            switch part {
            case "addons": CompatNavigationStack { SwitchAddonsView(game: game) }
            case "cheats": CompatNavigationStack { SwitchCheatsView(game: game) }
            default: SwitchGameSettings(game: game)
            }
        }
        .onAppear {
            guard part == "end" else { return }
            for delay in [2.0, 3.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first, let list = Self.list(in: window) else { return }
                    list.setContentOffset(CGPoint(x: 0, y: max(0, list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)), animated: false)
                }
            }
        }
    }

    private static func list(in view: UIView) -> UIScrollView? {
        if let list = view as? UIScrollView, list.contentSize.height > list.bounds.height { return list }
        return view.subviews.lazy.compactMap { Self.list(in: $0) }.first
    }
}

/// The library with one of its cards or questions
struct LibraryPreview: View {
    let part: String
    let apps: [GameApp]
    @EnvironmentObject var model: LibraryModel

    init(part: String, apps: [GameApp]) {
        self.part = part
        self.apps = apps
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "v3k.liveSession")
        defaults.set("recent", forKey: "v3k.librarySort")
        SetupGuide.finish()
        WhatsNew.markSeen()
        Updater.shared.autoCheck = false
    }

    var body: some View {
        Group {
            if part == "empty-check" {
                ZStack { AnimatedBackground().ignoresSafeArea(); ReadyChecklist() }
            } else {
                LibraryView()
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            model.reload()
            if !part.hasPrefix("empty") { model.apps = apps }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { show() }
        }
    }

    private func show() {
        let game = apps[0]
        switch part {
        case "recap":
            func recap(_ renderer: String, _ fps: Double, _ hitches: Int) -> SessionRecap.Recap {
                SessionRecap.Recap(titleId: game.titleId, title: game.title, is3DS: false, ended: Date(), seconds: 2520, averageFPS: fps, lowFPS: fps - 2,
                                   averageOutputFPS: 60, hitches: hitches, batteryUsed: 9, peakThermal: 0, renderer: renderer)
            }
            for delay in 0..<8 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(delay) * 5) { model.recap = recap("metal", 30, 24) }
            }
        case "crash":
            model.crashGuardPrompt = CrashGuard.Prompt(app: game, stateSlot: nil, skipMods: false, crash: CrashGuard.Crash(count: 1, at: Date(), early: true))
        case "resume":
            let info = SaveStates.Info(titleId: game.titleId, title: game.title, appVersion: "01.00", build: "", savedAt: Date().timeIntervalSince1970 - 180, size: 0)
            model.interruptedResume = ResumeAfterInterruption.Offer(app: game, checkpoint: SaveStates.Slot(index: 7, path: "", info: info, thumbnail: nil))
        case "full":
            model.lowStorageApp = (app: game, stateSlot: nil, skipMods: false, safe: nil, freeMB: 212)
        case "cloud":
            let now = Date().timeIntervalSince1970
            func save(_ ago: Double, _ device: String, _ bytes: Int64) -> SaveInfo {
                SaveInfo(modified: now - ago, device: device, title: game.title, files: 4, bytes: bytes, digest: nil, sizes: nil)
            }
            let question = CloudQuestion(item: CloudSaveItem(system: "PS Vita", id: game.titleId, title: game.title, local: URL(fileURLWithPath: "/"), device: "iPhone"),
                                         reason: .firstSync, here: save(600, "iPhone", 41_000), cloud: save(90_000, "Old iPhone", 2_300_000))
            // the words of CloudSaves.ask
            let why = L("This device and the cloud each have a save of this game. If you just moved to this device, you probably want the cloud save.")
            let alert = UIAlertController(title: L("Which save do you want to use?"),
                                          message: "\(question.item.title)\n\n\(why)\n\n\(CloudSaves.describe(question))\n\n\(L("The other one is kept."))", preferredStyle: .alert)
            for choice in CloudSaves.answers(to: question) { alert.addAction(UIAlertAction(title: choice.title, style: .default)) }
            alert.addAction(UIAlertAction(title: L("Decide later"), style: .cancel))
            (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first?.rootViewController?.present(alert, animated: false)
        default: break
        }
    }
}

/// The performance overlay with made-up numbers, over black
struct HUDPreview: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let defaults = UserDefaults.standard
        for key in ["fps", "cpu", "memory", "resolution"] { defaults.set(true, forKey: "v3k.hud." + key) }
        for key in ["frametime", "battery", "minmax", "thermal", "shaders"] { defaults.set(false, forKey: "v3k.hud." + key) }
        defaults.set(2, forKey: "v3k.hud.size")
        let host = UIView(), hud = PerformanceHUDView(frame: .zero)
        host.backgroundColor = .black
        host.addSubview(hud)
        hud.setActive(true)
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            let size = hud.sizeThatFits(.zero)
            hud.frame = CGRect(x: 80, y: 40, width: size.width, height: size.height)
        }
        return host
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
