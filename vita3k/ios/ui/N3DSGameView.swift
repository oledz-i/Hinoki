// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

// Playing a 3DS game: a full-screen view the Azahar core draws into (CAMetalLayer through MoltenVK),
// with on-screen controls laid out like a 3DS, the touch screen under your finger, controllers and
// the phone's motion sensors. In landscape the screens sit between two columns of controls (Hinoki's
// own layout), so the controls never cover the game; the other layouts are Azahar's.

import CoreMotion
import GameController
import Metal
import QuartzCore
import SwiftUI
import UIKit

extension GameApp {
    var is3DS: Bool { category == "3ds" }
}

/// Button bits (hinoki_azahar.h)
enum N3DSKey: UInt32 {
    case a = 0x1, b = 0x2, x = 0x4, y = 0x8, up = 0x10, down = 0x20, left = 0x40, right = 0x80
    case l = 0x100, r = 0x200, start = 0x400, select = 0x800, zl = 0x1000, zr = 0x2000, home = 0x4000
}

/// 3DS settings with their defaults (the core's names)
enum N3DSSettings {
    /// The 3DS's system languages (the core's numbers), each named in its own language
    static let systemLanguages: [(String, String)] = [
        ("0", "日本語"), ("1", "English"), ("2", "Français"), ("3", "Deutsch"), ("4", "Italiano"), ("5", "Español"),
        ("6", "简体中文"), ("7", "한국어"), ("8", "Nederlands"), ("9", "Português"), ("10", "Русский"), ("11", "繁體中文"),
    ]

    static let defaults: [String: String] = [
        "resolution_factor": "2", "layout_option": "6", "portrait_layout_option": "0", "swap_screen": "0",
        "large_screen_proportion": "4", "async_shader_compilation": "1", "use_disk_shader_cache": "1",
        "use_vsync": "1", "is_new_3ds": "1", "region_value": "-1", "system_language": "-1", "cpu_clock_percentage": "100",
        "use_cpu_jit": "1", "volume": "1", "filter_mode": "1", "texture_filter": "0",
        "enable_audio_stretching": "1", "shaders_accurate_mul": "0", "custom_textures": "0",
        "async_presentation": "1", "disable_right_eye_render": "1", "match_display": "1", "use_shader_jit": "1",
        // 30 FPS games present every frame twice otherwise (Azahar on Android has it on by default)
        "use_skip_duplicate_frames": "1",
        // 2 Vulkan (MoltenVK), 3 native Metal (experimental, from Neroli)
        "graphics_api": "2",
        // Stereoscopic 3D for AR glasses, 3D TVs and red-cyan glasses: off (one eye only), else Azahar's
        // StereoRenderOption (1 side by side, 2 side by side full width, 3 anaglyph, 6 Cardboard VR)
        "render_3d": "0", "factor_3d": "50",
        // The iPhone's cameras and microphone for games that use the 3DS's (iOS asks the first time)
        "camera": "1", "microphone": "1",
        // Metal renderer only: MetalFX upscaling, frame generation (0 off, 1 below 40 FPS, 2 every
        // game; Apple's frame interpolation, iOS 26) and its size (5 adaptive)
        "metalfx_upscale": "0", "frame_generation": "0", "frame_generation_size": "5",
        // Metal renderer: Neroli's faster shader math (off for a game that draws wrong) and display
        // sync (frames made in step with the screen, a steady 30 for 30 FPS games)
        "metal_fast": "1", "display_sync": "1",
        // Rewind: a moment kept in memory every this many seconds (0 off; a few ms each, and memory)
        "rewind_interval": "0",
    ]

    static func value(_ key: String) -> String {
        UserDefaults.standard.string(forKey: "n3ds." + key) ?? defaults[key] ?? "0"
    }

    static func set(_ key: String, _ value: String) {
        UserDefaults.standard.set(value, forKey: "n3ds." + key)
        v3k_n3ds_set_setting(key, value)
        if key == "render_3d" { v3k_n3ds_set_setting("disable_right_eye_render", value == "0" ? "1" : "0") }
    }

    /// The game being played (its own settings, Game settings on its page, go over the global ones)
    static var currentGame: String? {
        didSet {
            gameOverrides = [:]
            sessionIsNew3DS = nil
            guard let id = currentGame else { return }
            for key in perGameKeys {
                if let own = gameValue(key, for: id) { gameOverrides[key] = own }
            }
        }
    }
    private static var gameOverrides: [String: String] = [:]

    /// Settings a game can have of its own (applied by the core at that game's boot)
    static let perGameKeys = ["graphics_api", "resolution_factor", "texture_filter", "async_shader_compilation", "shaders_accurate_mul",
                              "custom_textures", "is_new_3ds", "region_value", "system_language", "cpu_clock_percentage", "use_disk_shader_cache"]

    static func gameValue(_ key: String, for id: String) -> String? {
        takeString(v3k_n3ds_game_setting(id, key))
    }

    /// The performance profile (or Travel mode / Low Power Mode) that decides this setting for the game being
    /// played, nil when the setting is the player's own (the core puts the profile's value over theirs at boot)
    static func profileDeciding(_ key: String) -> String? {
        let profile = ProcessInfo.processInfo.environment["HINOKI_3DS_PROFILE"] ?? "custom"
        if key == "resolution_factor", profile != "custom" { return profile }
        if key == "texture_filter", profile == "battery" { return profile }
        return nil
    }

    /// The value in effect for the game being played
    static func effective(_ key: String) -> String {
        let profile = ProcessInfo.processInfo.environment["HINOKI_3DS_PROFILE"] ?? "custom"
        if key == "resolution_factor", profile != "custom" { return profile == "sharp" ? "2" : "1" }
        if key == "texture_filter", profile == "battery" { return "0" }
        return gameOverrides[key] ?? value(key)
    }

    /// What the running session really is: the core starts a New 3DS-only game as a New 3DS even in Old
    /// 3DS mode, and says so when the game runs (nil before that)
    static var sessionIsNew3DS: Bool?

    /// New 3DS controls (C-stick, ZL, ZR) for the game being played
    static var new3DS: Bool {
        sessionIsNew3DS ?? (effective("is_new_3ds") == "1")
    }

    /// Every setting sent to the core (before a boot)
    static func sendAll() {
        for key in defaults.keys where key != "layout_option" && key != "disable_right_eye_render" { v3k_n3ds_set_setting(key, value(key)) }
        // The right eye is only drawn for stereoscopic 3D
        v3k_n3ds_set_setting("disable_right_eye_render", value("render_3d") == "0" ? "1" : "0")
        // Turbo buttons (Settings › Controls), by position: bottom B, right A, left Y, top X, L (and ZL), R (and ZR)
        let vita = TurboButtonsView.mask
        var turbo = 0
        if vita & 0x4000 != 0 { turbo |= 1 << 1 }
        if vita & 0x2000 != 0 { turbo |= 1 << 0 }
        if vita & 0x8000 != 0 { turbo |= 1 << 3 }
        if vita & 0x1000 != 0 { turbo |= 1 << 2 }
        if vita & 0x500 != 0 { turbo |= 1 << 8 | 1 << 12 }
        if vita & 0xA00 != 0 { turbo |= 1 << 9 | 1 << 13 }
        v3k_n3ds_set_setting("turbo_buttons", String(turbo))
        // Frame generation makes 120 FPS on a ProMotion screen from a 60 FPS game (on a 60 Hz screen
        // "every game" helps the games below 60)
        v3k_n3ds_set_setting("display_hz", String(UIScreen.main.maximumFramesPerSecond))
        v3k_n3ds_set_setting("layout_option", coreLayout(landscapeLayout))
    }

    /// Hinoki's own landscape layouts (Azahar's custom layout, worked out with the controls)
    static let hinokiLayouts: Set<String> = ["hinoki", "sbs", "sbs-top"]

    /// The core's layout_option for a landscape layout
    static func coreLayout(_ layout: String) -> String { hinokiLayouts.contains(layout) ? "6" : layout }

    /// Landscape screen layout: Hinoki's ("hinoki" big screen with the other small beside the controls,
    /// "sbs" side by side with the controls below, "sbs-top" side by side as large as possible at the top),
    /// or one of Azahar's: "0" stacked, "1" one screen, "2" large top screen, "3" side by side, "5" hybrid
    static var landscapeLayout: String {
        get {
            let defaults = UserDefaults.standard
            // The controls were redone around the thumbs: everyone starts once from the layout made for
            // them (the overlay layouts cover the game; any layout can be picked again in game)
            if !defaults.bool(forKey: "n3ds.layoutReset3") {
                defaults.set(true, forKey: "n3ds.layoutReset3")
                if let chosen = defaults.string(forKey: "n3ds.screenLayout"), !hinokiLayouts.contains(chosen) {
                    defaults.set("hinoki", forKey: "n3ds.screenLayout")
                    defaults.set("6", forKey: "n3ds.layout_option")
                }
            }
            if var chosen = defaults.string(forKey: "n3ds.screenLayout") {
                // Azahar's side by side covered the screens with the controls: Hinoki's replaces it once
                if chosen == "3" && !defaults.bool(forKey: "n3ds.sbsMigrated") {
                    defaults.set(true, forKey: "n3ds.sbsMigrated")
                    chosen = "sbs"
                    defaults.set(chosen, forKey: "n3ds.screenLayout")
                }
                return chosen
            }
            // Before Hinoki's layouts: the Azahar layout picked in Settings (4 was a wrong value for hybrid)
            if let old = defaults.string(forKey: "n3ds.layout_option") {
                if old == "3" { return "sbs" }
                return old == "4" ? "5" : old
            }
            return "hinoki"
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "n3ds.screenLayout")
            UserDefaults.standard.set(true, forKey: "n3ds.sbsMigrated")
            UserDefaults.standard.set(coreLayout(newValue), forKey: "n3ds.layout_option")
            v3k_n3ds_set_setting("layout_option", coreLayout(newValue))
        }
    }

    static let landscapeLayouts: [(String, String)] = [
        ("hinoki", "Big screen + small screen"), ("sbs", "Side by side, controls below"),
        ("sbs-top", "Side by side at the top (largest)"), ("2", "Large top screen (overlay)"),
        ("3", "Side by side (overlay)"), ("0", "Stacked (overlay)"), ("5", "Hybrid (overlay)"), ("1", "One screen (overlay)"),
    ]

    private static func double(_ key: String, _ fallback: Double) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? fallback
    }

    private static func bool(_ key: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
    }

    static var controlsOpacity: Double { double("n3ds.controlsOpacity", 0.9) }

    /// Screen sizes (Settings › 3DS › Screens, and the in-game menu's Screen size). Sideways, in Hinoki's
    /// layouts: the big screen (both screens side by side) and the small one beside the controls.
    /// Upright: the top screen and the touch screen. 100% is the size each layout has always had.
    static var bigScreenSize: CGFloat { CGFloat(min(max(double("n3ds.bigScreenSize", 1), 0.5), 1)) }
    static var smallScreenSize: CGFloat { CGFloat(min(max(double("n3ds.smallScreenSize", 1), 0.5), 1.6)) }
    static var portraitTopSize: CGFloat { CGFloat(min(max(double("n3ds.portraitTopSize", 1), 0.5), 1)) }
    static var portraitTouchSize: CGFloat { CGFloat(min(max(double("n3ds.portraitTouchSize", 1), 0.5), 1.25)) }
    static let screenSizeKeys = ["n3ds.bigScreenSize", "n3ds.smallScreenSize", "n3ds.portraitTopSize", "n3ds.portraitTouchSize"]

    /// "comfort" (the controls placed along the thumbs' reach, off the edges), "classic" (the layout
    /// before it) or "vita" (a traditional controller layout, as on a PS Vita). Anyone who had already moved controls keeps classic, so nothing of theirs shifts;
    /// everyone else starts on comfort. Each style keeps its own moves.
    static var controlStyle: String {
        get {
            let defaults = UserDefaults.standard
            if let chosen = defaults.string(forKey: "n3ds.controlStyle") { return chosen }
            let customized = defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("n3ds.controls.") }
            let style = customized ? "classic" : "comfort"
            defaults.set(style, forKey: "n3ds.controlStyle")
            return style
        }
        set { UserDefaults.standard.set(newValue, forKey: "n3ds.controlStyle") }
    }
    static var controlsScale: Double { double("n3ds.controlsScale", 1.0) }
    static var hideControlsWithController: Bool { bool("n3ds.hideWithController", true) }
    static var haptics: Bool { bool("n3ds.haptics", true) }
    static var motionControls: Bool { bool("n3ds.motion", true) }
    /// A controller's A presses the 3DS A (off: by position, the controller's bottom button is the 3DS B)
    static var padByLabel: Bool { bool("n3ds.padByLabel", false) }
    /// A B X Y: the button a thumb landed on stays held while it slides to the others (driving games)
    static var slideKeepsFirst: Bool { bool("n3ds.slideKeepsFirst", true) }
    /// On by default: the Circle Pad starts where the thumb lands near it
    static var floatingStick: Bool { bool("n3ds.floatingStick", true) }
    /// Lower the resolution while the phone is hot
    static var coolDown: Bool { bool("n3ds.coolDown", true) }
    /// Share of a button's size around it that still presses it
    static var touchReach: CGFloat {
        switch UserDefaults.standard.string(forKey: "n3ds.touchReach") ?? "near" {
        case "exact": 0
        case "generous": 0.25
        // (was 0.35, then 0.2: taps meant for the touch screen beside a button still went to the button)
        default: 0.12
        }
    }
    /// Fast forward speed in percent, 0 = as fast as the phone can
    static var fastForwardSpeed: Int { Int(UserDefaults.standard.string(forKey: "n3ds.ffSpeed") ?? "200") ?? 200 }
}

@MainActor
enum N3DSLauncher {
    static func launch(_ app: GameApp, model: LibraryModel) {
        let profile = GamePerformanceProfile.current(for: app)
        setenv("HINOKI_3DS_PROFILE", profile.rawValue, 1)
        guard v3k_n3ds_available() else {
            model.lastMessage = takeString(v3k_n3ds_status()) ?? "The 3DS core is not available."
            return
        }
        guard let presenter = topController() else { return }
        let controller = N3DSGameViewController(app: app, jit: model.jitEnabled) {
            CloudSaves.shared.gameEnded()
            InstantReplay.shared.gameEnded()
            DualSenseExtras.shared.gameEnded()
            HinokiHandoff.stopped()
            LiveTranslator.shared.stop()
            MenuMusic.shared.libraryShown()
            BackgroundMotion.shared.setActive(true)
            model.reload()
            LibraryHost.updateOrientation()
            if let recap = SessionRecap.shared.finish(), SessionRecap.enabled {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.recap = recap }
            }
        }
        MenuMusic.shared.libraryHidden()
        BackgroundMotion.shared.setActive(false)
        presenter.present(controller, animated: true)
    }

    static func topController() -> UIViewController? {
        var controller = LibraryHost.window?.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        return controller
    }
}

/// The view the core draws into
final class N3DSMetalView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    var onTouch: ((Int32, CGPoint) -> Void)?
    private var tracked: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard tracked == nil, let touch = touches.first else { return }
        tracked = touch
        onTouch?(0, touch.location(in: self))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = tracked, touches.contains(touch) else { return }
        onTouch?(1, touch.location(in: self))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = tracked, touches.contains(touch) else { return }
        tracked = nil
        onTouch?(2, touch.location(in: self))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }
}

// MARK: - On-screen controls

// A lighter look than before (it read heavy over the game): see-through fills, a fine bright edge
private let n3dsFill = UIColor(white: 0.06, alpha: 0.58)
private let n3dsPressedFill = UIColor(white: 0.6, alpha: 0.8)
private let n3dsEdge = UIColor(white: 1, alpha: 0.34)

/// A round or pill button that reports pressed / released
final class N3DSPadButton: UIView {
    let key: N3DSKey
    var changed: ((N3DSKey, Bool) -> Void)?
    private let label = UILabel()
    private var touchCount = 0
    private let accent: UIColor?

    /// accent: the face buttons' 3DS colours (the rest are dark grey)
    init(_ key: N3DSKey, title: String, accent: UIColor? = nil, fontSize: CGFloat = 18) {
        self.key = key
        self.accent = accent
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        label.text = title
        label.font = .systemFont(ofSize: fontSize, weight: .bold)
        label.textColor = .white
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        addSubview(label)
        layer.borderWidth = accent == nil ? 1.2 : 1.6
        layer.borderColor = (accent?.withAlphaComponent(0.85) ?? n3dsEdge).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
        update(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 4, dy: 0)
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    private func update(_ pressed: Bool) {
        if let accent {
            backgroundColor = pressed ? accent.withAlphaComponent(0.9) : darkened(accent, by: 0.3).withAlphaComponent(0.62)
            label.textColor = pressed ? .white : accent.withAlphaComponent(1)
        } else {
            backgroundColor = pressed ? n3dsPressedFill : n3dsFill
        }
        transform = pressed ? CGAffineTransform(scaleX: 0.93, y: 0.93) : .identity
    }

    func releaseIfHeld() {
        guard touchCount > 0 else { return }
        touchCount = 0
        changed?(key, false)
        update(false)
    }

    /// Drawn pressed or not by N3DSFacePad (which takes the touches for A B X Y)
    func showPressed(_ pressed: Bool) { update(pressed) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if touchCount == 0 {
            changed?(key, true)
            update(true)
            if N3DSSettings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
        touchCount += touches.count
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touchCount > 0 else { return }
        touchCount = max(0, touchCount - touches.count)
        if touchCount == 0 {
            changed?(key, false)
            update(false)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }
}

/// A B X Y as one touch area, the way a thumb plays them: slide from one button to the next without
/// lifting, and a thumb between two neighbours presses both (A held, roll up onto X: A and X). Every
/// finger on it counts, so a second finger adds its buttons. With "Slide keeps the first button" (on by
/// default) the button a thumb landed on stays held until that thumb lifts: hold A to drive, slide over
/// to X or B and back, and A never lets go (it used to, as soon as the thumb was nearer the other one).
final class N3DSFacePad: UIView {
    /// The four buttons it draws through (positions come from their frames)
    var buttons: [N3DSPadButton] = []
    var changed: ((N3DSKey, Bool) -> Void)?
    private var touchKeys: [ObjectIdentifier: Set<N3DSKey>] = [:]
    /// The button each finger landed on (held for that finger's whole touch when keepFirst is on)
    private var anchors: [ObjectIdentifier: N3DSKey] = [:]
    private let keepFirst = N3DSSettings.slideKeepsFirst
    /// Settings › 3DS › Button touch area
    var reach = N3DSSettings.touchReach
    private var shown: Set<N3DSKey> = []
    private let feedback = UISelectionFeedbackGenerator()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The buttons under a point: the nearest one, plus its neighbour when the point sits between
    /// the two (within about a third of a button of the line that splits them)
    private func keys(at point: CGPoint, previous: Set<N3DSKey>) -> Set<N3DSKey> {
        let visible = buttons.filter { !$0.isHidden }
        guard !visible.isEmpty, let superview else { return [] }
        let p = convert(point, to: superview)
        let centers = visible.map { ($0.key, CGPoint(x: $0.frame.midX, y: $0.frame.midY), $0.frame.width) }
        let ranked = centers.map { (key: $0.0, distance: hypot(p.x - $0.1.x, p.y - $0.1.y), size: $0.2) }
            .sorted { $0.distance < $1.distance }
        guard let first = ranked.first else { return [] }
        // Outside the buttons: nothing. Just past their edge still counts (a thumb is wide), a little
        // further with a wider Button touch area
        if first.distance > first.size * (0.62 + reach) { return [] }
        var result: Set<N3DSKey> = [first.key]
        if ranked.count > 1 {
            let second = ranked[1]
            // neighbours only (A-X, A-B, B-Y, Y-X), not opposites (A-Y, X-B)
            let opposite: Set<Set<N3DSKey>> = [[.a, .y], [.x, .b]]
            if !opposite.contains([first.key, second.key]) && second.distance - first.distance < first.size * 0.32 {
                result.insert(second.key)
            }
        }
        // In the gap at the very middle, keep what this finger already had
        let middle = centers.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.1.x / CGFloat(centers.count), y: $0.y + $1.1.y / CGFloat(centers.count)) }
        if hypot(p.x - middle.x, p.y - middle.y) < first.size * 0.3, !previous.isEmpty { return previous }
        return result
    }

    private func refresh() {
        let all = touchKeys.values.reduce(into: Set<N3DSKey>()) { $0.formUnion($1) }
        guard all != shown else { return }
        let added = all.subtracting(shown)
        for key in shown.subtracting(all) { changed?(key, false) }
        for key in added { changed?(key, true) }
        for button in buttons { button.showPressed(all.contains(button.key)) }
        if !added.isEmpty, N3DSSettings.haptics { feedback.selectionChanged() }
        shown = all
    }

    private func track(_ touches: Set<UITouch>, began: Bool = false) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            var keys = keys(at: touch.location(in: self), previous: touchKeys[id] ?? [])
            if keepFirst {
                // the button this finger landed on: the nearest one where it came down
                if began, anchors[id] == nil, let first = nearest(to: touch.location(in: self)) { anchors[id] = first }
                if let anchor = anchors[id] { keys.insert(anchor) }
            }
            touchKeys[id] = keys
        }
        refresh()
    }

    private func nearest(to point: CGPoint) -> N3DSKey? {
        guard let superview else { return nil }
        let p = convert(point, to: superview)
        return buttons.filter { !$0.isHidden }
            .min { hypot(p.x - $0.frame.midX, p.y - $0.frame.midY) < hypot(p.x - $1.frame.midX, p.y - $1.frame.midY) }?.key
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        feedback.prepare()
        track(touches, began: true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { track(touches) }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            touchKeys[ObjectIdentifier(touch)] = nil
            anchors[ObjectIdentifier(touch)] = nil
        }
        refresh()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    func releaseIfHeld() {
        touchKeys.removeAll()
        anchors.removeAll()
        refresh()
    }

    /// The touch area: the four buttons and a margin around them
    func fit() {
        let visible = buttons.filter { !$0.isHidden }
        let box = visible.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        guard !box.isNull, let size = visible.first?.frame.width else { return }
        frame = box.insetBy(dx: -size * (0.12 + reach), dy: -size * (0.12 + reach))
    }
}

/// The D-pad: one touch area, eight directions, drawn as a cross
final class N3DSDpad: UIView {
    var changed: ((UInt32) -> Void)?
    private var touch: UITouch?
    private let cross = CAShapeLayer()
    private var arms: [CAShapeLayer] = []
    private var arrows: [CAShapeLayer] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        cross.fillColor = n3dsFill.cgColor
        cross.strokeColor = n3dsEdge.cgColor
        cross.lineWidth = 1.2
        cross.shadowColor = UIColor.black.cgColor
        cross.shadowOpacity = 0.18
        cross.shadowRadius = 2
        cross.shadowOffset = CGSize(width: 0, height: 1)
        layer.addSublayer(cross)
        for _ in 0..<4 {
            let arm = CAShapeLayer()
            arm.fillColor = UIColor.clear.cgColor
            layer.addSublayer(arm)
            arms.append(arm)
            let arrow = CAShapeLayer()
            arrow.fillColor = UIColor.white.withAlphaComponent(0.75).cgColor
            layer.addSublayer(arrow)
            arrows.append(arrow)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s = min(bounds.width, bounds.height), w = s / 3
        let ox = (bounds.width - s) / 2, oy = (bounds.height - s) / 2
        let rects = [CGRect(x: ox + w, y: oy, width: w, height: w * 1.5), CGRect(x: ox + w, y: oy + s - w * 1.5, width: w, height: w * 1.5),
                     CGRect(x: ox, y: oy + w, width: w * 1.5, height: w), CGRect(x: ox + s - w * 1.5, y: oy + w, width: w * 1.5, height: w)]
        let path = UIBezierPath(roundedRect: CGRect(x: ox + w, y: oy, width: w, height: s), cornerRadius: w * 0.22)
        path.append(UIBezierPath(roundedRect: CGRect(x: ox, y: oy + w, width: s, height: w), cornerRadius: w * 0.22))
        path.usesEvenOddFillRule = false
        cross.path = path.cgPath
        cross.shadowPath = path.cgPath
        for (arm, rect) in zip(arms, rects) {
            arm.path = UIBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), cornerRadius: w * 0.2).cgPath
        }
        // little arrows near the end of each arm
        let a = w * 0.18
        let tips: [(CGPoint, CGFloat)] = [(CGPoint(x: ox + s / 2, y: oy + w * 0.3), -.pi / 2), (CGPoint(x: ox + s / 2, y: oy + s - w * 0.3), .pi / 2),
                                           (CGPoint(x: ox + w * 0.3, y: oy + s / 2), .pi), (CGPoint(x: ox + s - w * 0.3, y: oy + s / 2), 0)]
        for (arrow, (tip, angle)) in zip(arrows, tips) {
            let p = UIBezierPath()
            p.move(to: CGPoint(x: tip.x + cos(angle) * a * 0.6, y: tip.y + sin(angle) * a * 0.6))
            p.addLine(to: CGPoint(x: tip.x + cos(angle + 2.4) * a, y: tip.y + sin(angle + 2.4) * a))
            p.addLine(to: CGPoint(x: tip.x + cos(angle - 2.4) * a, y: tip.y + sin(angle - 2.4) * a))
            p.close()
            arrow.path = p.cgPath
        }
    }

    private func highlight(_ mask: UInt32) {
        let keys: [N3DSKey] = [.up, .down, .left, .right]
        for (arm, key) in zip(arms, keys) {
            arm.fillColor = (mask & key.rawValue != 0 ? UIColor.white.withAlphaComponent(0.55) : UIColor.clear).cgColor
        }
    }

    /// Up, down, left and right each own 60° around their axis; the diagonals only the 30° between
    /// (equal 45° slices made a thumb slightly off the arm press a diagonal, which most games ignore:
    /// the D-pad "worked sometimes"). The centre presses nothing.
    private func mask(at point: CGPoint) -> UInt32 {
        let dx = point.x - bounds.midX, dy = point.y - bounds.midY
        let dead = min(bounds.width, bounds.height) * 0.08
        if hypot(dx, dy) < dead { return 0 }
        var degrees = atan2(-dy, dx) * 180 / .pi // 0 = right, 90 = up
        if degrees < 0 { degrees += 360 }
        let up = N3DSKey.up.rawValue, down = N3DSKey.down.rawValue, left = N3DSKey.left.rawValue, right = N3DSKey.right.rawValue
        switch degrees {
        case ..<30, 330...: return right
        case 30..<60: return right | up
        case 60..<120: return up
        case 120..<150: return up | left
        case 150..<210: return left
        case 210..<240: return left | down
        case 240..<300: return down
        default: return down | right
        }
    }

    private var current: UInt32 = 0
    private let selection = UISelectionFeedbackGenerator()

    private func report(_ value: UInt32) {
        if value != current, value != 0, N3DSSettings.haptics { selection.selectionChanged() }
        current = value
        highlight(value)
        changed?(value)
    }

    func releaseIfHeld() {
        touch = nil
        report(0)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touch == nil, let first = touches.first else { return }
        touch = first
        report(mask(at: first.location(in: self)))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        report(mask(at: touch.location(in: self)))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        self.touch = nil
        report(0)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }
}

/// The Circle Pad (or the C-stick). Floating: the view is a larger landing area and the pad comes to
/// where the thumb lands.
final class N3DSStick: UIView {
    var changed: ((CGFloat, CGFloat) -> Void)?
    private let base = UIView()
    private let knob = UIView()
    private var touch: UITouch?
    private var origin: CGPoint?
    private(set) var floating = false
    private var padSize: CGFloat = 0
    private var restCenter = CGPoint.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        base.backgroundColor = n3dsFill
        base.layer.borderColor = n3dsEdge.cgColor
        base.layer.borderWidth = 1.2
        base.layer.shadowColor = UIColor.black.cgColor
        base.layer.shadowOpacity = 0.18
        base.layer.shadowRadius = 2
        base.layer.shadowOffset = CGSize(width: 0, height: 1)
        base.isUserInteractionEnabled = false
        addSubview(base)
        knob.backgroundColor = UIColor(white: 0.85, alpha: 0.78)
        knob.layer.borderColor = UIColor(white: 1, alpha: 0.9).cgColor
        knob.layer.borderWidth = 1
        knob.layer.shadowColor = UIColor.black.cgColor
        knob.layer.shadowOpacity = 0.3
        knob.layer.shadowRadius = 3
        knob.layer.shadowOffset = CGSize(width: 0, height: 2)
        knob.isUserInteractionEnabled = false
        addSubview(knob)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// pad: where the pad is drawn, in the superview. Floating: this view's frame is the landing area.
    func configure(floating: Bool, pad: CGRect) {
        self.floating = floating
        padSize = pad.width
        restCenter = CGPoint(x: pad.midX - frame.minX, y: pad.midY - frame.minY)
        setNeedsLayout()
    }

    var padFrame: CGRect { base.frame.offsetBy(dx: frame.minX, dy: frame.minY) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = floating ? padSize : min(bounds.width, bounds.height)
        let center = origin ?? (floating ? restCenter : CGPoint(x: bounds.midX, y: bounds.midY))
        base.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        base.center = center
        base.layer.cornerRadius = size / 2
        base.layer.shadowPath = UIBezierPath(ovalIn: base.bounds).cgPath
        let knobSize = size * 0.52
        knob.bounds = CGRect(x: 0, y: 0, width: knobSize, height: knobSize)
        knob.layer.cornerRadius = knobSize / 2
        if touch == nil { knob.center = center }
    }

    private func move(to point: CGPoint) {
        if origin == nil {
            if floating {
                let half = padSize / 2
                origin = CGPoint(x: min(max(point.x, half), max(bounds.width - half, half)),
                                 y: min(max(point.y, half), max(bounds.height - half, half)))
            } else {
                origin = CGPoint(x: bounds.midX, y: bounds.midY)
            }
            setNeedsLayout()
            layoutIfNeeded()
        }
        guard let center = origin else { return }
        let radius = base.bounds.width / 2
        var dx = point.x - center.x, dy = point.y - center.y
        let distance = hypot(dx, dy)
        if distance > radius {
            dx *= radius / distance
            dy *= radius / distance
        }
        knob.center = CGPoint(x: center.x + dx, y: center.y + dy)
        // Settings › Controls › Sticks: the touch sticks' dead zone (none by default)
        let (x, y) = TouchTuning.shaped(dx / radius, -dy / radius, skip: 0)
        changed?(x, y)
    }

    func releaseIfHeld() {
        guard touch != nil else { return }
        touch = nil
        origin = nil
        setNeedsLayout()
        changed?(0, 0)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touch == nil, let first = touches.first else { return }
        touch = first
        move(to: first.location(in: self))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        move(to: touch.location(in: self))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        self.touch = nil
        origin = nil
        UIView.animate(withDuration: 0.12) {
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
        changed?(0, 0)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }
}

/// A small round icon button (menu, fast forward, swap screens)
final class N3DSIconButton: UIButton {
    init(symbol: String, label: String) {
        super.init(frame: .zero)
        setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)), for: .normal)
        tintColor = .white
        backgroundColor = n3dsFill
        layer.borderColor = n3dsEdge.cgColor
        layer.borderWidth = 1
        accessibilityLabel = label
    }

    required init?(coder: NSCoder) { fatalError() }

    var isOn = false {
        didSet { backgroundColor = isOn ? Theme.accentUIColor : n3dsFill }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

/// Passes touches that miss every control through to the game view below (the touch screen); a tap
/// just beside a button presses it (Settings › 3DS › Button touch area)
final class N3DSOverlay: UIView {
    var reach: CGFloat = 0.12
    /// Where the 3DS touch screen is drawn (in this view): a tap there that misses every control goes
    /// to the game, never to a button nearby or the floating Circle Pad's landing area
    var touchScreen = CGRect.null

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        let inStickArea = (hit as? N3DSStick)?.floating ?? false
        if touchScreen.contains(point) && (hit === self || inStickArea) {
            // only a control drawn right there takes it
            if inStickArea, let stick = hit as? N3DSStick, stick.padFrame.contains(point) { return stick }
            return nil
        }
        if reach > 0, hit === self || inStickArea, let near = nearest(to: point) { return near }
        return hit === self ? nil : hit
    }

    private func nearest(to point: CGPoint) -> UIView? {
        var best: (UIView, CGFloat)?
        for view in subviews where !view.isHidden && view.isUserInteractionEnabled && view.alpha > 0.01 {
            if let stick = view as? N3DSStick, stick.floating { continue }
            // (A B X Y's touch area already reaches past the buttons by that much)
            if view is N3DSFacePad { continue }
            let frame = view.frame
            // measured from one arm of the D-pad, not the whole cross (three arms wide, it reached a whole
            // arm's length past its edge), and never further than a fingertip
            let unit = view is N3DSDpad ? min(frame.width, frame.height) / 3 : min(frame.width, frame.height)
            let limit = min(unit * reach, 14)
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            let distance = hypot(dx, dy)
            if distance <= limit && (best == nil || distance < best!.1) { best = (view, distance) }
        }
        return best?.0
    }
}

// MARK: - The game screen

final class N3DSGameViewController: UIViewController {
    private let app: GameApp
    private let jit: Bool
    private let onEnd: () -> Void

    private let gameView = N3DSMetalView()
    private let overlay = N3DSOverlay()
    private let miniScreenButton = UIButton(type: .custom)
    private let loadingLabel = UILabel()
    private let loadingSpinner = UIActivityIndicatorView(style: .large)
    private let fpsLabel = UILabel()
    private let inputHUD = GameInputHUD(frame: .zero)
    private let hitchHistory = GameHitchHistory()
    private let benchmark = GameSceneBenchmark()
    private var recordHitchAfter = 0.0
    private var sentButtons: UInt32?
    private var sentCircle: CGPoint?
    private var sentCStick: CGPoint?

    private var dpad = N3DSDpad()
    private let facePad = N3DSFacePad()
    private var circle = N3DSStick()
    private var cstick = N3DSStick()
    private var buttons: [N3DSPadButton] = []

    private var touchMask: UInt32 = 0
    /// Quick menu › Hold A: A pressed until turned off (driving games: the gas stays down)
    private var holdA = false
    private var dpadMask: UInt32 = 0
    private var circleStick = CGPoint.zero
    private var cStickTouch = CGPoint.zero
    private var displayLink: CADisplayLink?
    private let motion = CMMotionManager()
    private var booted = false
    private var running = false
    /// The game is paused under a menu or the layout editor: the input tick sleeps too (no wakeups
    /// 60 times a second for nothing, a little less heat while a menu sits open)
    private var menuOpen = false {
        didSet { displayLink?.isPaused = menuOpen }
    }
    private var startedAt = Date()
    private var lastSize = CGSize.zero
    private var lastPortrait = false
    private var errorShown = false
    private var fastForward = false
    private var slowMotion = false
    /// the game speed in percent (0: as fast as possible)
    private var speedPercent: Int32 = 100
    private var rightStickClickWasDown = false
    /// Controller shortcuts (as on PS Vita): hold Select + Start for the menu; with Settings › Controls ›
    /// Quick-state shortcuts on, Select + L saves and Select + R loads the quick state. Which one is held, and since when
    private var shortcutHeld: Int?
    private var shortcutSince: CFTimeInterval = 0
    private let quickStateShortcuts = UserDefaults.standard.bool(forKey: "v3k.quickStateShortcuts")
    /// Hinoki's landscape layout: the touch screen is the big one (the top screen goes small)
    private var bottomScreenBig = false
    /// Resolution lowered while the phone is hot (the chosen one comes back when it cools)
    private var cooledDown = false
    private var adaptiveScale: Int?
    private var slowSamples = 0
    private var stableSamples = 0
    private var settleSamples = 6
    private var lastLayoutSent = ""

    init(app: GameApp, jit: Bool, onEnd: @escaping () -> Void) {
        self.app = app
        self.jit = jit
        self.onEnd = onEnd
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError() }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        gameView.backgroundColor = .black
        gameView.isMultipleTouchEnabled = false
        gameView.metalLayer.pixelFormat = .bgra8Unorm
        gameView.metalLayer.framebufferOnly = true
        gameView.onTouch = { [weak self] phase, point in self?.touch(phase, point) }
        view.addSubview(gameView)

        overlay.isMultipleTouchEnabled = true
        overlay.reach = N3DSSettings.touchReach
        view.addSubview(overlay)
        buildControls()

        miniScreenButton.accessibilityLabel = "Swap screens"
        miniScreenButton.addTarget(self, action: #selector(swapScreens), for: .touchUpInside)
        let badge = UIImageView(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)))
        badge.tintColor = .white
        badge.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        badge.contentMode = .center
        badge.layer.cornerRadius = 9
        badge.clipsToBounds = true
        badge.frame = CGRect(x: 0, y: 0, width: 18, height: 18)
        badge.tag = 1
        miniScreenButton.addSubview(badge)
        overlay.addSubview(miniScreenButton)

        // (the menu, fast forward and swap buttons live in the quick menu now: HOME opens it)

        fpsLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        fpsLabel.textColor = UIColor.white.withAlphaComponent(0.8)
        fpsLabel.isHidden = !UserDefaults.standard.bool(forKey: "v3k.hud.enabled")
        view.addSubview(fpsLabel)
        view.addSubview(inputHUD)
        inputHUD.active = UserDefaults.standard.bool(forKey: "n3ds.showInputs")

        loadingLabel.text = "Starting \(app.title)…"
        loadingLabel.textColor = .white
        loadingLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        loadingLabel.textAlignment = .center
        loadingLabel.numberOfLines = 2
        view.addSubview(loadingLabel)
        loadingSpinner.color = .white
        loadingSpinner.startAnimating()
        view.addSubview(loadingSpinner)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appInactive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(controllersChanged), name: .GCControllerDidConnect, object: nil)
        center.addObserver(self, selector: #selector(controllersChanged), name: .GCControllerDidDisconnect, object: nil)
        center.addObserver(self, selector: #selector(controllersChanged), name: .GCControllerDidBecomeCurrent, object: nil)
        center.addObserver(self, selector: #selector(thermalChanged), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        controllersChanged()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIApplication.shared.isIdleTimerDisabled = true
        if let scene = view.window?.windowScene {
            scene.compatRequestOrientations(.allButUpsideDown)
        }
        boot()
        // Once per game: this runs again whenever a sheet over the game closes, and starting TV mode
        // again would take the TV's picture down and up each time
        guard booted, !sessionHooksStarted else { return }
        sessionHooksStarted = true
        tv.start()
        InstantReplay.shared.gameStarted()
        DualSenseExtras.shared.gameStarted(.n3ds)
        HinokiHandoff.playing(titleId: app.titleId, title: app.title)
    }

    private var sessionHooksStarted = false

    private var isPortrait: Bool { view.bounds.height > view.bounds.width }
    /// One of Hinoki's own landscape layouts (screens placed around the controls)
    private var hinokiLayout: Bool { !isPortrait && N3DSSettings.hinokiLayouts.contains(N3DSSettings.landscapeLayout) }

    // MARK: Layout

    /// Hinoki's landscape layout: the big screen centred between the two columns of controls, the
    /// other small in the right column (phones), or both stacked in the middle when there's height for
    /// it (iPad). In the view's points.
    private struct ScreenPlan {
        var top: CGRect
        var bottom: CGRect
        var mini: CGRect? = nil // the small screen (tap to swap), phones only
        var gutter: CGFloat = 0
        /// Side-by-side layouts: the controls go in this band along the bottom (nil: in two columns)
        var strip: CGRect? = nil
    }

    /// Both screens side by side, from the top of the window: "sbs" leaves a band below for the
    /// controls, "sbs-top" makes them as large as the width allows (the controls then reach up over the
    /// bottom of the screens). Swapping puts the touch screen on the left.
    private func sideBySidePlan(bounds: CGRect, safe: UIEdgeInsets, unit: CGFloat, largest: Bool) -> ScreenPlan {
        let width = bounds.width, height = bounds.height
        let wanted = min(max(height * 0.36, 118), 175) * CGFloat(min(max(N3DSSettings.controlsScale, 0.8), 1.25))
        let band = largest ? 0 : wanted
        let scale = min((height - band - max(safe.bottom, 6)) / 240, (width - 8) / 720) * N3DSSettings.bigScreenSize
        let total = 720 * scale
        let x = (width - total) / 2
        let topRect: CGRect, bottomRect: CGRect
        if bottomScreenBig {
            bottomRect = CGRect(x: x, y: 0, width: 320 * scale, height: 240 * scale)
            topRect = CGRect(x: bottomRect.maxX, y: 0, width: 400 * scale, height: 240 * scale)
        } else {
            topRect = CGRect(x: x, y: 0, width: 400 * scale, height: 240 * scale)
            bottomRect = CGRect(x: topRect.maxX, y: 0, width: 320 * scale, height: 240 * scale)
        }
        let bottomEdge = height - max(safe.bottom, 8)
        let stripTop = min(topRect.maxY + 6, bottomEdge - wanted)
        return ScreenPlan(top: topRect, bottom: bottomRect, strip: CGRect(x: 0, y: stripTop, width: width, height: bottomEdge - stripTop))
    }

    private func screenPlan(bounds: CGRect, safe: UIEdgeInsets, unit: CGFloat) -> ScreenPlan {
        let width = bounds.width, height = bounds.height
        let gutter = min(max(width * 0.21, 124), 220) * CGFloat(min(max(N3DSSettings.controlsScale, 0.8), 1.25))
        let centre = width - gutter * 2
        let rowSpace: CGFloat = 34 // the icon buttons above the screens

        // both stacked in the middle (iPad, iPhone Duo open), meeting at the middle of the window: on
        // a foldable held half open like a laptop the fold runs there, between the screens like a 3DS
        // hinge
        let hinge: CGFloat = 10
        let half = height / 2
        let screenHeight = min(half - hinge / 2 - rowSpace, half - hinge / 2 - 8, centre * 0.6) * N3DSSettings.bigScreenSize
        // the big one alone
        let bigAspect: CGFloat = bottomScreenBig ? 4.0 / 3 : 5.0 / 3
        let bigHeight = min(height - rowSpace * 2, centre / bigAspect) * N3DSSettings.bigScreenSize
        let bigWidth = bigHeight * bigAspect
        if screenHeight / 0.6 >= bigWidth * 0.75 {
            let topSize = CGSize(width: screenHeight / 0.6, height: screenHeight)
            let bottomSize = CGSize(width: screenHeight / 0.75, height: screenHeight)
            let upper = bottomScreenBig ? bottomSize : topSize, lower = bottomScreenBig ? topSize : bottomSize
            let upperRect = CGRect(x: (width - upper.width) / 2, y: half - hinge / 2 - upper.height, width: upper.width, height: upper.height)
            let lowerRect = CGRect(x: (width - lower.width) / 2, y: half + hinge / 2, width: lower.width, height: lower.height)
            return ScreenPlan(top: bottomScreenBig ? lowerRect : upperRect, bottom: bottomScreenBig ? upperRect : lowerRect, mini: nil, gutter: gutter)
        }
        let big = CGRect(x: (width - bigWidth) / 2, y: max(rowSpace, (height - bigHeight) / 2), width: bigWidth, height: bigHeight)
        let inset = max(safe.right * 0.45, 10)
        let miniWidth = min((gutter - inset - 10) * N3DSSettings.smallScreenSize, (width - inset) * 0.45)
        let miniAspect: CGFloat = bottomScreenBig ? 5.0 / 3 : 4.0 / 3
        let mini = CGRect(x: width - inset - miniWidth, y: max(safe.top, 8) + 34 * unit + 10, width: miniWidth, height: miniWidth / miniAspect)
        return ScreenPlan(top: bottomScreenBig ? mini : big, bottom: bottomScreenBig ? big : mini, mini: mini, gutter: gutter)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        let safe = view.safeAreaInsets
        // the display this window is on (a foldable has two)
        let scale = view.traitCollection.displayScale > 0 ? view.traitCollection.displayScale : (view.window?.screen.scale ?? 2)
        var plan: ScreenPlan?
        var portraitPlan: ScreenPlan?
        if isPortrait {
            // the two screens stacked at the top (400x240 over 320x240), the controls below
            if let custom = portraitScreenPlan(bounds: bounds) {
                // sized by the player: the screens take only the height they need, the controls get the rest
                portraitPlan = custom
                gameView.frame = CGRect(x: 0, y: safe.top, width: bounds.width, height: max(custom.top.maxY, custom.bottom.maxY))
            } else {
                let height = min(bounds.width * 480 / 400, bounds.height * 0.6)
                gameView.frame = CGRect(x: 0, y: safe.top, width: bounds.width, height: height)
            }
        } else {
            gameView.frame = bounds
            switch N3DSSettings.landscapeLayout {
            case "hinoki": plan = screenPlan(bounds: bounds, safe: safe, unit: controlUnit)
            case "sbs": plan = sideBySidePlan(bounds: bounds, safe: safe, unit: controlUnit, largest: false)
            case "sbs-top": plan = sideBySidePlan(bounds: bounds, safe: safe, unit: controlUnit, largest: true)
            default: break
            }
        }
        overlay.frame = bounds
        layoutControls(plan: plan)
        if inputHUD.active { inputHUD.place(in: view) }
        fpsLabel.frame = CGRect(x: max(safe.left, 8) + 4, y: max(safe.top, 4), width: 160, height: 16)
        loadingLabel.frame = CGRect(x: 20, y: gameView.frame.midY + 30, width: bounds.width - 40, height: 44)
        loadingSpinner.center = CGPoint(x: gameView.frame.midX, y: gameView.frame.midY - 10)

        gameView.metalLayer.contentsScale = scale
        let size = CGSize(width: gameView.bounds.width * scale, height: gameView.bounds.height * scale)
        gameView.metalLayer.drawableSize = size
        if let plan { sendScreenPlan(plan, scale: scale) }
        if isPortrait { sendPortraitPlan(portraitPlan, scale: scale) }
        if Self.layoutPreview { showPreviewScreens(landscape: plan, portrait: portraitPlan) }
        overlay.touchScreen = touchScreenRect(landscape: plan, portrait: portraitPlan)
        if booted && (size != lastSize || isPortrait != lastPortrait) {
            v3k_n3ds_surface_changed(Int32(size.width), Int32(size.height), Float(scale), isPortrait)
        }
        lastSize = size
        lastPortrait = isPortrait
    }

    /// Upright with screen sizes other than 100% (and the standard upright layout): the screens one above
    /// the other at the top, each centred, in the game view's points. nil: the core's own upright layout.
    private func portraitScreenPlan(bounds: CGRect) -> ScreenPlan? {
        let topSize = N3DSSettings.portraitTopSize, touchSize = N3DSSettings.portraitTouchSize
        guard topSize != 1 || touchSize != 1, N3DSSettings.value("portrait_layout_option") == "0" else { return nil }
        let width = bounds.width
        let swapped = N3DSSettings.value("swap_screen") == "1"
        // at 100%: the upper screen the full width, the lower one 0.8 of it (the core's own layout)
        var topWidth = width * (swapped ? 0.8 : 1) * topSize
        var touchWidth = width * (swapped ? 1 : 0.8) * touchSize
        touchWidth = min(touchWidth, width)
        // never more than 62% of the height (the controls need the rest)
        let total = topWidth * 0.6 + touchWidth * 0.75
        let cap = bounds.height * 0.62
        if total > cap {
            topWidth *= cap / total
            touchWidth *= cap / total
        }
        let topSizeRect = CGSize(width: topWidth, height: topWidth * 0.6)
        let touchSizeRect = CGSize(width: touchWidth, height: touchWidth * 0.75)
        let upper = swapped ? touchSizeRect : topSizeRect, lower = swapped ? topSizeRect : touchSizeRect
        let upperRect = CGRect(x: ((width - upper.width) / 2).rounded(), y: 0, width: upper.width, height: upper.height)
        let lowerRect = CGRect(x: ((width - lower.width) / 2).rounded(), y: upperRect.maxY, width: lower.width, height: lower.height)
        return ScreenPlan(top: swapped ? lowerRect : upperRect, bottom: swapped ? upperRect : lowerRect)
    }

    private var lastPortraitSent = ""
    /// The core is on the custom upright layout (set here), not the chosen one
    private var portraitCustomActive = false

    /// Upright: Azahar's custom upright layout (1) with the rectangles above, or the chosen upright layout
    private func sendPortraitPlan(_ plan: ScreenPlan?, scale: CGFloat) {
        guard let plan else {
            if portraitCustomActive {
                portraitCustomActive = false
                lastPortraitSent = ""
                v3k_n3ds_set_setting("portrait_layout_option", N3DSSettings.value("portrait_layout_option"))
            }
            return
        }
        func px(_ value: CGFloat) -> String { String(max(Int((value * scale).rounded()), 0)) }
        // the core swaps the two rectangles itself when the screens are swapped
        let swapped = N3DSSettings.value("swap_screen") == "1"
        let first = swapped ? plan.bottom : plan.top, second = swapped ? plan.top : plan.bottom
        let values = [("custom_portrait_top_x", first.minX), ("custom_portrait_top_y", first.minY),
                      ("custom_portrait_top_width", first.width), ("custom_portrait_top_height", first.height),
                      ("custom_portrait_bottom_x", second.minX), ("custom_portrait_bottom_y", second.minY),
                      ("custom_portrait_bottom_width", second.width), ("custom_portrait_bottom_height", second.height)]
        let signature = values.map { px($0.1) }.joined(separator: ",")
        guard signature != lastPortraitSent else { return }
        lastPortraitSent = signature
        for (key, value) in values { v3k_n3ds_set_setting(key, px(value)) }
        v3k_n3ds_set_setting("portrait_layout_option", "1")
        portraitCustomActive = true
    }

    /// Hinoki's layout is Azahar's custom layout (6) with the rectangles worked out here, in pixels
    private func sendScreenPlan(_ plan: ScreenPlan, scale: CGFloat) {
        func px(_ value: CGFloat) -> String { String(max(Int((value * scale).rounded()), 0)) }
        let values = [("custom_top_x", plan.top.minX), ("custom_top_y", plan.top.minY), ("custom_top_width", plan.top.width),
                      ("custom_top_height", plan.top.height), ("custom_bottom_x", plan.bottom.minX), ("custom_bottom_y", plan.bottom.minY),
                      ("custom_bottom_width", plan.bottom.width), ("custom_bottom_height", plan.bottom.height)]
        let signature = values.map { px($0.1) }.joined(separator: ",")
        guard signature != lastLayoutSent else { return }
        lastLayoutSent = signature
        v3k_n3ds_set_setting("swap_screen", "0")
        for (key, value) in values { v3k_n3ds_set_setting(key, px(value)) }
        v3k_n3ds_set_setting("layout_option", "6")
    }

    private var controlUnit: CGFloat {
        let bounds = view.bounds
        let base = isPortrait ? bounds.width / 390 : min(bounds.height / 393, 1.3)
        return min(max(base, 0.75), 1.4) * CGFloat(N3DSSettings.controlsScale)
    }

    // MARK: Controls

    private func buildControls() {
        let faceColors: [(N3DSKey, String, UIColor)] = [
            (.x, "X", UIColor(red: 0.36, green: 0.52, blue: 1.0, alpha: 1)),
            (.a, "A", UIColor(red: 1.0, green: 0.33, blue: 0.36, alpha: 1)),
            (.b, "B", UIColor(red: 1.0, green: 0.82, blue: 0.25, alpha: 1)),
            (.y, "Y", UIColor(red: 0.35, green: 0.82, blue: 0.45, alpha: 1)),
        ]
        for (key, title, color) in faceColors {
            buttons.append(N3DSPadButton(key, title: title, accent: color, fontSize: 21))
        }
        for (key, title) in [(N3DSKey.l, "L"), (.r, "R"), (.zl, "ZL"), (.zr, "ZR")] {
            buttons.append(N3DSPadButton(key, title: title, fontSize: 16))
        }
        for (key, title) in [(N3DSKey.start, "START"), (.select, "SELECT"), (.home, "HOME")] {
            buttons.append(N3DSPadButton(key, title: title, fontSize: 11))
        }
        for button in buttons {
            button.changed = { [weak self] key, pressed in
                guard let self else { return }
                // HOME opens Hinoki's quick menu (the 3DS HOME button is a tile in it)
                if key == .home {
                    if !pressed { showMenu() }
                    return
                }
                if pressed { touchMask |= key.rawValue } else { touchMask &= ~key.rawValue }
            }
            overlay.addSubview(button)
        }
        // A B X Y take their touches through one area (slide and roll between them)
        let face = [N3DSKey.a, .b, .x, .y].compactMap { button($0) }
        face.forEach { $0.isUserInteractionEnabled = false }
        facePad.buttons = face
        facePad.changed = { [weak self] key, pressed in
            guard let self else { return }
            if pressed { touchMask |= key.rawValue } else { touchMask &= ~key.rawValue }
        }
        overlay.addSubview(facePad)
        dpad.changed = { [weak self] mask in self?.dpadMask = mask }
        circle.changed = { [weak self] x, y in self?.circleStick = CGPoint(x: x, y: y) }
        cstick.changed = { [weak self] x, y in self?.cStickTouch = CGPoint(x: x, y: y) }
        overlay.addSubview(dpad)
        overlay.addSubview(cstick)
        // under the buttons: a floating Circle Pad's landing area reaches behind them
        overlay.insertSubview(circle, at: 0)
        applyControlsVisibility()
    }

    private func button(_ key: N3DSKey) -> N3DSPadButton? { buttons.first { $0.key == key } }

    private func place(_ key: N3DSKey, _ frame: CGRect) { button(key)?.frame = frame }

    /// Where everything goes, made to be held: the Circle Pad where the left thumb rests (lower left),
    /// A B X Y where the right thumb rests (lower right), the D-pad and C-stick just above them, L/ZL and
    /// R/ZR in the top corners, SELECT HOME START (with the menu, fast forward and swap) in one small row.
    /// Then the player's own moves and sizes (Edit controls) on top.
    private func layoutControls(plan: ScreenPlan?) {
        let bounds = view.bounds, safe = view.safeAreaInsets
        let u = controlUnit
        let newMode = N3DSSettings.new3DS
        var circleFrame = CGRect.zero
        miniScreenButton.isHidden = true

        if comfortStyle {
            circleFrame = layoutComfort(plan: plan, u: u, newMode: newMode)
        } else if vitaStyle {
            circleFrame = layoutVita(plan: plan, u: u, newMode: newMode)
        } else if isPortrait {
            let left = safe.left + 14 * u, right = bounds.width - safe.right - 14 * u
            let bottom = bounds.height - max(safe.bottom, 10) - 6 * u
            let top = gameView.frame.maxY + 8 * u
            let shoulderW = 62 * u, shoulderH = 36 * u
            placeShoulders(left: left, right: right, top: top, width: shoulderW, height: shoulderH)

            let small = 28 * u, pillW = 66 * u
            let rowY = bottom - small
            placeSystemRow(center: CGPoint(x: bounds.midX, y: rowY + small / 2), pillW: pillW, height: small, withIcons: false)

            // left: the D-pad, the Circle Pad under it; right: the C-stick, A B X Y under it
            let areaTop = top + shoulderH + 10 * u, areaBottom = rowY - 8 * u
            let space = areaBottom - areaTop
            let stick = min(124 * u, space * 0.52, (right - left) * 0.36)
            let dpadSize = max(min(112 * u, space - stick - 8 * u, (right - left) * 0.33), 64)
            circleFrame = CGRect(x: left, y: areaBottom - stick, width: stick, height: stick)
            dpad.frame = CGRect(x: left + (stick - dpadSize) / 2 + 10 * u, y: max(areaTop, circleFrame.minY - 8 * u - dpadSize), width: dpadSize, height: dpadSize)
            let face = min(56 * u, (right - left) * 0.36 / 3.1, space / 4.3)
            let faceCenter = CGPoint(x: right - face * 1.55, y: areaBottom - face * 1.55)
            layoutFace(center: faceCenter, size: face)
            let cSize = newMode ? max(min(54 * u, space - face * 3.1 - 8 * u), 0) : 0
            cstick.frame = CGRect(x: faceCenter.x - face * 1.55 - cSize * 0.2, y: max(areaTop, faceCenter.y - face * 1.55 - 8 * u - cSize), width: cSize, height: cSize)
        } else if let strip = plan?.strip {
            circleFrame = layoutBand(strip, plan: plan, u: u, newMode: newMode)
        } else {
            // two columns: in Hinoki's big + small layout outside the screens, over their edges in the
            // overlay layouts
            let gutter = plan?.gutter ?? min(max(bounds.width * 0.2, 130), 230) * CGFloat(min(max(N3DSSettings.controlsScale, 0.8), 1.25))
            let leftX = max(safe.left * 0.45, 10), rightEdge = bounds.width - max(safe.right * 0.45, 10)
            let column = gutter - leftX - 8
            let top = max(safe.top, 6)
            let bottom = bounds.height - max(safe.bottom, 6)
            let shoulderH = 34 * u
            placeShoulders(left: leftX, right: rightEdge, top: top, width: newMode ? column * 0.56 : column, height: shoulderH, columnWidth: column)

            // left column: the Circle Pad at the bottom (where the thumb rests), the D-pad above it
            let leftTop = top + shoulderH + 8
            let stick = min(column, 126 * u, (bottom - leftTop) * 0.55)
            circleFrame = CGRect(x: leftX + (column - stick) / 2, y: bottom - stick, width: stick, height: stick)
            let dpadRoom = circleFrame.minY - 6 - leftTop
            let dpadSize = max(min(column * 0.96, 116 * u, dpadRoom), 64)
            dpad.frame = CGRect(x: leftX + (column - dpadSize) / 2, y: max(leftTop, circleFrame.minY - 6 - dpadSize), width: dpadSize, height: dpadSize)

            // right column: (the small screen,) the C-stick, A B X Y at the bottom
            var rightTop = top + shoulderH + 8
            if let mini = plan?.mini {
                miniScreenButton.isHidden = false
                miniScreenButton.frame = mini
                miniScreenButton.viewWithTag(1)?.frame = CGRect(x: mini.width - 20, y: 2, width: 18, height: 18)
                rightTop = mini.maxY + 8
            }
            let face = min(column / 3.1, 54 * u, (bottom - rightTop) / 3.6)
            let faceCenter = CGPoint(x: rightEdge - column / 2, y: bottom - face * 1.55)
            layoutFace(center: faceCenter, size: face)
            let faceTop = faceCenter.y - face * 1.55
            let cRoom = faceTop - 6 - rightTop
            var cSize = newMode ? max(min(52 * u, cRoom, column * 0.42), 0) : 0
            cstick.frame = CGRect(x: rightEdge - column, y: faceTop - 6 - cSize, width: cSize, height: cSize)
            if newMode && cSize < 34 {
                // no room above the buttons (under a tall small screen): just inside them instead
                cSize = 40 * u
                cstick.frame = CGRect(x: rightEdge - column - cSize * 0.5, y: faceTop - cSize * 0.4, width: cSize, height: cSize)
            }

            // SELECT HOME [menu » ⇅] START across the top, between the shoulder buttons
            var rowY = top + 15
            if let plan {
                let centralTop = plan.mini == nil ? min(plan.top.minY, plan.bottom.minY) : (bottomScreenBig ? plan.bottom.minY : plan.top.minY)
                if centralTop > 30 { rowY = centralTop / 2 }
            }
            placeSystemRow(center: CGPoint(x: bounds.midX, y: max(rowY, 15)), pillW: 60 * u, height: 26 * u, withIcons: true)
        }

        circleFrame = applyPlacements(circleFrame: circleFrame)
        circleFrameNow = circleFrame
        facePad.fit()

        // Floating Circle Pad: the pad comes to the thumb anywhere around where it's drawn (never over
        // the touch screen)
        if N3DSSettings.floatingStick && editor == nil {
            var zone = circleFrame.insetBy(dx: -circleFrame.width * 0.6, dy: -circleFrame.width * 0.6).intersection(bounds)
            if isPortrait {
                zone = zone.intersection(CGRect(x: 0, y: gameView.frame.maxY, width: bounds.width, height: bounds.height - gameView.frame.maxY))
            } else if let plan {
                let touch = plan.bottom
                if zone.intersects(touch) {
                    if touch.minX >= circleFrame.maxX {
                        zone.size.width = touch.minX - zone.minX
                    } else if touch.maxY <= circleFrame.minY {
                        let cut = touch.maxY - zone.minY
                        zone.origin.y += cut
                        zone.size.height -= cut
                    } else {
                        zone = circleFrame
                    }
                }
            } else {
                // Azahar's layouts: where the touch screen is isn't known here, keep the area tight
                zone = circleFrame.insetBy(dx: -circleFrame.width * 0.3, dy: -circleFrame.width * 0.3).intersection(bounds)
            }
            circle.frame = zone.union(circleFrame)
            circle.configure(floating: true, pad: circleFrame)
        } else {
            circle.frame = circleFrame
            circle.configure(floating: false, pad: circleFrame)
        }
        editor?.refresh()
    }

    private func placeShoulders(left: CGFloat, right: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat, columnWidth: CGFloat? = nil) {
        place(.l, CGRect(x: left, y: top, width: width, height: height))
        place(.r, CGRect(x: right - width, y: top, width: width, height: height))
        let zlWidth = max(columnWidth.map { $0 - width - 6 } ?? width * 0.75, 0)
        place(.zl, CGRect(x: left + width + 6, y: top, width: zlWidth, height: height))
        place(.zr, CGRect(x: right - width - 6 - zlWidth, y: top, width: zlWidth, height: height))
    }

    /// SELECT and HOME on the left of the row, START on the right, the icon buttons in the middle (or not)
    private func placeSystemRow(center: CGPoint, pillW: CGFloat, height: CGFloat, withIcons: Bool) {
        // (no icon buttons any more: HOME opens the quick menu)
        let icons: CGFloat = 12
        place(.select, CGRect(x: center.x - icons / 2 - pillW * 2 - 6, y: center.y - height / 2, width: pillW, height: height))
        place(.home, CGRect(x: center.x - icons / 2 - pillW, y: center.y - height / 2, width: pillW, height: height))
        place(.start, CGRect(x: center.x + icons / 2, y: center.y - height / 2, width: pillW, height: height))
    }

    // MARK: Comfort layout

    /// The comfort style. A thumb pivots from the phone's lower corner, so its tip sweeps an arc: it
    /// rests about a third of the way up, reaches up-and-out easily and down-and-in easily, and has to
    /// curl to reach the very bottom edge or stretch to the top corner. So on each side the control used
    /// most (Circle Pad, A B X Y) sits where the thumb rests, the other one (D-pad, C-stick) up and out
    /// from it along the arc, nothing hugs the edges, and the shoulder buttons are bigger targets.
    /// Returns where the Circle Pad goes.
    private func layoutComfort(plan: ScreenPlan?, u: CGFloat, newMode: Bool) -> CGRect {
        let bounds = view.bounds, safe = view.safeAreaInsets
        if isPortrait {
            let left = safe.left + 16 * u, right = bounds.width - safe.right - 16 * u
            let top = gameView.frame.maxY + 8 * u
            let shoulderW = 72 * u, shoulderH = 40 * u
            placeShoulders(left: left, right: right, top: top, width: shoulderW, height: shoulderH)

            let bottom = bounds.height - max(safe.bottom, 12) - 8 * u
            let areaTop = top + shoulderH + 10 * u
            let space = max(bottom - areaTop, 120)
            let half = (right - left) / 2
            // the thumb rests a bit over a third of the way up
            let stick = min(128 * u, space * 0.46, half * 0.78)
            let circleCenter = CGPoint(x: left + half * 0.52, y: min(bottom - space * 0.36, bottom - stick / 2))
            let circleFrame = CGRect(x: circleCenter.x - stick / 2, y: circleCenter.y - stick / 2, width: stick, height: stick)
            let dpadSize = max(min(112 * u, circleFrame.minY - 8 * u - areaTop, half * 0.7), 64)
            dpad.frame = CGRect(x: max(left, circleFrame.minX - dpadSize * 0.32), y: max(areaTop, circleFrame.minY - 8 * u - dpadSize),
                                width: dpadSize, height: dpadSize)

            let face = min(58 * u, half * 0.84 / 3.2, space / 4.4)
            let faceCenter = CGPoint(x: right - half * 0.52, y: circleCenter.y)
            layoutFace(center: faceCenter, size: face, spacing: 1.12)
            let faceTop = faceCenter.y - face * 1.62
            let cSize = newMode ? max(min(56 * u, faceTop - 8 * u - areaTop), 0) : 0
            cstick.frame = CGRect(x: min(right - cSize, faceCenter.x + face * 0.6), y: max(areaTop, faceTop - 8 * u - cSize), width: cSize, height: cSize)

            // SELECT HOME START up between the D-pad and the C-stick: out of the thumbs' way
            let small = 28 * u
            let rightLimit = newMode ? min(cstick.frame.minX, faceCenter.x - face * 1.62) : faceCenter.x - face * 1.62
            let pillW = max(min(56 * u, (rightLimit - dpad.frame.maxX - 24) / 3), 40)
            let rowWidth = pillW * 3 + 12
            let rowX = min(max((dpad.frame.maxX + rightLimit) / 2, bounds.midX - 30), bounds.midX + 30) - rowWidth / 2
            let rowY = areaTop
            place(.select, CGRect(x: rowX, y: rowY, width: pillW, height: small))
            place(.home, CGRect(x: rowX + pillW + 6, y: rowY, width: pillW, height: small))
            place(.start, CGRect(x: rowX + rowWidth - pillW, y: rowY, width: pillW, height: small))
            return circleFrame
        }

        if let strip = plan?.strip {
            return layoutComfortBand(strip, plan: plan, u: u, newMode: newMode)
        }

        // two columns: beside the screens (Hinoki's layout) or over their edges (the overlay layouts)
        let gutter = plan?.gutter ?? min(max(bounds.width * 0.2, 130), 230) * CGFloat(min(max(N3DSSettings.controlsScale, 0.8), 1.25))
        let leftX = max(safe.left * 0.45, 10) + 6 * u, rightEdge = bounds.width - max(safe.right * 0.45, 10) - 6 * u
        let column = gutter - leftX - 4
        let top = max(safe.top, 6)
        let bottom = bounds.height - max(safe.bottom, 8) - 10 * u
        let shoulderH = 40 * u
        placeShoulders(left: leftX, right: rightEdge, top: top, width: newMode ? column * 0.56 : column, height: shoulderH, columnWidth: column)
        let restY = bottom - (bottom - top) * 0.3

        // left: the Circle Pad where the thumb rests, a little in from the edge; the D-pad up and out
        let leftTop = top + shoulderH + 10 * u
        let stick = min(column * 0.94, 126 * u, (bottom - leftTop) * 0.5)
        let circleCenter = CGPoint(x: leftX + column * 0.5 + min(column * 0.06, (column - stick) / 2),
                                   y: min(max(restY, leftTop + stick / 2 + 70 * u), bottom - stick / 2))
        let circleFrame = CGRect(x: circleCenter.x - stick / 2, y: circleCenter.y - stick / 2, width: stick, height: stick)
        let dpadSize = max(min(column * 0.88, 112 * u, circleFrame.minY - 8 * u - leftTop), 64)
        dpad.frame = CGRect(x: max(leftX - 4, circleCenter.x - dpadSize / 2 - column * 0.1), y: max(leftTop, circleFrame.minY - 8 * u - dpadSize),
                            width: dpadSize, height: dpadSize)

        // right: (the small screen,) A B X Y where the thumb rests, the C-stick up and in from them
        var rightTop = top + shoulderH + 10 * u
        if let mini = plan?.mini {
            miniScreenButton.isHidden = false
            miniScreenButton.frame = mini
            miniScreenButton.viewWithTag(1)?.frame = CGRect(x: mini.width - 20, y: 2, width: 18, height: 18)
            rightTop = mini.maxY + 8
        }
        let face = min(column / 3.2, 56 * u, (bottom - rightTop) / 3.6)
        let reach = face * 1.6
        let cWanted = newMode ? min(50 * u, column * 0.4) : 0
        // as close to the resting height as the C-stick above them allows
        let lowest = bottom - reach
        let highest = rightTop + (newMode ? cWanted + 8 * u : 0) + reach
        let faceCenter = CGPoint(x: rightEdge - column / 2, y: min(max(restY, highest), lowest))
        layoutFace(center: faceCenter, size: face, spacing: 1.1)
        let faceTop = faceCenter.y - reach
        var cSize = newMode ? max(min(cWanted, faceTop - 8 * u - rightTop), 0) : 0
        cstick.frame = CGRect(x: rightEdge - column, y: faceTop - 8 * u - cSize, width: cSize, height: cSize)
        if newMode && cSize < 34 {
            // no room above the buttons (under a tall small screen): just inside them instead
            cSize = 40 * u
            cstick.frame = CGRect(x: rightEdge - column - cSize * 0.5, y: faceTop - cSize * 0.4, width: cSize, height: cSize)
        }

        // SELECT HOME [menu » ⇅] START across the top, between the shoulder buttons
        var rowY = top + 15
        if let plan {
            let centralTop = plan.mini == nil ? min(plan.top.minY, plan.bottom.minY) : (bottomScreenBig ? plan.bottom.minY : plan.top.minY)
            if centralTop > 30 { rowY = centralTop / 2 }
        }
        placeSystemRow(center: CGPoint(x: bounds.midX, y: max(rowY, 15)), pillW: 60 * u, height: 26 * u, withIcons: true)
        return circleFrame
    }

    /// Comfort in the side-by-side band: on each side the main control in from the edge and a little
    /// lower, the other one beside it towards the middle and a little higher (along the thumb's arc)
    private func layoutComfortBand(_ band: CGRect, plan: ScreenPlan?, u: CGFloat, newMode: Bool) -> CGRect {
        let safe = view.safeAreaInsets
        let left = band.minX + max(safe.left * 0.45, 10) + 8 * u, right = band.maxX - max(safe.right * 0.45, 10) - 8 * u
        let height = band.height
        let gap = 14 * u
        var dpadSize = min(height * 0.84, 108 * u), stick = min(height * 0.9, 124 * u)
        var face = min(height / 3.3, 52 * u)
        var cSize = newMode ? min(height * 0.42, 50 * u) : 0
        let pillW = 58 * u, small = 26 * u
        let middle = pillW * 3 + 12
        let needed = dpadSize + stick + face * 3.3 + cSize + middle + gap * 6
        let fit = min(1, (right - left) / needed)
        if fit < 1 {
            dpadSize *= fit
            stick *= fit
            face *= fit
            cSize *= fit
        }
        // the slope along the arc: what the band's height leaves
        let slope = min(max(height - stick, 0) / 2, 14 * u)
        let midY = band.midY

        let screens = plan.map { $0.top.union($0.bottom) } ?? .zero
        let margin = screens.minX - left
        let top = max(safe.top, 6)
        if margin >= 50 {
            let w = min(margin - 6, 74 * u), h = min(44 * u, (screens.height - 12) / 2)
            place(.l, CGRect(x: left, y: top, width: w, height: h))
            place(.zl, CGRect(x: left, y: top + h + 6, width: w, height: h))
            place(.r, CGRect(x: right - w, y: top, width: w, height: h))
            place(.zr, CGRect(x: right - w, y: top + h + 6, width: w, height: h))
        } else {
            placeShoulders(left: left, right: right, top: top, width: 68 * u, height: 36 * u)
        }

        let circleFrame = CGRect(x: left, y: midY - stick / 2 + slope, width: stick, height: stick)
        dpad.frame = CGRect(x: circleFrame.maxX + gap, y: midY - dpadSize / 2 - slope, width: dpadSize, height: dpadSize)

        let faceCenter = CGPoint(x: right - face * 1.62, y: midY + slope)
        layoutFace(center: faceCenter, size: face, spacing: 1.12)
        cstick.frame = CGRect(x: faceCenter.x - face * 1.62 - gap - cSize, y: midY - cSize / 2 - slope, width: cSize, height: cSize)

        let centreX = (dpad.frame.maxX + (newMode ? cstick.frame.minX : faceCenter.x - face * 1.62)) / 2
        let rowY = band.maxY - small
        place(.select, CGRect(x: centreX - pillW * 1.5 - 6, y: rowY, width: pillW, height: small))
        place(.home, CGRect(x: centreX - pillW / 2, y: rowY, width: pillW, height: small))
        place(.start, CGRect(x: centreX + pillW / 2 + 6, y: rowY, width: pillW, height: small))
        return circleFrame
    }

    /// Side-by-side layouts: the controls in a band along the bottom, left to right
    /// [Circle Pad] [D-pad]   [SELECT HOME START, icons above]   [C-stick] [A B X Y], the shoulder
    /// buttons in the margins beside the screens (or in the top corners when there's no margin).
    /// Returns where the Circle Pad goes.
    private func layoutBand(_ band: CGRect, plan: ScreenPlan?, u: CGFloat, newMode: Bool) -> CGRect {
        let safe = view.safeAreaInsets
        let left = band.minX + max(safe.left * 0.45, 10), right = band.maxX - max(safe.right * 0.45, 10)
        let height = band.height
        let gap = 12 * u
        var dpadSize = min(height * 0.9, 116 * u), stick = min(height * 0.96, 126 * u)
        var face = min(height / 3.1, 50 * u)
        var cSize = newMode ? min(height * 0.42, 52 * u) : 0
        let pillW = 58 * u, small = 26 * u
        let middle = pillW * 3 + 12
        let needed = dpadSize + stick + face * 3.1 + cSize + middle + gap * 6
        let fit = min(1, (right - left) / needed)
        if fit < 1 {
            dpadSize *= fit
            stick *= fit
            face *= fit
            cSize *= fit
        }
        let midY = band.midY

        // shoulders: beside the screens when there's a margin, else in the top corners
        let screens = plan.map { $0.top.union($0.bottom) } ?? .zero
        let margin = screens.minX - left
        let top = max(safe.top, 6)
        if margin >= 50 {
            let w = min(margin - 6, 70 * u), h = min(40 * u, (screens.height - 12) / 2)
            place(.l, CGRect(x: left, y: top, width: w, height: h))
            place(.zl, CGRect(x: left, y: top + h + 6, width: w, height: h))
            place(.r, CGRect(x: right - w, y: top, width: w, height: h))
            place(.zr, CGRect(x: right - w, y: top + h + 6, width: w, height: h))
        } else {
            placeShoulders(left: left, right: right, top: top, width: 64 * u, height: 32 * u)
        }

        // left: the Circle Pad on the outside (thumb), the D-pad inside it
        let circleFrame = CGRect(x: left, y: midY - stick / 2, width: stick, height: stick)
        dpad.frame = CGRect(x: circleFrame.maxX + gap, y: midY - dpadSize / 2, width: dpadSize, height: dpadSize)

        // right: A B X Y on the outside, the C-stick inside them
        let faceCenter = CGPoint(x: right - face * 1.55, y: midY)
        layoutFace(center: faceCenter, size: face)
        cstick.frame = CGRect(x: faceCenter.x - face * 1.55 - gap - cSize, y: midY - cSize / 2, width: cSize, height: cSize)

        // middle: SELECT HOME START at the bottom, the icon buttons above them
        let centreX = (dpad.frame.maxX + (newMode ? cstick.frame.minX : faceCenter.x - face * 1.55)) / 2
        let rowY = band.maxY - small
        place(.select, CGRect(x: centreX - pillW * 1.5 - 6, y: rowY, width: pillW, height: small))
        place(.home, CGRect(x: centreX - pillW / 2, y: rowY, width: pillW, height: small))
        place(.start, CGRect(x: centreX + pillW / 2 + 6, y: rowY, width: pillW, height: small))
        return circleFrame
    }

    // MARK: PS Vita style

    /// A traditional controller layout, as on a PS Vita: the D-pad and A B X Y up top on each side, the
    /// Circle Pad and C-stick below them towards the middle (where a Vita's sticks are), the C-stick as
    /// big as a stick. Returns where the Circle Pad goes.
    private func layoutVita(plan: ScreenPlan?, u: CGFloat, newMode: Bool) -> CGRect {
        let bounds = view.bounds, safe = view.safeAreaInsets
        if isPortrait {
            let left = safe.left + 14 * u, right = bounds.width - safe.right - 14 * u
            let top = gameView.frame.maxY + 8 * u
            let shoulderW = 70 * u, shoulderH = 38 * u
            placeShoulders(left: left, right: right, top: top, width: shoulderW, height: shoulderH)
            let small = 28 * u
            let bottom = bounds.height - max(safe.bottom, 10) - 6 * u
            let rowY = bottom - small
            placeSystemRow(center: CGPoint(x: bounds.midX, y: rowY + small / 2), pillW: 62 * u, height: small, withIcons: false)

            let areaTop = top + shoulderH + 10 * u, areaBottom = rowY - 10 * u
            let space = max(areaBottom - areaTop, 120)
            let half = (right - left) / 2
            var dpadSize = min(110 * u, half * 0.72), stick = min(118 * u, half * 0.76)
            let fit = min(1, space / (dpadSize * 0.92 + stick))
            dpadSize *= fit
            stick *= fit
            // left: the D-pad up by the edge, the Circle Pad below it towards the middle
            dpad.frame = CGRect(x: left, y: areaTop, width: dpadSize, height: dpadSize)
            let circleFrame = CGRect(x: min(left + half - stick - 4 * u, left + dpadSize * 0.62), y: areaTop + dpadSize * 0.92,
                                     width: stick, height: stick)
            // right: A B X Y up by the edge, the C-stick below them towards the middle
            let face = min(54 * u, half * 0.74 / 3.1, dpadSize / 2.9)
            let faceCenter = CGPoint(x: right - face * 1.55, y: areaTop + dpadSize / 2)
            layoutFace(center: faceCenter, size: face)
            let cSize = newMode ? stick * 0.86 : 0
            cstick.frame = CGRect(x: max(right - half + 4 * u, right - face * 3.1 * 0.62 - cSize), y: circleFrame.midY - cSize / 2,
                                  width: cSize, height: cSize)
            return circleFrame
        }

        if let strip = plan?.strip {
            // the side-by-side band: [D-pad][Circle Pad]  SELECT HOME START  [C-stick][A B X Y], the
            // D-pad and buttons a little higher, the sticks a little lower
            let left = strip.minX + max(safe.left * 0.45, 10), right = strip.maxX - max(safe.right * 0.45, 10)
            let height = strip.height
            let gap = 10 * u
            var dpadSize = min(height * 0.86, 110 * u), stick = min(height * 0.9, 118 * u)
            var face = min(height / 3.2, 50 * u)
            var cSize = newMode ? stick * 0.86 : 0
            let pillW = 58 * u, small = 26 * u
            let needed = dpadSize + stick + face * 3.1 + cSize + pillW * 3 + 12 + gap * 6
            let fit = min(1, (right - left) / needed)
            if fit < 1 {
                dpadSize *= fit
                stick *= fit
                face *= fit
                cSize *= fit
            }
            let slope = min(max(height - stick, 0) / 2, 12 * u)
            let midY = strip.midY
            let screens = plan.map { $0.top.union($0.bottom) } ?? .zero
            let margin = screens.minX - left
            let top = max(safe.top, 6)
            if margin >= 50 {
                let w = min(margin - 6, 70 * u), h = min(40 * u, (screens.height - 12) / 2)
                place(.l, CGRect(x: left, y: top, width: w, height: h))
                place(.zl, CGRect(x: left, y: top + h + 6, width: w, height: h))
                place(.r, CGRect(x: right - w, y: top, width: w, height: h))
                place(.zr, CGRect(x: right - w, y: top + h + 6, width: w, height: h))
            } else {
                placeShoulders(left: left, right: right, top: top, width: 64 * u, height: 32 * u)
            }
            // (the D-pad and buttons never reach up over the screens)
            dpad.frame = CGRect(x: left, y: max(midY - dpadSize / 2 - slope, strip.minY + 4), width: dpadSize, height: dpadSize)
            let circleFrame = CGRect(x: dpad.frame.maxX + gap, y: midY - stick / 2 + slope, width: stick, height: stick)
            let faceCenter = CGPoint(x: right - face * 1.55, y: max(midY - slope, strip.minY + face * 1.55 + 4))
            layoutFace(center: faceCenter, size: face)
            cstick.frame = CGRect(x: faceCenter.x - face * 1.55 - gap - cSize, y: midY - cSize / 2 + slope, width: cSize, height: cSize)
            let centreX = (circleFrame.maxX + (newMode ? cstick.frame.minX : faceCenter.x - face * 1.55)) / 2
            let rowY = strip.maxY - small
            place(.select, CGRect(x: centreX - pillW * 1.5 - 6, y: rowY, width: pillW, height: small))
            place(.home, CGRect(x: centreX - pillW / 2, y: rowY, width: pillW, height: small))
            place(.start, CGRect(x: centreX + pillW / 2 + 6, y: rowY, width: pillW, height: small))
            return circleFrame
        }

        // two columns, beside the screens (Hinoki's layout) or over their edges (the overlay layouts)
        let gutter = plan?.gutter ?? min(max(bounds.width * 0.2, 130), 230) * CGFloat(min(max(N3DSSettings.controlsScale, 0.8), 1.25))
        // (a little in from the edges: the rounded corners and a case's lip)
        let leftX = max(safe.left * 0.45, 10) + 6 * u, rightEdge = bounds.width - max(safe.right * 0.45, 10) - 6 * u
        let column = gutter - leftX - 4
        let top = max(safe.top, 6)
        let bottom = bounds.height - max(safe.bottom, 8) - 6 * u
        let shoulderH = 36 * u
        placeShoulders(left: leftX, right: rightEdge, top: top, width: newMode ? column * 0.56 : column, height: shoulderH, columnWidth: column)

        // A PS Vita's face: the two sides mirror each other. The D-pad and A B X Y sit level by the
        // edges, the Circle Pad and C-stick level below them towards the screen, the same sizes on
        // both sides, with a gap between each pair (they used to touch, and the sides sat at different
        // heights around the small screen, which looked lopsided)
        let leftTop = top + shoulderH + 10 * u
        var rightTop = leftTop
        if let mini = plan?.mini {
            miniScreenButton.isHidden = false
            miniScreenButton.frame = mini
            miniScreenButton.viewWithTag(1)?.frame = CGRect(x: mini.width - 20, y: 2, width: 18, height: 18)
            rightTop = mini.maxY + 8
        }
        let gapV = 8 * u
        var dpadSize = min(column * 0.8, 108 * u), stick = min(column * 0.8, 116 * u)
        // the right side's pair has to fit under the small screen: when that's too tight to keep both
        // sides level, the left side keeps its own height rather than everything shrinking
        let sharedTop = max(leftTop, rightTop)
        let sharedFit = min(1, (bottom - sharedTop - gapV) / (dpadSize + stick))
        let level = sharedFit >= 0.82
        let leftFit = min(1, (bottom - leftTop - gapV) / (dpadSize + stick))
        let rightFit = min(1, (bottom - rightTop - gapV) / (dpadSize + (newMode ? stick * 0.9 : 0)))
        let fit = level ? sharedFit : max(min(leftFit, rightFit), 0.55)
        dpadSize *= fit
        stick *= fit
        let cSize = newMode ? stick * 0.9 : 0
        func blockTop(from top: CGFloat, lower: CGFloat) -> CGFloat {
            top + max((bottom - top - dpadSize - gapV - lower) * 0.3, 0)
        }
        let leftBlock = blockTop(from: level ? sharedTop : leftTop, lower: stick)
        // The D-pad's side arm sits about halfway up, where the Dynamic Island is when the phone is
        // sideways: it moves clear of it (the column has room), as do A B X Y on the other side
        let dpadX = min(max(leftX, safe.left + 2 * u), leftX + column - dpadSize)
        dpad.frame = CGRect(x: dpadX, y: leftBlock, width: dpadSize, height: dpadSize)
        let circleFrame = CGRect(x: leftX + column - stick, y: dpad.frame.maxY + gapV, width: stick, height: stick)

        let face = dpadSize / 3.1
        let rightBlock = level ? leftBlock : blockTop(from: rightTop, lower: cSize)
        let faceRight = max(min(rightEdge, bounds.width - safe.right - 2 * u), rightEdge - column + dpadSize)
        let faceCenter = CGPoint(x: faceRight - face * 1.55, y: rightBlock + dpadSize / 2)
        layoutFace(center: faceCenter, size: face)
        cstick.frame = CGRect(x: rightEdge - column + (stick - cSize) / 2,
                              y: min(rightBlock + dpadSize + gapV + (stick - cSize) / 2, bottom - cSize),
                              width: cSize, height: cSize)

        // SELECT HOME START across the top, between the shoulder buttons
        var rowY = top + 15
        if let plan {
            let centralTop = plan.mini == nil ? min(plan.top.minY, plan.bottom.minY) : (bottomScreenBig ? plan.bottom.minY : plan.top.minY)
            if centralTop > 30 { rowY = centralTop / 2 }
        }
        placeSystemRow(center: CGPoint(x: bounds.midX, y: max(rowY, 15)), pillW: 60 * u, height: 26 * u, withIcons: true)
        return circleFrame
    }

    // MARK: Edit controls (move and resize, kept per screen layout)

    enum ControlGroup: String, CaseIterable {
        case circle, dpad, face, cstick, left, right, system
    }

    struct Placement: Codable, Equatable {
        /// offset as a share of the screen's width and height (so it fits other phones)
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var scale: CGFloat = 1
    }

    private var placements: [String: Placement] = [:]
    /// where the Circle Pad is drawn (its view can be a larger landing area)
    private var circleFrameNow = CGRect.zero
    private var placementsLoadedFor = ""
    private var editor: N3DSControlEditor?

    private var placementsKey: String {
        "n3ds.controls." + (comfortStyle ? "comfort." : vitaStyle ? "vita." : "") + (isPortrait ? "portrait" : N3DSSettings.landscapeLayout)
    }

    private var activePlacementsKey: String {
        gameTouchLayout ? "n3ds.titleControls.\(app.titleId)." + placementsKey : placementsKey
    }

    private var comfortStyle: Bool { N3DSSettings.controlStyle == "comfort" }
    private var vitaStyle: Bool { N3DSSettings.controlStyle == "vita" }

    private func loadPlacementsIfNeeded() {
        let key = activePlacementsKey
        guard placementsLoadedFor != key else { return }
        placementsLoadedFor = key
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: key) ?? defaults.data(forKey: placementsKey), let saved = try? JSONDecoder().decode([String: Placement].self, from: data) {
            placements = saved
        } else {
            placements = [:]
        }
    }

    private func savePlacements() {
        if placements.isEmpty && !gameTouchLayout {
            UserDefaults.standard.removeObject(forKey: activePlacementsKey)
        } else if let data = try? JSONEncoder().encode(placements) {
            UserDefaults.standard.set(data, forKey: activePlacementsKey)
        }
    }

    private func groupViews(_ group: ControlGroup) -> [UIView] {
        switch group {
        case .circle: []
        case .dpad: [dpad]
        case .face: [N3DSKey.a, .b, .x, .y].compactMap { button($0) }
        case .cstick: N3DSSettings.new3DS ? [cstick] : []
        case .left: [N3DSKey.l, .zl].compactMap { button($0) }
        case .right: [N3DSKey.r, .zr].compactMap { button($0) }
        case .system: [N3DSKey.select, .home, .start].compactMap { button($0) }
        }
    }

    private func moved(_ rect: CGRect, around center: CGPoint, by placement: Placement) -> CGRect {
        let bounds = view.bounds
        return CGRect(x: center.x + (rect.minX - center.x) * placement.scale + placement.dx * bounds.width,
                      y: center.y + (rect.minY - center.y) * placement.scale + placement.dy * bounds.height,
                      width: rect.width * placement.scale, height: rect.height * placement.scale)
    }

    /// Kept on screen
    private func shiftInside(_ box: CGRect) -> CGPoint {
        let bounds = view.bounds
        return CGPoint(x: max(bounds.minX - box.minX, 0) + min(bounds.maxX - box.maxX, 0),
                       y: max(bounds.minY - box.minY, 0) + min(bounds.maxY - box.maxY, 0))
    }

    /// The player's moves and sizes over the default layout; returns where the Circle Pad goes
    private func applyPlacements(circleFrame: CGRect) -> CGRect {
        loadPlacementsIfNeeded()
        var circleOut = circleFrame
        for group in ControlGroup.allCases {
            guard let placement = placements[group.rawValue], placement != Placement() else { continue }
            if group == .circle {
                let rect = moved(circleFrame, around: CGPoint(x: circleFrame.midX, y: circleFrame.midY), by: placement)
                let shift = shiftInside(rect)
                circleOut = rect.offsetBy(dx: shift.x, dy: shift.y)
                continue
            }
            let members = groupViews(group)
            let box = members.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            guard !box.isNull else { continue }
            let center = CGPoint(x: box.midX, y: box.midY)
            let frames = members.map { moved($0.frame, around: center, by: placement) }
            let shift = shiftInside(frames.reduce(CGRect.null) { $0.union($1) })
            for (member, frame) in zip(members, frames) { member.frame = frame.offsetBy(dx: shift.x, dy: shift.y) }
        }
        return circleOut
    }

    func groupFrame(_ group: ControlGroup) -> CGRect {
        group == .circle ? circleFrameNow : groupViews(group).map(\.frame).reduce(CGRect.null) { $0.union($1) }
    }

    /// The smallest group under the finger
    func group(at point: CGPoint) -> ControlGroup? {
        ControlGroup.allCases.filter { !groupFrame($0).isNull && groupFrame($0).insetBy(dx: -14, dy: -14).contains(point) }
            .min { groupFrame($0).width * groupFrame($0).height < groupFrame($1).width * groupFrame($1).height }
    }

    func placement(_ group: ControlGroup) -> Placement { placements[group.rawValue] ?? Placement() }

    func setPlacement(_ placement: Placement, for group: ControlGroup) {
        placements[group.rawValue] = placement == Placement() ? nil : placement
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    func resetPlacements() {
        placements = [:]
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    private func beginEditingControls() {
        guard editor == nil else { return }
        if controlsHidden { setControlsHidden(false) }
        releaseTouchControls()
        if running { v3k_n3ds_set_paused(true) }
        menuOpen = true
        overlay.isUserInteractionEnabled = false
        let newEditor = N3DSControlEditor(owner: self)
        newEditor.frame = view.bounds
        newEditor.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(newEditor)
        editor = newEditor
        view.setNeedsLayout()
        view.layoutIfNeeded()
        newEditor.refresh()
    }

    func endEditingControls(save: Bool) {
        guard let editor else { return }
        if save {
            savePlacements()
        } else {
            placementsLoadedFor = ""
        }
        editor.removeFromSuperview()
        self.editor = nil
        overlay.isUserInteractionEnabled = true
        view.setNeedsLayout()
        view.layoutIfNeeded()
        closeMenu()
        if save { showToast(L("Controls saved for this layout")) }
    }

    /// Comfort, PS Vita style or Classic, switched right here (each keeps its own moved controls)
    private func showControlStylePicker() {
        let styles = [("comfort", "Comfort"), ("vita", "PS Vita style"), ("classic", "Classic")]
        let sheet = UIAlertController(title: L("Control layout"), message: nil, preferredStyle: .actionSheet)
        for (value, name) in styles {
            let current = N3DSSettings.controlStyle == value
            sheet.addAction(UIAlertAction(title: (current ? "✓ " : "") + L(name), style: .default) { [weak self] _ in
                guard let self else { return }
                N3DSSettings.controlStyle = value
                placementsLoadedFor = ""
                view.setNeedsLayout()
                view.layoutIfNeeded()
                closeMenu()
                showToast(L(name))
            })
        }
        // how far past a button a tap still presses it, changed right here while playing
        let current = UserDefaults.standard.string(forKey: "n3ds.touchReach") ?? "near"
        for (value, name) in [("exact", "On the button"), ("near", "Near the button"), ("generous", "Generous")] {
            let title = (current == value ? "✓ " : "") + L("Button touch area") + ": " + L(name)
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                UserDefaults.standard.set(value, forKey: "n3ds.touchReach")
                overlay.reach = N3DSSettings.touchReach
                facePad.reach = N3DSSettings.touchReach
                view.setNeedsLayout()
                view.layoutIfNeeded()
                closeMenu()
                showToast(L(name))
            })
        }
        sheet.addAction(UIAlertAction(title: L("Back"), style: .cancel) { [weak self] _ in
            self?.menuOpen = false
            self?.showMenu()
        })
        present(sheet: sheet)
    }

    /// The screen layouts, with the current one ticked
    private func showLayoutPicker() {
        let sheet = UIAlertController(title: L("Screen layout"), message: isPortrait ? L("Upright, the screens are stacked above the controls. These are for holding the phone sideways.") : nil, preferredStyle: .actionSheet)
        for (value, name) in N3DSSettings.landscapeLayouts {
            let current = N3DSSettings.landscapeLayout == value
            sheet.addAction(UIAlertAction(title: (current ? "✓ " : "") + L(name), style: .default) { [weak self] _ in
                guard let self else { return }
                N3DSSettings.landscapeLayout = value
                if !N3DSSettings.hinokiLayouts.contains(value) {
                    v3k_n3ds_set_setting("swap_screen", N3DSSettings.value("swap_screen"))
                }
                lastLayoutSent = ""; lastPortraitSent = ""
                view.setNeedsLayout()
                view.layoutIfNeeded()
                closeMenu()
            })
        }
        sheet.addAction(UIAlertAction(title: L("Back"), style: .cancel) { [weak self] _ in
            self?.menuOpen = false
            self?.showMenu()
        })
        present(sheet: sheet)
    }

    private func layoutFace(center: CGPoint, size face: CGFloat, spacing: CGFloat = 1.05) {
        let offsets: [(N3DSKey, CGFloat, CGFloat)] = [(.x, 0, -1), (.a, 1, 0), (.b, 0, 1), (.y, -1, 0)]
        for (key, dx, dy) in offsets {
            place(key, CGRect(x: center.x + dx * face * spacing - face / 2, y: center.y + dy * face * spacing - face / 2, width: face, height: face))
        }
    }

    private var controllerConnected: Bool { gamepad != nil }

    private func applyControlsVisibility() {
        let hidden = controllerConnected && N3DSSettings.hideControlsWithController
        setControlsHidden(hidden)
        overlay.alpha = CGFloat(N3DSSettings.controlsOpacity)
        // (ZL, ZR and the C-stick: setControlsHidden shows them only on a New 3DS, and keeps them hidden
        // with the rest while a controller is in use)
    }

    /// The controls hidden (the small screen stays: it swaps the screens)
    private func setControlsHidden(_ hidden: Bool) {
        for view in overlay.subviews where view !== miniScreenButton {
            if view === cstick || view === button(.zl) || view === button(.zr) {
                view.isHidden = hidden || !N3DSSettings.new3DS
            } else if view === button(.home) {
                // HOME stays (faintly): the quick menu is always a tap away
                view.isHidden = false
                view.alpha = hidden ? 0.4 : 1
            } else {
                view.isHidden = hidden
            }
        }
        if hidden { releaseTouchControls() }
        controlsHidden = hidden
    }

    private var controlsHidden = false

    private func releaseTouchControls() {
        sentButtons = nil
        sentCircle = nil
        sentCStick = nil
        buttons.forEach { $0.releaseIfHeld() }
        facePad.releaseIfHeld()
        dpad.releaseIfHeld()
        circle.releaseIfHeld()
        cstick.releaseIfHeld()
        touchMask = 0
        dpadMask = 0
        circleStick = .zero
        cStickTouch = .zero
    }

    @objc private func controllersChanged() {
        let had = gamepad != nil
        gamepad = GCController.current?.extendedGamepad ?? GCController.controllers().first { $0.extendedGamepad != nil }?.extendedGamepad
        applyControlsVisibility()
        // The last controller went away (battery, out of range): the game waits in its menu
        if had && gamepad == nil && running && !menuOpen {
            showMenu()
            showToast(L("Controller disconnected: game paused"))
        }
    }

    /// The controller read every frame, looked up when controllers come and go (asking GameController
    /// for its list every frame made a new array 60 times a second, with or without a controller)
    private var gamepad: GCExtendedGamepad?

    // MARK: Input, every frame

    /// read once per game start (a per-frame UserDefaults read costs for nothing)
    private let padByLabel = N3DSSettings.padByLabel
    private lazy var controllerMapping = N3DSControllerMapping.read(app.titleId)
    private lazy var gameTouchLayout = UserDefaults.standard.bool(forKey: N3DSControllerMapping.touchKey(app.titleId))

    private func controllerState() -> (UInt32, CGPoint, CGPoint) {
        guard let pad = gamepad else { return (0, .zero, .zero) }
        var mask: UInt32 = 0
        let inputs: [(GCControllerButtonInput?, N3DSControllerMapping.Input, N3DSKey)] = [
            (pad.buttonA, .a, padByLabel ? .a : .b), (pad.buttonB, .b, padByLabel ? .b : .a),
            (pad.buttonX, .x, padByLabel ? .x : .y), (pad.buttonY, .y, padByLabel ? .y : .x),
            (pad.leftShoulder, .l1, .l), (pad.rightShoulder, .r1, .r),
            (pad.leftTrigger, .l2, .zl), (pad.rightTrigger, .r2, .zr),
            (pad.buttonMenu, .menu, .start), (pad.buttonOptions, .options, .select),
            (pad.dpad.up, .up, .up), (pad.dpad.down, .down, .down),
            (pad.dpad.left, .left, .left), (pad.dpad.right, .right, .right),
        ]
        for (input, source, destination) in inputs where input?.isPressed == true {
            mask |= N3DSControllerMapping.mask(for: source, default: destination, overrides: controllerMapping)
        }
        // the guide button opens Hinoki's menu, not the 3DS HOME menu
        if pad.buttonHome?.isPressed == true, !menuOpen {
            DispatchQueue.main.async { [weak self] in self?.showMenu() }
        }
        controllerShortcuts(pad)
        // clicking the right stick: fast forward on / off
        let rightClick = pad.rightThumbstickButton?.isPressed == true
        if rightClick && !rightStickClickWasDown {
            DispatchQueue.main.async { [weak self] in self?.toggleFastForward() }
        }
        rightStickClickWasDown = rightClick
        // Settings › Controls › Sticks: dead zones and where a full push starts
        let zones = StickZones.current
        let (lx, ly) = StickZones.apply(CGFloat(pad.leftThumbstick.xAxis.value), CGFloat(pad.leftThumbstick.yAxis.value),
                                        dead: zones.leftDead, full: zones.fullPush)
        let (rx, ry) = StickZones.apply(CGFloat(pad.rightThumbstick.xAxis.value), CGFloat(pad.rightThumbstick.yAxis.value),
                                        dead: zones.rightDead, full: zones.fullPush)
        let swapped = controllerMapping["swapSticks"] == "1"
        let circle = CGPoint(x: swapped ? rx : lx, y: (swapped ? ry : ly) * (controllerMapping["invertCircle"] == "1" ? -1 : 1))
        let cStick = CGPoint(x: swapped ? lx : rx, y: (swapped ? ly : ry) * (controllerMapping["invertCStick"] == "1" ? -1 : 1))
        return (mask, circle, cStick)
    }

    /// 1: menu (Select + Start, 1.2 s as on PS Vita), 2: quick save (Select + L, 0.4 s), 3: quick load (Select + R, 1.2 s: a
    /// load throws away the play since the last save, so it takes a deliberate hold). Fires once per hold.
    private func controllerShortcuts(_ pad: GCExtendedGamepad) {
        guard running, !menuOpen, pad.buttonOptions?.isPressed == true else {
            shortcutHeld = nil
            return
        }
        var action: Int?
        if pad.buttonMenu.isPressed {
            action = 1
        } else if quickStateShortcuts, pad.leftShoulder.isPressed != pad.rightShoulder.isPressed {
            action = pad.leftShoulder.isPressed ? 2 : 3
        }
        let now = CACurrentMediaTime()
        if action != shortcutHeld {
            shortcutHeld = action
            shortcutSince = now
        }
        guard let action, now - shortcutSince >= [1.2, 0.4, 1.2][action - 1] else { return }
        shortcutSince = .infinity
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch action {
            case 1:
                self.showMenu()
            case 2:
                if v3k_n3ds_save_state(0) { self.showToast(L("Quick save complete")) } else { self.showToast(L("Save state is busy.")) }
            default:
                if v3k_n3ds_load_state(0) { self.showToast(L("Quick load")) } else { self.showToast(L("Save state is busy.")) }
            }
        }
    }

    private var perfTicks = 0

    /// Play time not yet saved: counted while the game runs on screen (not in the menu), saved every
    /// 30 seconds so a game closed from the app switcher keeps it
    private var unsavedPlayTime: Double = 0
    private var lastTickTime: CFTimeInterval = 0

    private func countPlayTime(_ link: CADisplayLink?) {
        guard let link else { return }
        let now = link.timestamp
        defer { lastTickTime = now }
        guard lastTickTime > 0, running, !menuOpen, !finished else { return }
        // (a gap of more than a few frames is the app away or the phone asleep: not play)
        unsavedPlayTime += min(max(now - lastTickTime, 0), 0.1)
        if unsavedPlayTime >= 30 {
            v3k_n3ds_add_play_time(app.titleId, unsavedPlayTime.rounded(.down))
            unsavedPlayTime -= unsavedPlayTime.rounded(.down)
        }
    }

    @objc private func tick() {
        countPlayTime(displayLink)
        let (padMask, padLeft, padRight) = controllerState()
        let buttons = touchMask | dpadMask | padMask | (holdA ? N3DSKey.a.rawValue : 0)
        if sentButtons != buttons {
            v3k_n3ds_set_buttons(buttons)
            sentButtons = buttons
        }
        let circle = abs(padLeft.x) + abs(padLeft.y) > 0.05 ? padLeft : circleStick
        if sentCircle != circle {
            v3k_n3ds_set_stick(0, Float(circle.x), Float(circle.y))
            sentCircle = circle
        }
        let c = abs(padRight.x) + abs(padRight.y) > 0.05 ? padRight : cStickTouch
        if sentCStick != c {
            v3k_n3ds_set_stick(1, Float(c.x), Float(c.y))
            sentCStick = c
        }

        if inputHUD.active {
            inputHUD.update(buttons: buttons, left: circle, right: c, names: GameInputHUD.n3dsButtons)
        }

        // the counter: four times a second is plenty (formatting it every frame cost for nothing)
        perfTicks &+= 1
        let now = displayLink?.timestamp ?? ProcessInfo.processInfo.systemUptime
        let record = now >= recordHitchAfter
        if record || (!fpsLabel.isHidden && perfTicks % 15 == 0) {
            var fps = 0.0, speed = 0.0
            v3k_n3ds_perf(&fps, &speed)
            if record { adjustResolution(speed: speed, fps: fps) }
            if !fpsLabel.isHidden {
                let scaleText = adaptiveScale.map { " · \($0)×" } ?? ""
                fpsLabel.text = String(format: "%.0f FPS · %.0f%%", fps, speed) + (fastForward ? " · »" : "") + (cooledDown ? " · cooling" : scaleText)
            }
            if record {
                let frame = fps > 0 ? 1000 / fps : 0
                let memory = takeString(v3k_perf_device_json()) ?? "{}"
                hitchHistory.add(String(format: "%.1f FPS · %.1f ms average · %.0f%% speed · %@", fps, frame, speed, memory))
                SessionRecap.shared.sample(fps: fps, outputFPS: 0, peakGapMs: 0)
                if benchmark.isRunning, let data = memory.data(using: .utf8),
                   let stats = try? JSONDecoder().decode([String: UInt64].self, from: data) {
                    benchmark.sample(fps: fps, gap: 0, memory: stats["memoryUsed"] ?? 0)
                }
                recordHitchAfter = now + 1
            }
        }
    }

    private func touch(_ phase: Int32, _ point: CGPoint) {
        guard running else { return }
        if inputHUD.active {
            inputHUD.touch = phase < 2 ? CGPoint(x: min(100, max(0, point.x * 100 / max(1, gameView.bounds.width))),
                                                 y: min(100, max(0, point.y * 100 / max(1, gameView.bounds.height)))) : nil
        }
        let scale = gameView.metalLayer.contentsScale
        v3k_n3ds_touch(phase, Float(point.x * scale), Float(point.y * scale))
    }

    private func startMotion() {
        guard N3DSSettings.motionControls, motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 60
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let data else { return }
            // 3DS axes: x to the left of the d-pad, y out of the screen, z up the d-pad
            let g = data.gravity, a = data.userAcceleration, r = data.rotationRate
            let ax = g.x + a.x, ay = g.y + a.y, az = g.z + a.z
            let degrees = 180 / Double.pi
            let orientation = view.window?.windowScene?.interfaceOrientation ?? .landscapeRight
            let (x, z, rx, rz): (Double, Double, Double, Double)
            switch orientation {
            case .landscapeRight: (x, z, rx, rz) = (ay, ax, r.y, r.x)
            case .landscapeLeft: (x, z, rx, rz) = (-ay, -ax, -r.y, -r.x)
            default: (x, z, rx, rz) = (-ax, ay, -r.x, r.y)
            }
            v3k_n3ds_set_motion(Float(rx * degrees), Float(r.z * degrees), Float(rz * degrees), Float(x), Float(az), Float(z))
        }
    }

    // MARK: Fast forward, screens, heat

    /// Half speed, for hard parts and accessibility (the frame limit at 50%)
    private func toggleSlowMotion() {
        guard running else { return }
        slowMotion.toggle()
        fastForward = false
        speedPercent = slowMotion ? 50 : 100
        v3k_n3ds_set_fast_forward(slowMotion, 50)
        showToast(slowMotion ? L("Slow motion: half speed") : L("Normal speed"))
    }

    /// Game speeds the quick menu offers (percent; 0 is as fast as possible)
    private static let gameSpeeds: [Int32] = [25, 50, 75, 100, 150, 200, 300, 400, 0]

    private static func speedName(_ percent: Int32) -> String {
        percent == 0 ? L("Unlimited") : percent == 100 ? L("Normal (100%)") : "\(percent)%"
    }

    /// The quick menu's game speed: applies at once (the game runs at it when the menu closes)
    private func setSpeed(_ percent: Int32) {
        guard running else { return }
        speedPercent = percent
        fastForward = percent == 0 || percent > 100
        slowMotion = percent != 0 && percent < 100
        v3k_n3ds_set_fast_forward(percent != 100, percent)
    }

    @objc private func toggleFastForward() {
        guard running else { return }
        slowMotion = false
        fastForward.toggle()
        speedPercent = fastForward ? Int32(N3DSSettings.fastForwardSpeed) : 100
        v3k_n3ds_set_fast_forward(fastForward, Int32(N3DSSettings.fastForwardSpeed))
        let speed = N3DSSettings.fastForwardSpeed
        showToast(fastForward ? (speed == 0 ? "Fast forward: as fast as possible" : "Fast forward: \(speed)%") : "Normal speed")
    }

    @objc private func swapScreens() {
        if hinokiLayout {
            bottomScreenBig.toggle()
            UIView.animate(withDuration: 0.2) {
                self.view.setNeedsLayout()
                self.view.layoutIfNeeded()
            }
        } else {
            N3DSSettings.set("swap_screen", N3DSSettings.value("swap_screen") == "1" ? "0" : "1")
            // upright with the player's screen sizes, the rectangles follow the swap
            view.setNeedsLayout()
        }
    }

    private func nextLayout() {
        let order = N3DSSettings.landscapeLayouts.map(\.0)
        let current = N3DSSettings.landscapeLayout
        let next = order[((order.firstIndex(of: current) ?? 0) + 1) % order.count]
        N3DSSettings.landscapeLayout = next
        if next != "hinoki" {
            v3k_n3ds_set_setting("swap_screen", N3DSSettings.value("swap_screen"))
        }
        lastLayoutSent = ""; lastPortraitSent = ""
        view.setNeedsLayout()
        view.layoutIfNeeded()
        showToast(L(N3DSSettings.landscapeLayouts.first { $0.0 == next }?.1 ?? ""))
    }

    // Sample emulated speed once per second, independent of generated frames or HUD visibility.
    private func adjustResolution(speed: Double, fps: Double) {
        guard running, !cooledDown, !menuOpen else { return }
        let ceiling = min(10, max(1, Int(N3DSSettings.effective("resolution_factor")) ?? 2))
        guard UserDefaults.standard.bool(forKey: "n3ds.adaptiveResolution"),
              N3DSSettings.profileDeciding("resolution_factor") == nil else {
            if adaptiveScale != nil {
                adaptiveScale = nil
                v3k_n3ds_apply_setting("resolution_factor", String(ceiling))
            }
            return
        }
        guard !fastForward, !slowMotion, speedPercent == 100, !benchmark.isRunning,
              speed.isFinite, speed > 0, fps > 0 else {
            slowSamples = 0
            stableSamples = 0
            return
        }
        if settleSamples > 0 {
            settleSamples -= 1
            return
        }
        let scale = adaptiveScale ?? ceiling
        slowSamples = speed < 93 && scale > 1 ? slowSamples + 1 : 0
        stableSamples = speed >= 99 && scale < ceiling && ProcessInfo.processInfo.thermalState == .nominal ? stableSamples + 1 : 0
        guard slowSamples >= 4 || stableSamples >= 30 else { return }
        let next = min(ceiling, max(1, scale + (slowSamples >= 4 ? -1 : 1)))
        adaptiveScale = next < ceiling ? next : nil
        v3k_n3ds_apply_setting("resolution_factor", String(next))
        slowSamples = 0
        stableSamples = 0
        settleSamples = 5
    }

    /// Hot phone: 1x resolution until it cools down (Settings › 3DS › Cool down when hot)
    @objc private func thermalChanged() {
        DispatchQueue.main.async { [weak self] in self?.applyThermalState() }
    }

    private func applyThermalState() {
        guard running, N3DSSettings.coolDown else { return }
        let hot = ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical
        // fast forward is the hottest thing a game can do: off once the phone is hot
        if hot && fastForward { toggleFastForward() }
        let chosen = N3DSSettings.effective("resolution_factor")
        if hot && !cooledDown && chosen != "1" {
            cooledDown = true
            slowSamples = 0
            stableSamples = 0
            settleSamples = 6
            // for this session only: the saved setting stays as chosen
            v3k_n3ds_apply_setting("resolution_factor", "1")
            showToast(L("The phone is hot: lower resolution until it cools down"))
        } else if !hot && cooledDown && ProcessInfo.processInfo.thermalState == .nominal {
            cooledDown = false
            let restored = adaptiveScale.map { String($0) } ?? chosen
            v3k_n3ds_apply_setting("resolution_factor", restored)
            showToast("Cooled down: resolution back to \(restored)×")
        }
    }

    // MARK: Session

    /// Where the touch screen is drawn, in the view's points (null in Azahar's own sideways layouts,
    /// where it isn't worked out here)
    private func touchScreenRect(landscape: ScreenPlan?, portrait: ScreenPlan?) -> CGRect {
        if let landscape { return landscape.bottom }
        guard isPortrait else { return .null }
        let origin = gameView.frame.origin
        if let portrait { return portrait.bottom.offsetBy(dx: origin.x, dy: origin.y) }
        // the core's own upright layout: the top screen the full width, the touch screen 0.8 of it
        // below (swapped: the touch screen first, the full width)
        let w = gameView.frame.width
        if N3DSSettings.value("portrait_layout_option") != "0" { return .null }
        if N3DSSettings.value("swap_screen") == "1" {
            return CGRect(x: origin.x, y: origin.y, width: w, height: w * 0.75)
        }
        return CGRect(x: origin.x + w * 0.1, y: origin.y + w * 0.6, width: w * 0.8, height: w * 0.6)
    }

    /// UI preview harness only (.ci/ui-preview): lay the controls out without starting a game
    static var layoutPreview = false

    private var previewScreens: [UIView] = []

    /// UI preview only: outlines where the core would draw the two screens (no game runs there)
    private func showPreviewScreens(landscape: ScreenPlan?, portrait: ScreenPlan?) {
        previewScreens.forEach { $0.removeFromSuperview() }
        previewScreens = []
        var rects: [(CGRect, String)] = []
        if let landscape {
            rects = [(landscape.top, "TOP"), (landscape.bottom, "TOUCH")]
        } else if isPortrait {
            let origin = gameView.frame.origin
            if let portrait {
                rects = [(portrait.top.offsetBy(dx: origin.x, dy: origin.y), "TOP"), (portrait.bottom.offsetBy(dx: origin.x, dy: origin.y), "TOUCH")]
            } else {
                let w = gameView.frame.width
                let top = CGRect(x: origin.x, y: origin.y, width: w, height: w * 0.6)
                rects = [(top, "TOP"), (CGRect(x: origin.x + w * 0.1, y: top.maxY, width: w * 0.8, height: w * 0.6), "TOUCH")]
            }
        }
        for (rect, name) in rects {
            let box = UILabel(frame: rect.insetBy(dx: 1, dy: 1))
            box.text = name
            box.textAlignment = .center
            box.textColor = UIColor(white: 1, alpha: 0.5)
            box.font = .systemFont(ofSize: 12, weight: .bold)
            box.backgroundColor = UIColor(red: 0.2, green: 0.3, blue: 0.5, alpha: 0.35)
            box.layer.borderColor = UIColor(white: 1, alpha: 0.4).cgColor
            box.layer.borderWidth = 1
            view.insertSubview(box, aboveSubview: gameView)
            previewScreens.append(box)
        }
    }

    private func boot() {
        guard !booted, !Self.layoutPreview else { return }
        booted = true
        startedAt = Date()
        SessionRecap.shared.start(titleId: app.titleId, title: app.title, is3DS: true)
        N3DSSettings.currentGame = app.titleId
        N3DSSettings.sendAll()
        // no JIT: the interpreter (slow, but it runs)
        v3k_n3ds_set_setting("use_cpu_jit", jit && N3DSSettings.value("use_cpu_jit") == "1" ? "1" : "0")
        // The shader JIT writes code too: the shader interpreter without JIT
        v3k_n3ds_set_setting("use_shader_jit", jit && N3DSSettings.value("use_shader_jit") == "1" ? "1" : "0")
        lastLayoutSent = ""; lastPortraitSent = ""
        view.setNeedsLayout()
        view.layoutIfNeeded()
        let size = gameView.metalLayer.drawableSize
        lastSize = size
        lastPortrait = isPortrait
        let context = Unmanaged.passRetained(self).toOpaque()
        let ok = v3k_n3ds_boot(app.titleId, Unmanaged.passUnretained(gameView.metalLayer).toOpaque(), Int32(size.width), Int32(size.height),
                               Float(gameView.metalLayer.contentsScale), isPortrait, { context, kind, a, b, text in
            guard let context else { return }
            let message = text.map { String(cString: $0) }
            let controller = Unmanaged<N3DSGameViewController>.fromOpaque(context)
            let owned = kind == 4 // stopped: the last event, releases the controller
            let target = owned ? controller.takeRetainedValue() : controller.takeUnretainedValue()
            DispatchQueue.main.async { target.event(kind, a, b, message) }
        }, context)
        if !ok {
            Unmanaged<N3DSGameViewController>.fromOpaque(context).release()
            finish(message: L("The game could not start."))
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        // 3DS games run at 60: on a 120 Hz iPad (ProMotion) the input poll would wake twice as often
        // and hold the screen at 120 Hz for nothing
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
        // the motion sensors start when the game reads them (event 7): most games never do, and the
        // sensors running at 60 Hz cost battery for nothing
    }

    private func event(_ kind: Int32, _ a: Int32, _ b: Int32, _ text: String?) {
        switch kind {
        case 1:
            let stages = ["Preparing", "Loading shaders", "Loading shaders", "Building shaders", "Starting"]
            let stage = Int(a) < stages.count ? stages[Int(a)] : "Loading"
            loadingLabel.text = b > 0 && b < 100 ? "\(stage)… \(b)%" : "\(stage)…"
        case 2:
            running = true
            // the C-stick and ZL/ZR follow what the session really is (a New 3DS-only game runs as one
            // even in Old 3DS mode)
            N3DSSettings.sessionIsNew3DS = a == 1
            applyControlsVisibility()
            lastLayoutSent = ""; lastPortraitSent = ""
            view.setNeedsLayout()
            if !UserDefaults.standard.bool(forKey: "n3ds.controlsTipShown2") {
                UserDefaults.standard.set(true, forKey: "n3ds.controlsTipShown2")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    self?.showToast(L("Tip: slide your thumb between A B X Y; between two of them presses both. HOME opens the quick menu"))
                }
            }
            UIView.animate(withDuration: 0.25) {
                self.loadingLabel.alpha = 0
                self.loadingSpinner.alpha = 0
            }
            applyThermalState()
            if !jit {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.showToast(L("No JIT: playing in the interpreter, so slower. Turn JIT on for full speed."))
                }
            }
        case 3:
            if let text, !errorShown {
                errorShown = true
                lastError = text
                if running { showToast(text) }
            }
        case 4:
            finish(message: a == 0 ? nil : lastError)
        case 5:
            if let text {
                showToast(L(text))
            } else {
                switch (a, b) {
                case (2, _): showToast(L("Rewound"))
                case (0, 0): showToast(L("Saved to the quick slot"))
                case (0, _): showToast(String(format: L("Saved to slot %d"), b))
                case (_, 0): showToast(L("Loaded the quick slot"))
                default: showToast(String(format: L("Loaded slot %d"), b))
                }
                if N3DSSettings.haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            }
        case 6:
            if let text { showKeyboard(text) }
        case 7:
            // the game switched its accelerometer or gyroscope on (1) or off (0)
            if a == 1 {
                startMotion()
            } else {
                motion.stopDeviceMotionUpdates()
            }
        default:
            break
        }
    }

    private var lastError: String?

    // MARK: Text input (the game's own keyboard: naming a Mii, a save, a message)

    /// What the game asked for (hinoki_azahar.h, AZH_EVENT_KEYBOARD)
    fileprivate struct KeyboardRequest: Decodable {
        let type: String
        let buttons: [String]
        let hint: String
        let text: String
        let error: String
        let max: Int
        /// At most this many digits, -1 when the game doesn't limit them
        let digits: Int
        let multiline: Bool
        let accept: String
        let noAt: Bool
        let noPercent: Bool
        let noBackslash: Bool
    }

    fileprivate var keyboardRequest: KeyboardRequest?
    fileprivate var keyboardAlert: UIAlertController?

    /// The game opened its keyboard: iOS's own keyboard on a text prompt. The game keeps running behind it;
    /// the answer goes back with the button pressed (0 left ... the last one is Ok), and when the game
    /// doesn't take the text (blank, too long...) it comes back here once more with the reason.
    private func showKeyboard(_ json: String) {
        guard let data = json.data(using: .utf8), let request = try? JSONDecoder().decode(KeyboardRequest.self, from: data), !request.buttons.isEmpty else {
            v3k_n3ds_keyboard_result("", 0) // the game must never be left waiting
            return
        }
        keyboardRequest = request
        releaseTouchControls()
        let alert = UIAlertController(title: request.hint.isEmpty ? L("Enter text") : request.hint,
                                      message: request.error.isEmpty ? nil : L(request.error), preferredStyle: .alert)
        alert.addTextField { [weak self] field in
            field.text = request.text
            field.delegate = self
            field.returnKeyType = .done
            field.clearButtonMode = .whileEditing
            field.autocorrectionType = .no
            field.autocapitalizationType = request.type == "numpad" ? .none : .words
            field.smartQuotesType = .no
            field.smartDashesType = .no
            switch request.type {
            case "numpad": field.keyboardType = .numberPad
            case "qwerty", "western": field.keyboardType = .asciiCapable
            default: field.keyboardType = .default
            }
        }
        let last = request.buttons.count - 1
        for (index, title) in request.buttons.enumerated() {
            let cancel = last > 0 && index == 0
            let action = UIAlertAction(title: title, style: cancel ? .cancel : .default) { [weak self] _ in
                self?.finishKeyboard(button: index)
            }
            alert.addAction(action)
            if index == last { alert.preferredAction = action }
        }
        let show = { [weak self] in
            guard let self else { return }
            keyboardAlert = alert
            let presenter = N3DSLauncher.topController() ?? self
            presenter.present(alert, animated: true)
        }
        if let old = keyboardAlert, old.presentingViewController != nil {
            old.dismiss(animated: false, completion: show)
        } else {
            show()
        }
    }

    /// The player pressed a button (or Done on the keyboard): the text and the button go to the game
    fileprivate func finishKeyboard(button: Int, dismissing alert: UIAlertController? = nil) {
        let text = keyboardAlert?.textFields?.first?.text ?? ""
        keyboardAlert = nil
        keyboardRequest = nil
        alert?.dismiss(animated: true)
        v3k_n3ds_keyboard_result(text, Int32(button))
    }

    private func showToast(_ text: String) {
        view.subviews.filter { $0 is PaddedLabel }.forEach { $0.removeFromSuperview() }
        let label = PaddedLabel()
        label.text = text
        label.numberOfLines = 0
        label.textColor = .white
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        label.layer.cornerRadius = 12
        label.clipsToBounds = true
        let width = min(view.bounds.width - 40, 420)
        let size = label.sizeThatFits(CGSize(width: width, height: 200))
        label.frame = CGRect(x: (view.bounds.width - size.width) / 2, y: max(view.safeAreaInsets.top, 8) + 40, width: size.width, height: size.height)
        view.addSubview(label)
        UIView.animate(withDuration: 0.3, delay: 2.6, options: []) { label.alpha = 0 } completion: { _ in label.removeFromSuperview() }
    }

    private var finished = false

    /// The top screen on a TV, the bottom one here (N3DSTV.swift)
    private lazy var tv = N3DSTV { [weak self] onTV in
        self?.showToast(onTV ? L("Top screen on the TV, touch screen on the phone") : L("Both screens back on the phone"))
    }

    private func finish(message: String?) {
        guard !finished else { return }
        finished = true
        tv.stop()
        keyboardAlert?.dismiss(animated: false)
        keyboardAlert = nil
        keyboardRequest = nil
        displayLink?.invalidate()
        displayLink = nil
        motion.stopDeviceMotionUpdates()
        UIApplication.shared.isIdleTimerDisabled = false
        // what was played since the last 30-second save
        v3k_n3ds_session_ended(app.titleId, unsavedPlayTime)
        unsavedPlayTime = 0
        N3DSSettings.currentGame = nil
        let end = onEnd
        let title = app.title
        dismiss(animated: true) {
            end()
            if let message, let presenter = N3DSLauncher.topController() {
                let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: L("OK"), style: .default))
                presenter.present(alert, animated: true)
            }
        }
    }

    private func quit() {
        if running || booted {
            loadingLabel.text = "Closing…"
            loadingLabel.alpha = 1
            v3k_n3ds_stop()
        } else {
            finish(message: nil)
        }
    }

    @objc private func appInactive() {
        if running { v3k_n3ds_set_paused(true) }
        releaseTouchControls()
    }

    @objc private func appActive() {
        if running && !menuOpen { v3k_n3ds_set_paused(false) }
    }

    // MARK: Menu

    private weak var quickMenu: GameQuickMenuView?

    /// HOME (or the controller's Home button): the quick menu over the paused game. Pressed again, it closes.
    @objc private func showMenu() {
        if let quickMenu {
            quickMenu.close()
            return
        }
        guard !menuOpen else { return }
        benchmark.cancel()
        menuOpen = true
        releaseTouchControls()
        if running { v3k_n3ds_set_paused(true) }
        let menu = GameQuickMenuView(items: quickMenuItems(), paused: false, title: app.title, iconPath: app.iconPath, startedAt: startedAt,
                                     detail: L("Paused"), rebuild: { [weak self] in self?.quickMenuItems() ?? [] }, resume: {}, onClose: { [weak self] in self?.closeMenu() })
        quickMenu = menu
        menu.present(in: view)
    }

    /// The quick menu's items, as things are now (the menu asks again after a toggle or a choice)
    private func quickMenuItems() -> [GameQuickMenuView.Item] {
        let quick = saveStates().first { $0.slot == 0 }
        let online = N3DSOnline.shared
        online.refresh()
        var items: [GameQuickMenuView.Item] = []
        if running {
            items += [
                .init(symbol: "square.and.arrow.down.fill", title: L("Quick save"), section: .game) { [weak self] in
                    if !v3k_n3ds_save_state(0) { self?.showToast(L("Save state is busy.")) }
                },
                .init(symbol: "clock.arrow.circlepath", title: L("Quick load"), enabled: quick?.ok == true, section: .game) { [weak self] in
                    if !v3k_n3ds_load_state(0) { self?.showToast(L("Save state is busy.")) }
                },
                .init(symbol: "tray.and.arrow.down.fill", title: L("Save state…"), section: .game) { [weak self] in
                    self?.pauseForSheet()
                    self?.showStates(saving: true)
                },
                .init(symbol: "tray.and.arrow.up.fill", title: L("Load state…"), section: .game) { [weak self] in
                    self?.pauseForSheet()
                    self?.showStates(saving: false)
                },
                .init(symbol: "gobackward", title: L("Rewind…"), section: .game) { [weak self] in
                    self?.pauseForSheet()
                    self?.showRewind()
                },
                .init(symbol: "gamecontroller", title: L("Input overlay"), active: inputHUD.active, section: .tools, value: inputHUD.active ? L("On") : L("Off")) { [weak self] in
                    guard let self else { return }
                    inputHUD.active.toggle()
                    UserDefaults.standard.set(inputHUD.active, forKey: "n3ds.showInputs")
                    inputHUD.place(in: view)
                },
                .init(symbol: "timer", title: L("Benchmark scene"), section: .performance) { [weak self] in
                    guard let self else { return }
                    benchmark.start(titleId: app.titleId, is3DS: true, profile: GamePerformanceProfile.current(for: app)) { [weak self] in
                        self?.showToast(L("Benchmark saved in game settings"))
                    }
                    showToast(L("Benchmarking the next 10 seconds"))
                },
                .init(symbol: "waveform.path", title: L("Hitch report"), section: .performance) { [weak self] in
                    guard let self else { return }
                    pauseForSheet()
                    let settings = N3DSSettings.perGameKeys.sorted().map { "\($0)=\(N3DSSettings.effective($0))" }.joined(separator: ", ")
                    present(hitchHistory.controller(title: app.title, id: app.titleId, settings: settings) { [weak self] in
                        self?.closeMenu()
                    }, animated: true)
                },
                .init(symbol: speedPercent != 0 && speedPercent < 100 ? "tortoise.fill" : "hare.fill", title: L("Game speed"),
                      active: speedPercent != 100, section: .performance, value: Self.speedName(speedPercent),
                      choices: Self.gameSpeeds.map(Self.speedName), selectedChoice: Self.gameSpeeds.firstIndex(of: speedPercent) ?? -1,
                      choose: { [weak self] index in self?.setSpeed(Self.gameSpeeds[index]) }) {},
            ]
            items += performanceItems()
        }
        items += [
            .init(symbol: "a.circle.fill", title: L("Hold A"), active: holdA, section: .controls, value: holdA ? L("On") : L("Off"), keepsOpen: true) { [weak self] in
                guard let self else { return }
                holdA.toggle()
                showToast(holdA ? L("A is held down: tap Hold A in this menu again to let go") : L("A let go"))
            },
            .init(symbol: "arrow.up.arrow.down", title: L("Swap screens"), section: .controls) { [weak self] in self?.swapScreens() },
            .init(symbol: "film.stack", title: L("Save clip"), section: .tools) { [weak self] in
                self?.closeMenu()
                InstantReplay.shared.saveClip { self?.showToast($0) }
            },
            .init(symbol: "globe", title: L("Online play"), active: online.inRoom, section: .tools,
                  value: online.inRoom ? String(format: L("%d in the room"), online.members.count) : nil) { [weak self] in
                guard let self else { return }
                pauseForSheet()
                present(N3DSOnline.controller { [weak self] in self?.closeMenu() }, animated: true)
            },
            .init(symbol: "captions.bubble.fill", title: L("Live translation"), active: LiveTranslator.shared.running, section: .tools) { [weak self] in
                guard let self else { return }
                self.closeMenu()
                LiveTranslator.shared.toggle(in: self.view, is3DS: true) { self.showToast($0) }
            },
            .init(symbol: "character.bubble.fill", title: L("Translate screen"), section: .tools) { [weak self] in
                self?.closeMenu()
                ScreenTranslator.start3DS(pause: { v3k_n3ds_set_paused(true) }, resume: { v3k_n3ds_set_paused(false) }) {
                    self?.showToast($0)
                }
            },
            .init(symbol: "rectangle.split.2x1", title: L("Screen layout"), section: .controls) { [weak self] in
                self?.pauseForSheet()
                self?.showLayoutPicker()
            },
            .init(symbol: "slider.horizontal.below.square.and.square.filled", title: L("Edit layout"), section: .controls) { [weak self] in
                self?.beginEditingControls()
            },
            .init(symbol: "arrow.up.left.and.arrow.down.right", title: L("Screen size"), section: .controls) { [weak self] in
                self?.showScreenSizePanel()
            },
            .init(symbol: "gamecontroller", title: L("Control layout"), section: .controls) { [weak self] in
                self?.pauseForSheet()
                self?.showControlStylePicker()
            },
            .init(symbol: "gamecontroller", title: L("Controller mapping"), section: .controls) { [weak self] in
                self?.showControllerMapping()
            },
            .init(symbol: "dot.circle.and.hand.point.up.left.fill", title: L("Stick dead zones"), section: .controls) { [weak self] in
                guard let self else { return }
                pauseForSheet()
                present(StickDeadZoneView.sheet { [weak self] in self?.closeMenu() }, animated: true)
            },
            .init(symbol: controlsHidden ? "gamecontroller.fill" : "eye.slash.fill",
                  title: controlsHidden ? L("Show controls") : L("Hide controls"), active: controlsHidden, section: .controls, keepsOpen: true) { [weak self] in
                guard let self else { return }
                setControlsHidden(!controlsHidden)
            },
            .init(symbol: "house.fill", title: L("3DS HOME"), section: .game) { [weak self] in
                guard let self else { return }
                touchMask |= N3DSKey.home.rawValue
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.touchMask &= ~N3DSKey.home.rawValue }
            },
            .init(symbol: "xmark.circle.fill", title: L("Quit game"), destructive: true, section: .game) { [weak self] in self?.quit() },
        ]
        return items
    }

    /// Muted from the quick menu for this session (the volume setting stays as it is)
    private var muted = false

    /// The quick menu's picture and sound settings, applied to the running game at once, the same ones as
    /// in Settings › Nintendo 3DS (frame generation and MetalFX need the Metal renderer the game started with)
    private func performanceItems() -> [GameQuickMenuView.Item] {
        let metal = N3DSSettings.effective("graphics_api") == "3"
        let metalOnly = L("Metal renderer only")
        let frameGen = Int(N3DSSettings.value("frame_generation")) ?? 0
        let frameGenNames = [L("Off"), L("Games below 40 FPS"),
                             UIScreen.main.maximumFramesPerSecond >= 100 ? L("Every game") : L("Every game below 60 FPS")]
        let canFrameGen = metal && N3DSFeatures.frameGeneration
        let metalFX = N3DSSettings.value("metalfx_upscale") == "1"
        let resolution = Int(N3DSSettings.effective("resolution_factor")) ?? 2
        let resolutions = Array(1...10)
        let filter = Int(N3DSSettings.effective("texture_filter")) ?? 0
        let filters = ["None", "Anime4K", "Bicubic", "ScaleForce", "xBRZ", "MMPX"].map { L($0) }
        let showsPerf = !fpsLabel.isHidden
        // Set by the game's performance profile (or Travel mode): a choice here would be shown, then undone
        // at the next start, so the item says what decides it instead
        let byProfile = { (key: String) in N3DSSettings.profileDeciding(key).map { L($0.capitalized) } }
        let resolutionProfile = byProfile("resolution_factor")
        let filterProfile = byProfile("texture_filter")
        return [
            .init(symbol: "gauge.with.dots.needle.67percent", title: L("Performance"), active: showsPerf, section: .performance,
                  value: showsPerf ? L("On") : L("Off"), keepsOpen: true) { [weak self] in
                guard let self else { return }
                fpsLabel.isHidden.toggle()
                UserDefaults.standard.set(!fpsLabel.isHidden, forKey: "v3k.hud.enabled")
            },
            .init(symbol: "square.stack.3d.forward.dottedline.fill", title: L("Frame generation"), active: canFrameGen && frameGen != 0,
                  enabled: canFrameGen, section: .performance,
                  value: canFrameGen ? frameGenNames[min(max(frameGen, 0), 2)] : (metal ? L("Needs iOS 26") : metalOnly),
                  choices: canFrameGen ? frameGenNames : [], selectedChoice: frameGen,
                  choose: { index in N3DSSettings.set("frame_generation", String(index)) }) {},
            .init(symbol: "sparkles.rectangle.stack.fill", title: L("MetalFX upscaling"), active: metal && metalFX, enabled: metal,
                  section: .performance, value: metal ? (metalFX ? L("On") : L("Off")) : metalOnly, keepsOpen: true) {
                N3DSSettings.set("metalfx_upscale", metalFX ? "0" : "1")
            },
            .init(symbol: "square.resize.up", title: L("Internal resolution"), active: resolution != 2, enabled: resolutionProfile == nil,
                  section: .performance, value: resolutionProfile.map { "\(resolution)× · \($0)" } ?? "\(resolution)×",
                  choices: resolutionProfile == nil ? resolutions.map(N3DSResolution.label) : [],
                  selectedChoice: resolutions.firstIndex(of: resolution) ?? -1,
                  choose: { [weak self] index in self?.setForThisGame("resolution_factor", String(resolutions[index])) }) {},
            .init(symbol: "camera.filters", title: L("Texture filter"), active: filter != 0, enabled: filterProfile == nil,
                  section: .performance,
                  value: filters[min(max(filter, 0), filters.count - 1)] + (filterProfile.map { " · \($0)" } ?? ""),
                  choices: filterProfile == nil ? filters : [], selectedChoice: filter,
                  choose: { [weak self] index in self?.setForThisGame("texture_filter", String(index)) }) {},
            .init(symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill", title: muted ? L("Unmute") : L("Mute"), active: muted,
                  section: .tools, value: muted ? L("Muted") : nil, keepsOpen: true) { [weak self] in
                guard let self else { return }
                muted.toggle()
                v3k_n3ds_apply_setting("volume", muted ? "0" : N3DSSettings.value("volume"))
            },
        ]
    }

    /// A setting picked in the quick menu for the game being played: kept as this game's own (Game
    /// settings on its page) and applied to the running game at once
    private func setForThisGame(_ key: String, _ value: String) {
        v3k_n3ds_set_game_setting(app.titleId, key, value)
        N3DSSettings.currentGame = app.titleId // reloads the game's own settings
        if key == "resolution_factor" {
            adaptiveScale = nil
            slowSamples = 0
            stableSamples = 0
            settleSamples = 6
            if cooledDown { return }
        }
        v3k_n3ds_apply_setting(key, value)
    }

    /// Screen size over the running game: each slider move lays the screens out again at once
    private func showScreenSizePanel() {
        view.subviews.filter { $0 is N3DSScreenSizePanel }.forEach { $0.removeFromSuperview() }
        releaseTouchControls()
        let panel = N3DSScreenSizePanel(portrait: isPortrait, changed: { [weak self] in
            guard let self else { return }
            lastLayoutSent = ""; lastPortraitSent = ""
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }, closed: {})
        panel.frame = view.bounds
        panel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(panel)
    }

    /// A tile that opens a list (save states, screen layouts): the game stays paused under it
    private struct RewindPoint: Decodable {
        let seconds: Int
    }

    /// Rewind: the moments kept, newest first; picking one goes back to it
    private func showRewind() {
        guard N3DSSettings.value("rewind_interval") != "0" else {
            showToast(L("Turn on Rewind in Settings › Nintendo 3DS"))
            closeMenu()
            return
        }
        let points = (takeString(v3k_n3ds_rewind_points_json())?.data(using: .utf8))
            .flatMap { try? JSONDecoder().decode([RewindPoint].self, from: $0) } ?? []
        guard !points.isEmpty else {
            showToast(L("Nothing to rewind to yet: Hinoki keeps a moment every few seconds while you play"))
            closeMenu()
            return
        }
        let sheet = UIAlertController(title: L("Rewind"), message: L("Go back to a moment a little earlier. What happened after it is lost."), preferredStyle: .actionSheet)
        for (index, point) in points.enumerated() {
            let title = point.seconds < 60
                ? String(format: L("%d seconds ago"), max(point.seconds, 1))
                : String(format: L("%d min %d s ago"), point.seconds / 60, point.seconds % 60)
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                if !v3k_n3ds_rewind(Int32(index)) { self?.showToast(L("Save state is busy.")) }
                self?.closeMenu()
            })
        }
        sheet.addAction(UIAlertAction(title: L("Cancel"), style: .cancel) { [weak self] _ in self?.closeMenu() })
        present(sheet: sheet)
    }

    private func showControllerMapping() {
        pauseForSheet()
        let mappingView = NavigationView {
            N3DSControllerMappingView(titleId: app.titleId) { [weak self] in
                self?.dismiss(animated: true) { [weak self] in
                    guard let self else { return }
                    self.controllerMapping = N3DSControllerMapping.read(self.app.titleId)
                    self.gameTouchLayout = UserDefaults.standard.bool(forKey: N3DSControllerMapping.touchKey(self.app.titleId))
                    self.placementsLoadedFor = ""
                    self.view.setNeedsLayout()
                    self.closeMenu()
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        let host = UIHostingController(rootView: mappingView)
        host.modalPresentationStyle = .formSheet
        host.isModalInPresentation = true
        present(host, animated: true)
    }

    private func pauseForSheet() {
        menuOpen = true
        if running { v3k_n3ds_set_paused(true) }
    }

    private func present(sheet: UIAlertController) {
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        present(sheet, animated: true)
    }

    private struct SaveStateInfo: Decodable {
        let slot: Int
        let time: Double
        let ok: Bool
    }

    private func saveStates() -> [SaveStateInfo] {
        guard let json = takeString(v3k_n3ds_save_states_json()), let data = json.data(using: .utf8),
              let states = try? JSONDecoder().decode([SaveStateInfo].self, from: data) else { return [] }
        return states
    }

    /// Slots 1...8 with when each was saved
    private func showStates(saving: Bool) {
        let states = saveStates()
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let sheet = UIAlertController(title: saving ? L("Save state") : L("Load state"),
                                      message: saving ? "Saving over a slot replaces it." : "Unsaved progress since then is lost.", preferredStyle: .actionSheet)
        for slot in 1...8 {
            let state = states.first { $0.slot == slot }
            var title = "Slot \(slot): "
            if let state {
                title += formatter.string(from: Date(timeIntervalSince1970: state.time))
                if !state.ok { title += " (older version)" }
            } else {
                title += "empty"
            }
            let action = UIAlertAction(title: title, style: .default) { [weak self] _ in
                let queued = saving ? v3k_n3ds_save_state(Int32(slot)) : v3k_n3ds_load_state(Int32(slot))
                self?.closeMenu()
                if !queued { self?.showToast(L("Save state is busy.")) }
            }
            action.isEnabled = saving || (state?.ok ?? false)
            sheet.addAction(action)
        }
        sheet.addAction(UIAlertAction(title: L("Back"), style: .cancel) { [weak self] _ in
            self?.menuOpen = false
            self?.showMenu()
        })
        present(sheet: sheet)
    }

    private func closeMenu() {
        menuOpen = false
        if running { v3k_n3ds_set_paused(false) }
    }
}

/// A label with room around its text (toasts)
final class PaddedLabel: UILabel {
    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.insetBy(dx: 12, dy: 8))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let inner = super.sizeThatFits(CGSize(width: size.width - 24, height: size.height - 16))
        return CGSize(width: inner.width + 24, height: inner.height + 16)
    }
}

/// Edit controls: every group outlined; drag one to move it, pinch to resize it. Done keeps the
/// changes for this screen layout (and orientation), Reset puts everything back.
final class N3DSControlEditor: UIView, UIGestureRecognizerDelegate {
    private weak var owner: N3DSGameViewController?
    private var outlines: [N3DSGameViewController.ControlGroup: CAShapeLayer] = [:]
    private let bar = UIStackView()
    private var dragging: N3DSGameViewController.ControlGroup?
    private var dragStart = N3DSGameViewController.Placement()
    private var pinching: N3DSGameViewController.ControlGroup?
    private var pinchStart: CGFloat = 1
    private var last: N3DSGameViewController.ControlGroup?
    private let grid = LayoutGrid.makeLayer()

    init(owner: N3DSGameViewController) {
        self.owner = owner
        super.init(frame: .zero)
        backgroundColor = UIColor.black.withAlphaComponent(0.3)
        layer.addSublayer(grid)
        for group in N3DSGameViewController.ControlGroup.allCases {
            let outline = CAShapeLayer()
            outline.fillColor = UIColor.white.withAlphaComponent(0.08).cgColor
            outline.strokeColor = UIColor.white.withAlphaComponent(0.85).cgColor
            outline.lineDashPattern = [6, 4]
            outline.lineWidth = 1.5
            layer.addSublayer(outline)
            outlines[group] = outline
        }
        let hint = UILabel()
        hint.text = "Drag to move · pinch to resize"
        hint.font = .systemFont(ofSize: 13, weight: .medium)
        hint.textColor = .white
        let gridButton = LayoutGrid.makeButton { [weak self] in self?.refresh() }
        [hint, gridButton, button("Reset", #selector(reset), filled: false), button("Cancel", #selector(cancel), filled: false),
         button("Done", #selector(done), filled: true)].forEach { bar.addArrangedSubview($0) }
        bar.axis = .horizontal
        bar.spacing = 10
        bar.alignment = .center
        bar.isLayoutMarginsRelativeArrangement = true
        bar.layoutMargins = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 6)
        bar.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        bar.layer.cornerRadius = 20
        addSubview(bar)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pan.delegate = self
        pinch.delegate = self
        addGestureRecognizer(pan)
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    private func button(_ title: String, _ action: Selector, filled: Bool) -> UIButton {
        var config = filled ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        config.title = title
        config.cornerStyle = .capsule
        config.buttonSize = .small
        if filled { config.baseBackgroundColor = Theme.accentUIColor }
        let button = UIButton(configuration: config)
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // (upright there's no room for the hint)
        bar.arrangedSubviews.first?.isHidden = bounds.height > bounds.width
        let size = bar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        bar.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - 20, width: size.width, height: max(size.height, 40))
        grid.frame = bounds
        refresh()
    }

    func refresh() {
        guard let owner else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grid.path = LayoutGrid.path(in: bounds)
        for (group, outline) in outlines {
            let box = owner.groupFrame(group)
            outline.path = box.isNull ? nil : UIBezierPath(roundedRect: box.insetBy(dx: -6, dy: -6), cornerRadius: 12).cgPath
            outline.strokeColor = (group == dragging || group == pinching ? Theme.accentUIColor : UIColor.white.withAlphaComponent(0.85)).cgColor
        }
        CATransaction.commit()
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        guard let owner else { return }
        switch recognizer.state {
        case .began:
            dragging = owner.group(at: recognizer.location(in: self))
            last = dragging ?? last
            if let dragging { dragStart = owner.placement(dragging) }
        case .changed:
            guard let dragging, pinching == nil else { return }
            let move = recognizer.translation(in: self)
            var placement = dragStart
            placement.dx += move.x / max(bounds.width, 1)
            placement.dy += move.y / max(bounds.height, 1)
            owner.setPlacement(placement, for: dragging)
            snapToGrid(dragging)
        default:
            dragging = nil
        }
        refresh()
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        guard let owner else { return }
        switch recognizer.state {
        case .began:
            pinching = owner.group(at: recognizer.location(in: self)) ?? last
            if let pinching { pinchStart = owner.placement(pinching).scale }
        case .changed:
            guard let pinching else { return }
            var placement = owner.placement(pinching)
            placement.scale = min(max(pinchStart * recognizer.scale, 0.6), 1.8)
            owner.setPlacement(placement, for: pinching)
            // with the grid on: whole grid steps wide, the corner on the grid
            if LayoutGrid.size > 0 {
                placement.scale = min(max(LayoutGrid.snappedScale(width: owner.groupFrame(pinching).width, scale: placement.scale), 0.6), 1.8)
                owner.setPlacement(placement, for: pinching)
                snapToGrid(pinching)
            }
        default:
            pinching = nil
        }
        refresh()
    }

    /// With the grid on: the group's corner onto the grid
    private func snapToGrid(_ group: N3DSGameViewController.ControlGroup) {
        guard let owner, LayoutGrid.size > 0 else { return }
        let offset = LayoutGrid.snapOffset(for: owner.groupFrame(group), in: bounds)
        guard offset != .zero else { return }
        var placement = owner.placement(group)
        placement.dx += offset.x / max(bounds.width, 1)
        placement.dy += offset.y / max(bounds.height, 1)
        owner.setPlacement(placement, for: group)
    }

    @objc private func reset() {
        owner?.resetPlacements()
        refresh()
    }

    @objc private func cancel() { owner?.endEditingControls(save: false) }
    @objc private func done() { owner?.endEditingControls(save: true) }
}

/// The game's keyboard prompt: the game's own limits, applied while typing
extension N3DSGameViewController: UITextFieldDelegate {
    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        guard let request = keyboardRequest else { return true }
        let proposed = ((textField.text ?? "") as NSString).replacingCharacters(in: range, with: string)
        if request.noAt && string.contains("@") { return false }
        if request.noPercent && string.contains("%") { return false }
        if request.noBackslash && string.contains("\\") { return false }
        // the 3DS counts UTF-16 units, like NSString
        if request.max > 0 && (proposed as NSString).length > request.max { return false }
        if request.digits >= 0 && proposed.filter({ $0.isASCII && $0.isWholeNumber }).count > request.digits { return false }
        return true
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        guard let alert = keyboardAlert, let request = keyboardRequest else { return true }
        finishKeyboard(button: request.buttons.count - 1, dismissing: alert)
        return false
    }
}
