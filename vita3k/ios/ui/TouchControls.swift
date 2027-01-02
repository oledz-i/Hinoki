// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

// On-screen PS Vita controls, drawn over the game window. Each control feeds the SDL virtual gamepad
// in controls/virtual_pad.cpp, which Vita3K sees like a physical controller. Touches that miss every
// control fall through to the game, so the Vita touchscreen keeps working.

import GameController
import SwiftUI
import UIKit

// SDL_GamepadButton / SDL_GamepadAxis values
private enum Pad {
    static let cross: Int32 = 0, circle: Int32 = 1, square: Int32 = 2, triangle: Int32 = 3
    static let select: Int32 = 4, start: Int32 = 6
    static let l3: Int32 = 7, r3: Int32 = 8
    static let l: Int32 = 9, r: Int32 = 10
    static let up: Int32 = 11, down: Int32 = 12, left: Int32 = 13, right: Int32 = 14
    static let leftX: Int32 = 0, leftY: Int32 = 1, rightX: Int32 = 2, rightY: Int32 = 3
}

private func color(_ hex: UInt32) -> UIColor {
    UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// Looks of the on-screen controller (Settings > Touch controls > Theme). Only the looks change:
/// a face button always sends the Vita button in its position.
enum ControllerTheme: String, CaseIterable, Identifiable {
    case classic, playstation, xbox, nintendo, neon, minimal

    var id: String { rawValue }

    var name: String {
        switch self {
        case .classic: "Classic"
        case .playstation: "PlayStation colours"
        case .xbox: "Xbox style (A B X Y)"
        case .nintendo: "Nintendo style (A B X Y)"
        case .neon: "Neon"
        case .minimal: "Minimal"
        }
    }

    /// Label and colour of the face button at the top, right, bottom and left
    func face(_ position: Int) -> (String, UIColor) {
        switch self {
        case .classic, .minimal: return [("△", .white), ("○", .white), ("✕", .white), ("□", .white)][position]
        case .playstation: return [("△", color(0x2FD5A0)), ("○", color(0xFF5A5F)), ("✕", color(0x6FA8FF)), ("□", color(0xF48FD0))][position]
        case .xbox: return [("Y", color(0xF7C51E)), ("B", color(0xE2382F)), ("A", color(0x5BB531)), ("X", color(0x2C82E0))][position]
        case .nintendo: return [("X", color(0x3D5BD9)), ("A", color(0xE0303A)), ("B", color(0xF2C230)), ("Y", color(0x3BAA55))][position]
        case .neon: return [("△", color(0x39FFB0)), ("○", color(0xFF3FA4)), ("✕", color(0x3FD8FF)), ("□", color(0xC77DFF))][position]
        }
    }

    /// Colour of the d-pad, shoulders, sticks and small buttons
    var tint: UIColor {
        switch self {
        case .neon: color(0x3FD8FF)
        default: .white
        }
    }

    var filled: Bool { self != .minimal }
    var coloredFill: Bool { self == .playstation || self == .xbox || self == .nintendo }

    static var current: ControllerTheme {
        ControllerTheme(rawValue: UserDefaults.standard.string(forKey: "v3k.controllerTheme") ?? "") ?? .classic
    }
}

/// Touch buttons send whichever physical button the user mapped to their Vita button (Settings >
/// Controller mapping), so an on-screen ✕ is always Vita ✕
enum TouchMapping {
    static var physical: [Int32] = Array(0..<15)

    static func load() {
        if let pointer = v3k_controller_binds_json() {
            let json = String(cString: pointer)
            v3k_free_string(pointer)
            if let data = json.data(using: .utf8), let binds = try? JSONDecoder().decode([Int32].self, from: data), binds.count >= 15 {
                physical = binds
            }
        }
    }

    static func button(for slot: Int32) -> Int32 {
        slot >= 0 && Int(slot) < physical.count ? physical[Int(slot)] : slot
    }
}

/// The colour mixed towards black, for button fills that stay readable on bright backgrounds
func darkened(_ color: UIColor, by brightness: CGFloat) -> UIColor {
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    return UIColor(red: red * brightness, green: green * brightness, blue: blue * brightness, alpha: alpha)
}

final class PadButtonView: UIView {
    let button: Int32
    /// Set for L2 / R2 (PS TV mode): the trigger axis this button pushes all the way
    var axis: Int32?
    private let label = UILabel()
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    private var baseFill = UIColor.black.withAlphaComponent(0.62)
    private var pressedFill = UIColor.white.withAlphaComponent(0.45)
    private let haptics = UserDefaults.standard.object(forKey: "v3k.touchHaptics") as? Bool ?? true

    init(button: Int32, title: String, fontSize: CGFloat = 18, tint: UIColor = .white) {
        self.button = button
        super.init(frame: .zero)
        label.text = title
        label.font = .systemFont(ofSize: fontSize, weight: .bold)
        label.textAlignment = .center
        // A soft dark halo keeps the symbol readable over bright scenes
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 0.7
        label.layer.shadowRadius = 2
        label.layer.shadowOffset = .zero
        addSubview(label)
        style(color: tint, theme: ControllerTheme.current, faceButton: false)
        layer.borderWidth = 1.5
    }

    /// Applies a controller theme: face buttons get their own colour, the rest the theme tint
    func style(title: String? = nil, color: UIColor, theme: ControllerTheme, faceButton: Bool) {
        if let title { label.text = title }
        label.textColor = color
        // Dark fills on every theme: the controls stay visible over bright scenes (skies, menus)
        if theme.coloredFill && faceButton {
            baseFill = darkened(color, by: 0.22).withAlphaComponent(0.7)
            pressedFill = color.withAlphaComponent(0.7)
        } else {
            baseFill = UIColor.black.withAlphaComponent(theme.filled ? 0.62 : 0.45)
            pressedFill = color.withAlphaComponent(0.5)
        }
        backgroundColor = baseFill
        layer.borderColor = color.withAlphaComponent(theme == .neon ? 0.9 : 0.55).cgColor
        if theme == .neon {
            layer.shadowColor = color.cgColor
            layer.shadowRadius = 6
            layer.shadowOpacity = 0.8
            layer.shadowOffset = .zero
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    /// A button of Hinoki's own (HOME): tapped, not a Vita button held
    var onTap: (() -> Void)?

    /// The D-pad this arrow belongs to: one thumb then rolls from arrow to arrow
    weak var roll: DPadRoll?
    private var rolling = false

    fileprivate func setPressed(_ pressed: Bool) {
        if onTap != nil {
            backgroundColor = pressed ? pressedFill : baseFill
            if pressed && haptics { feedback.impactOccurred() }
            return
        }
        if let axis {
            PadPress.trigger(axis, pressed)
        } else {
            PadPress.button(TouchMapping.button(for: button), pressed)
        }
        backgroundColor = pressed ? pressedFill : baseFill
        if pressed && haptics { feedback.impactOccurred() }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let roll, let touch = touches.first, roll.begin(touch, on: self) {
            rolling = true
            return
        }
        setPressed(true)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if rolling, let touch = touches.first { roll?.move(touch) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if rolling {
            rolling = false
            roll?.end()
            return
        }
        setPressed(false)
        if let onTap, let touch = touches.first, bounds.insetBy(dx: -20, dy: -20).contains(touch.location(in: self)) { onTap() }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if rolling {
            rolling = false
            roll?.end()
            return
        }
        setPressed(false)
    }
}

/// The four arrows as one D-pad: a thumb between two of them holds both, and rolls from one to the next
/// without lifting (each arrow was a button of its own: no diagonal without a second finger). Only while
/// they stand as a cross; arrows moved apart one by one stay single buttons.
@MainActor
final class DPadRoll {
    /// In StickShape.Direction's order
    private let arrows: [PadButtonView]
    private var held: Set<StickShape.Direction> = []
    private var tracking = false

    init(up: PadButtonView, down: PadButtonView, left: PadButtonView, right: PadButtonView) {
        arrows = [up, down, left, right]
        for arrow in arrows { arrow.roll = self }
    }

    private var centre: CGPoint {
        CGPoint(x: arrows.map(\.center.x).reduce(0, +) / 4, y: arrows.map(\.center.y).reduce(0, +) / 4)
    }

    private var isCross: Bool {
        guard arrows.allSatisfy({ !$0.isHidden && $0.alpha > 0.01 && $0.bounds.width > 0 }) else { return false }
        let centre = centre, size = arrows[0].frame.width
        for (arrow, way) in zip(arrows, [CGPoint(x: 0, y: -1), CGPoint(x: 0, y: 1), CGPoint(x: -1, y: 0), CGPoint(x: 1, y: 0)]) {
            let dx = arrow.center.x - centre.x, dy = arrow.center.y - centre.y
            let along = dx * way.x + dy * way.y, across = abs(dx * way.y) + abs(dy * way.x)
            guard along > size * 0.4, along < size * 1.8, across < size * 0.3 else { return false }
        }
        return true
    }

    /// The arrow nearest to a touch that landed in a corner between two of them
    func arrow(betweenAt point: CGPoint) -> UIView? {
        guard isCross else { return nil }
        let centre = centre, dx = point.x - centre.x, dy = point.y - centre.y
        let reach = hypot(arrows[0].center.x - centre.x, arrows[0].center.y - centre.y) + arrows[0].frame.width / 2
        guard hypot(dx, dy) <= reach, StickShape.directions(dx: dx, dy: dy).count == 2 else { return nil }
        return arrows.min { hypot($0.center.x - point.x, $0.center.y - point.y) < hypot($1.center.x - point.x, $1.center.y - point.y) }
    }

    func begin(_ touch: UITouch, on arrow: PadButtonView) -> Bool {
        guard !tracking, isCross else { return false }
        tracking = true
        move(touch)
        // (right at the centre no direction is meant yet but the arrow's own)
        if held.isEmpty, let index = arrows.firstIndex(of: arrow), let way = StickShape.Direction(rawValue: index) { hold([way]) }
        return true
    }

    func move(_ touch: UITouch) {
        guard tracking, let area = arrows[0].superview else { return }
        let point = touch.location(in: area), centre = centre
        let dx = point.x - centre.x, dy = point.y - centre.y
        // crossing the middle keeps what is held: no gap on the way from left to right
        guard hypot(dx, dy) > arrows[0].frame.width * 0.25 else { return }
        hold(StickShape.directions(dx: dx, dy: dy))
    }

    func end() {
        tracking = false
        hold([])
    }

    private func hold(_ ways: Set<StickShape.Direction>) {
        for way in held.subtracting(ways) { arrows[way.rawValue].setPressed(false) }
        for way in ways.subtracting(held) { arrows[way.rawValue].setPressed(true) }
        held = ways
    }
}

final class StickView: UIView {
    private let xAxis: Int32
    private let yAxis: Int32
    private let base = UIView()
    private let knob = UIView()
    private var tracking = false
    /// Floating and screen-half sticks: the view is the area a thumb can land in, and the stick is
    /// drawn where it lands (fixed: the view is the stick)
    private(set) var style = StickStyle.fixed
    /// Size of the drawn stick (floating, screen halves)
    private var stickSize: CGFloat = 0
    /// Where the stick rests, in this view (floating)
    private var restCenter = CGPoint.zero
    private var origin: CGPoint?
    /// Advanced touch › mouse-style turning: the push follows the finger's speed and drops back the
    /// moment it stops (nil: a normal stick)
    private lazy var mouse: MouseLookStick? = {
        guard TouchTuning.usesMouse(rightStick: xAxis == Pad.rightX) else { return nil }
        return MouseLookStick { [weak self] x, y in
            guard let self else { return }
            v3k_pad_set_axis(self.xAxis, Float(x))
            v3k_pad_set_axis(self.yAxis, Float(y))
            self.showKnob(x, y)
        }
    }()

    init(xAxis: Int32, yAxis: Int32) {
        self.xAxis = xAxis
        self.yAxis = yAxis
        super.init(frame: .zero)
        backgroundColor = .clear
        base.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        base.layer.borderColor = UIColor.white.withAlphaComponent(0.4).cgColor
        base.layer.borderWidth = 1.5
        base.isUserInteractionEnabled = false
        addSubview(base)
        knob.backgroundColor = UIColor(white: 0.32, alpha: 0.85)
        knob.layer.borderColor = UIColor.white.withAlphaComponent(0.45).cgColor
        knob.layer.borderWidth = 1
        knob.isUserInteractionEnabled = false
        addSubview(knob)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setTint(_ color: UIColor) {
        base.layer.borderColor = color.withAlphaComponent(0.35).cgColor
    }

    /// Fixed: the stick fills the view. Otherwise the view is the landing area and `stick` (in the
    /// superview) is where the stick rests.
    func configure(style: StickStyle, stick: CGRect) {
        self.style = style
        stickSize = stick.width
        restCenter = CGPoint(x: stick.midX - frame.minX, y: stick.midY - frame.minY)
        setNeedsLayout()
    }

    /// The drawn stick, in the superview (the layout editor outlines this)
    var stickFrame: CGRect {
        style == .fixed ? frame : base.frame.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = style == .fixed ? bounds.width : stickSize
        let center = origin ?? (style == .fixed ? CGPoint(x: bounds.midX, y: bounds.midY) : restCenter)
        base.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        base.center = center
        base.layer.cornerRadius = size / 2
        let knobSize = size * 0.45
        knob.bounds = CGRect(x: 0, y: 0, width: knobSize, height: knobSize)
        knob.layer.cornerRadius = knobSize / 2
        if !tracking { knob.center = center }
        // Screen halves: nothing drawn until a thumb lands
        let shown = style != .zones || tracking
        base.alpha = shown ? 1 : 0
        knob.alpha = shown ? 1 : 0
    }

    private func update(_ touch: UITouch) {
        let point = touch.location(in: self)
        if origin == nil {
            if style == .fixed {
                origin = CGPoint(x: bounds.midX, y: bounds.midY)
            } else {
                // The stick comes to the thumb, kept inside the area
                let half = stickSize / 2
                origin = CGPoint(x: min(max(point.x, half), max(bounds.width - half, half)),
                                 y: min(max(point.y, half), max(bounds.height - half, half)))
            }
            tracking = true
            setNeedsLayout()
            layoutIfNeeded()
        }
        tracking = true
        guard let center = origin else { return }
        if let mouse {
            mouse.move(to: point, time: touch.timestamp)
            return
        }
        let radius = (style == .fixed ? bounds.width : stickSize) / 2
        var dx = point.x - center.x
        var dy = point.y - center.y
        let length = sqrt(dx * dx + dy * dy)
        if length > radius {
            dx *= radius / length
            dy *= radius / length
        }
        knob.center = CGPoint(x: center.x + dx, y: center.y + dy)
        // A thumb stops at a circle, but a real stick reports close to a square: full up with a little
        // sideways must stay full up, or games that run past a set push walk instead (Gravity Rush
        // slowed to a walk as soon as the stick leaned left or right)
        let (sx, sy) = StickShape.squared(dx / radius, dy / radius)
        // Advanced touch › dead-zone skip (none by default)
        let (x, y) = TouchTuning.shaped(sx, sy, square: true)
        v3k_pad_set_axis(xAxis, Float(x))
        v3k_pad_set_axis(yAxis, Float(y))
    }

    /// Mouse-style: the knob shows the push (it isn't where the finger is)
    private func showKnob(_ x: CGFloat, _ y: CGFloat) {
        guard let center = origin else { return }
        let radius = (style == .fixed ? bounds.width : stickSize) / 2
        knob.center = CGPoint(x: center.x + x * radius, y: center.y + y * radius)
    }

    func reset() {
        mouse?.end()
        tracking = false
        origin = nil
        setNeedsLayout()
        layoutIfNeeded()
        v3k_pad_set_axis(xAxis, 0)
        v3k_pad_set_axis(yAxis, 0)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        update(t)
        mouse?.begin(at: t.location(in: self), time: t.timestamp)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { if let t = touches.first { update(t) } }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { reset() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { reset() }
}

/// Groups of touch controls the player can move and resize (in-game menu › Edit control layout)
enum ControlGroup: String, CaseIterable {
    static let macros: [ControlGroup] = [.macro1, .macro2, .macro3, .macro4, .macro5, .macro6, .macro7, .macro8, .macro9, .macro10]
    /// The layout group of macro slot 1...10
    static func macro(slot: Int) -> ControlGroup? { (1...macros.count).contains(slot) ? macros[slot - 1] : nil }
    /// The slot of a macro group
    static func macroSlot(_ group: ControlGroup) -> Int? { macros.firstIndex(of: group).map { $0 + 1 } }

    case l, r, dpad, face, leftStick, rightStick, startSelect
    // PS TV mode only
    case l2, r2, l3, r3
    // Macro buttons the player set up
    case macro1, macro2, macro3, macro4
    // Advanced touch › move buttons one by one: each d-pad, face, Start and Select button on its own.
    // After the clusters, so a cluster's own move (made before) still applies and these add to it
    case dpadUp, dpadDown, dpadLeft, dpadRight, triangle, circle, cross, square, select, start
    // HOME: opens the quick menu
    case home
    // Macro buttons 5 to 10 (after the rest so saved layouts keep their meaning)
    case macro5, macro6, macro7, macro8, macro9, macro10
    // The performance overlay: moved on its own, no longer carried along with L and R
    case hud

    /// Moved one by one (shown in the editor instead of their cluster when that's on)
    var isSingleButton: Bool {
        switch self {
        case .dpadUp, .dpadDown, .dpadLeft, .dpadRight, .triangle, .circle, .cross, .square, .select, .start: true
        default: false
        }
    }

    /// The cluster a single button belongs to
    var isCluster: Bool { self == .dpad || self == .face || self == .startSelect }
}

struct GroupPlacement: Codable, Equatable {
    /// Offset from the default position, as a fraction of the screen's width and height
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var scale: CGFloat = 1
}

enum TouchLayout {
    private static let key = "v3k.touchLayout"
    // Portrait mode has a layout of its own; the landscape one keeps its original key
    private static func key(portrait: Bool) -> String { portrait ? key + ".portrait" : key }
    /// A game's own layout (Edit layout › This game only)
    private static func gameKey(_ titleId: String, portrait: Bool) -> String { key(portrait: portrait) + ".game." + titleId }

    private static func decode(_ key: String) -> [String: GroupPlacement]? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: GroupPlacement].self, from: data) else { return nil }
        return decoded
    }

    /// The running game's own layout if it has one, otherwise the one for every game
    static func load(portrait: Bool = false) -> [String: GroupPlacement] {
        if let id = VitaSession.titleId, let own = decode(gameKey(id, portrait: portrait)) { return own }
        return decode(key(portrait: portrait)) ?? [:]
    }

    /// Runs `change` once on the layout in use (the running game's own, or the one for every game) and
    /// saves it where it came from; nil if that layout was done already. For layouts saved before macros
    /// had slots of their own.
    static func migrateMacroSlotsOnce(portrait: Bool, _ change: (inout [String: GroupPlacement]) -> Void) -> [String: GroupPlacement]? {
        let defaults = UserDefaults.standard
        var source = key(portrait: portrait)
        if let id = VitaSession.titleId, defaults.data(forKey: gameKey(id, portrait: portrait)) != nil {
            source = gameKey(id, portrait: portrait)
        }
        let flag = source + ".macroSlots"
        guard !defaults.bool(forKey: flag) else { return nil }
        defaults.set(true, forKey: flag)
        guard var placements = decode(source), placements.keys.contains(where: { $0.hasPrefix("macro") }) else { return nil }
        change(&placements)
        if let data = try? JSONEncoder().encode(placements) { defaults.set(data, forKey: source) }
        return placements
    }

    /// Whether the running game has a layout of its own
    static func gameHasOwn(portrait: Bool) -> Bool {
        guard let id = VitaSession.titleId else { return false }
        return UserDefaults.standard.data(forKey: gameKey(id, portrait: portrait)) != nil
    }

    /// forGame: as the running game's own layout; otherwise for every game (and the game drops its own)
    static func save(_ placements: [String: GroupPlacement], portrait: Bool = false, forGame: Bool = false) {
        let defaults = UserDefaults.standard
        if forGame, let id = VitaSession.titleId {
            // an empty own layout still counts: the game keeps the default positions
            if let data = try? JSONEncoder().encode(placements) { defaults.set(data, forKey: gameKey(id, portrait: portrait)) }
            return
        }
        if let id = VitaSession.titleId { defaults.removeObject(forKey: gameKey(id, portrait: portrait)) }
        if placements.isEmpty {
            defaults.removeObject(forKey: key(portrait: portrait))
        } else if let data = try? JSONEncoder().encode(placements) {
            defaults.set(data, forKey: key(portrait: portrait))
        }
    }

    private static var gameKeys: [String] {
        UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix(key) && $0.contains(".game.") }
    }

    static var isCustomized: Bool {
        decode(key(portrait: false)).map { !$0.isEmpty } == true || decode(key(portrait: true)).map { !$0.isEmpty } == true || !gameKeys.isEmpty
    }

    static func resetAll() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: key(portrait: false))
        defaults.removeObject(forKey: key(portrait: true))
        for gameKey in gameKeys { defaults.removeObject(forKey: gameKey) }
    }
}

/// Settings › Controls › Portrait mode: holding the phone upright puts the game on top and the
/// controls below. Landscape is unaffected.
enum PortraitMode {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "v3k.portraitMode") as? Bool ?? true }
    /// Games boot in landscape and portrait opens up once the game is on screen: starting upright
    /// stalled the GPU at boot (device lost), while turning the phone during play works
    static var unlocked = false
    static var allowed: Bool { enabled && unlocked && !TVMode.active }
}

@_cdecl("v3k_set_portrait_unlocked")
public func v3kSetPortraitUnlocked(_ unlocked: Bool) {
    MainActor.assumeIsolated {
        PortraitMode.unlocked = unlocked
        // keeps UIDevice.orientation up to date by the time portrait opens up (balanced calls not needed)
        if !UIDevice.current.isGeneratingDeviceOrientationNotifications {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        }
        for scene in UIApplication.shared.connectedScenes {
            // the TV's scene (TV mode) has no orientation to change
            guard let windowScene = scene as? UIWindowScene, !PhoneScene.isExternal(windowScene) else { continue }
            for window in windowScene.windows {
                window.rootViewController?.compatUpdateSupportedOrientations()
            }
            // Held upright already: turn to portrait now rather than waiting for the phone to move
            if unlocked && PortraitMode.enabled && UIDevice.current.orientation == .portrait {
                windowScene.compatRequestOrientations(.portrait)
            }
        }
    }
}

final class ControlsOverlayView: UIView {
    private let l = PadButtonView(button: Pad.l, title: "L")
    private let r = PadButtonView(button: Pad.r, title: "R")
    private let up = PadButtonView(button: Pad.up, title: "▲", fontSize: 16)
    private let down = PadButtonView(button: Pad.down, title: "▼", fontSize: 16)
    private let left = PadButtonView(button: Pad.left, title: "◀", fontSize: 16)
    private let right = PadButtonView(button: Pad.right, title: "▶", fontSize: 16)
    private lazy var dpadRoll = DPadRoll(up: up, down: down, left: left, right: right)
    private let triangle = PadButtonView(button: Pad.triangle, title: "△", fontSize: 22)
    private let circle = PadButtonView(button: Pad.circle, title: "○", fontSize: 22)
    private let cross = PadButtonView(button: Pad.cross, title: "✕", fontSize: 20)
    private let square = PadButtonView(button: Pad.square, title: "□", fontSize: 22)
    private let select = PadButtonView(button: Pad.select, title: "SELECT", fontSize: 10)
    private let start = PadButtonView(button: Pad.start, title: "START", fontSize: 10)
    /// Where the Vita's PS button is (bottom left): opens the quick menu. It stays on screen, faintly,
    /// while the other controls are hidden, so the menu is always a tap away.
    private let home = PadButtonView(button: -1, title: "HOME", fontSize: 10)
    private let leftStick = StickView(xAxis: Pad.leftX, yAxis: Pad.leftY)
    private let rightStick = StickView(xAxis: Pad.rightX, yAxis: Pad.rightY)
    // PS TV mode only (a PS TV controller's extra buttons): shown while the running game uses it
    private let l2 = PadButtonView(button: -1, title: "L2", fontSize: 15)
    private let r2 = PadButtonView(button: -1, title: "R2", fontSize: 15)
    private let l3 = PadButtonView(button: Pad.l3, title: "L3", fontSize: 12)
    private let r3 = PadButtonView(button: Pad.r3, title: "R3", fontSize: 12)
    private var pstvActive = false
    private var pstvButtons: [PadButtonView] { [l2, r2, l3, r3] }
    // Settings › Controls › Macro buttons
    private let macroButtons: [MacroButtonView]
    // Settings › Controls › Sticks and Touch reach
    private let stickStyle = StickStyle.current
    private let touchReach = TouchReach.current
    private let separateButtons = TouchTuning.separateButtons
    private let zoneSplit = min(max(TouchTuning.zoneSplit, 0.25), 0.75)
    private let zoneTop = min(max(TouchTuning.zoneTop, 0), 0.6)
    private let pausedBanner = UIButton(type: .system)
    private let toastLabel = UILabel()
    private var toastGeneration = 0
    private var landscapePlacements = TouchLayout.load()
    private var portraitPlacements = TouchLayout.load(portrait: true)
    private var isPortrait: Bool { bounds.height > bounds.width }
    private var placements: [String: GroupPlacement] {
        get { isPortrait ? portraitPlacements : landscapePlacements }
        set { if isPortrait { portraitPlacements = newValue } else { landscapePlacements = newValue } }
    }
    private var portraitControlsArea = CGRect.zero
    private var editor: LayoutEditorView?
    private var hiddenBeforeEditing = false

    private var controls: [UIView] {
        [l, r, up, down, left, right, triangle, circle, cross, square, select, start, home, leftStick, rightStick, l2, r2, l3, r3] + macroButtons
    }

    private var controlsHidden = UserDefaults.standard.bool(forKey: "v3k.touchControlsHidden") {
        didSet {
            UserDefaults.standard.set(controlsHidden, forKey: "v3k.touchControlsHidden")
            applyVisibility()
        }
    }

    // Settings > Touch controls
    private let opacity = CGFloat(UserDefaults.standard.object(forKey: "v3k.touchOpacity") as? Double ?? 0.6)
    private let scale = CGFloat(UserDefaults.standard.object(forKey: "v3k.touchScale") as? Double ?? 1.0)
    private let hideWithController = UserDefaults.standard.object(forKey: "v3k.touchHideWithController") as? Bool ?? true
    private var padObservers = [NSObjectProtocol]()
    private var activePads = GCController.controllers().compactMap { $0.extendedGamepad } {
        didSet { applyVisibility() }
    }
    private var controllerConnected: Bool { !activePads.isEmpty }
    private func refreshPads() {
        activePads = GCController.controllers().compactMap { $0.extendedGamepad }
        updateCursorLink()
    }
    private func removePadObservers() {
        for token in padObservers { NotificationCenter.default.removeObserver(token) }
        padObservers.removeAll()
    }
    // Controller shortcut: hold Select + Start to open the game menu (polled, so SDL keeps its input handlers)
    private var shortcutTimer: Timer?
    // the frame generation hint: timer ticks so far, and 5-second checks in a row at about 30 FPS
    private var hintTicks = 0
    private var thirtyChecks = 0
    private var shortcutHeldSince: Date?
    private var stateShortcut: Int?
    private var stateShortcutStarted = 0.0
    private var stateActionRunning = false
    // The player tapped resume while an automatic checkpoint was being written: resume once it's done
    private var resumeAfterCheckpoint = false
    private weak var menuAlert: UIAlertController?
    private weak var quickMenu: GameQuickMenuView?
    // Settings › Performance overlay (or the game menu, mid-game); stays visible when the controls are hidden
    private let hud = PerformanceHUDView(frame: .zero)
    private let inputHUD = GameInputHUD(frame: .zero)
    private var inputTimer: Timer?
    // Controller touch cursor (R3): see updateTouchCursor
    private let touchCursor = TouchCursorView(frame: CGRect(x: 0, y: 0, width: 26, height: 26))
    private var cursorLink: CADisplayLink?
    private var cursorPoint: CGPoint?
    private var cursorTouching = false
    private var cursorR3Was = false
    private var cursorR2Was = false
    private var cursorLastActive = 0.0
    private var cursorLastTick = 0.0
    // the press that brought the cursor up doesn't touch: R3 touches again once let go
    private var cursorArmed = false
    private var cursorLastPoint: CGPoint?

    override init(frame: CGRect) {
        macroButtons = TouchMacro.load(for: VitaSession.titleId).map { MacroButtonView(macro: $0, tint: ControllerTheme.current.tint) }
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        _ = dpadRoll
        l2.axis = 4 // SDL left trigger
        r2.axis = 5
        controls.forEach { addSubview($0) }
        // Under every button: a floating stick's landing area may reach behind them
        insertSubview(rightStick, at: 0)
        insertSubview(leftStick, at: 0)

        // The Vita's layout: no buttons across the top. HOME (bottom left) opens the quick menu, which has
        // what the top row had (pause, show/hide, rear touchpad, quit) and the rest of the game menu
        home.onTap = { [weak self] in self?.showMenu(fromController: false) }
        home.accessibilityLabel = L("Quick menu")

        // Covers the screen while the player has paused the game; tapping it resumes
        var bannerConfig = UIButton.Configuration.plain()
        bannerConfig.image = UIImage(systemName: "play.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 56))
        bannerConfig.title = "Paused"
        bannerConfig.subtitle = "Tap to resume"
        bannerConfig.imagePlacement = .top
        bannerConfig.imagePadding = 10
        bannerConfig.titleAlignment = .center
        bannerConfig.baseForegroundColor = .white
        pausedBanner.configuration = bannerConfig
        pausedBanner.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        pausedBanner.addTarget(self, action: #selector(pauseTapped), for: .touchUpInside)
        pausedBanner.isHidden = true
        addSubview(pausedBanner)

        toastLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.textAlignment = .center
        toastLabel.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        toastLabel.layer.cornerRadius = 16
        toastLabel.clipsToBounds = true
        toastLabel.alpha = 0
        toastLabel.isUserInteractionEnabled = false
        addSubview(toastLabel)
        addSubview(hud)
        addSubview(inputHUD)
        touchCursor.alpha = 0
        touchCursor.isUserInteractionEnabled = false
        addSubview(touchCursor)
        setInputHUD(UserDefaults.standard.bool(forKey: "v3k.showInputs"))
        hud.setActive(HUDSettings.enabled)

        // Controller theme
        let theme = ControllerTheme.current
        for (position, button) in [triangle, circle, cross, square].enumerated() {
            let (title, faceColor) = theme.face(position)
            button.style(title: title, color: faceColor, theme: theme, faceButton: true)
        }
        for button in [l, r, up, down, left, right, select, start, home, l2, r2, l3, r3] {
            button.style(color: theme.tint, theme: theme, faceButton: false)
        }
        for stick in [leftStick, rightStick] {
            stick.setTint(theme.tint)
        }

        controls.forEach { $0.alpha = opacity }
        applyVisibility()

        let center = NotificationCenter.default
        padObservers.append(center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
            self?.refreshPads()
        })
        padObservers.append(center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let had = self.controllerConnected
            self.refreshPads()
            // The last controller went away (battery, out of range): the game waits in its menu
            if had && !self.controllerConnected && self.quickMenu == nil {
                self.showMenu(fromController: false)
                self.showToast(L("Controller disconnected: game paused"), duration: 2.5)
            }
        })

        shortcutTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, self.window != nil, UIApplication.shared.applicationState == .active else {
                self?.stateShortcut = nil
                self?.shortcutHeldSince = nil
                return
            }
            self.checkControllerShortcut()
            self.checkStateShortcut()
            self.checkPSTVMode()
            self.checkFrameGenerationHint()
            self.checkAutoCheckpoint()
        }
        shortcutTimer?.tolerance = 0.015
        updateCursorLink()
    }

    // MARK: Controller touch cursor

    /// With a game controller in hand, R3 (when it does nothing else: no PS TV mode, not remapped) is
    /// the touchscreen: a press shows a small cursor, the right stick moves it, and R3 or R2 touches
    /// where it is (held: a drag). It fades after a few seconds without use. Never shown without a
    /// controller, nor with the game on a TV
    private func updateCursorLink() {
        let wanted = controllerConnected
        if wanted && cursorLink == nil {
            let link = CADisplayLink(target: CursorLinkTarget(owner: self), selector: #selector(CursorLinkTarget.tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            cursorLink = link
        } else if !wanted, let link = cursorLink {
            link.invalidate()
            cursorLink = nil
            hideTouchCursor()
        }
    }

    /// Whether R3 is free: the game isn't in PS TV mode (R3 is a button there) and no Vita button was
    /// moved onto it
    private var r3IsFree: Bool {
        guard !pstvActive else { return false }
        guard let json = takeString(v3k_controller_binds_json()), let data = json.data(using: .utf8),
              let binds = try? JSONDecoder().decode([Int].self, from: data) else { return true }
        return !binds.enumerated().contains { $0.offset != 8 && $0.element == 8 }
    }

    private var r3FreeCache: (free: Bool, at: Double) = (true, 0)

    fileprivate func updateTouchCursor() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = cursorLastTick == 0 ? 1.0 / 60 : min(now - cursorLastTick, 0.05)
        cursorLastTick = now
        guard !forwardsTouches, editor == nil, quickMenu == nil, window?.rootViewController?.presentedViewController == nil,
              let pad = activePads.first else {
            cursorR3Was = false
            cursorR2Was = false
            hideTouchCursor()
            return
        }
        if now - r3FreeCache.at > 2 { r3FreeCache = (r3IsFree, now) }
        guard r3FreeCache.free else {
            hideTouchCursor()
            return
        }
        let r3 = pad.rightThumbstickButton?.isPressed == true
        let r2 = pad.rightTrigger.value > 0.5
        let stick = CGPoint(x: CGFloat(pad.rightThumbstick.xAxis.value), y: CGFloat(-pad.rightThumbstick.yAxis.value))
        let moving = hypot(stick.x, stick.y) > 0.15
        defer {
            cursorR3Was = r3
            cursorR2Was = r2
        }

        if cursorPoint == nil {
            // first R3 press: the cursor appears in the middle (the press itself doesn't touch)
            guard r3 && !cursorR3Was else { return }
            let last = cursorLastPoint.map { bounds.contains($0) ? $0 : nil } ?? nil
            cursorPoint = last ?? CGPoint(x: bounds.midX, y: bounds.midY)
            cursorArmed = false
            cursorLastActive = now
            touchCursor.center = cursorPoint!
            UIView.animate(withDuration: 0.15) { self.touchCursor.alpha = 0.9 }
            bringSubviewToFront(touchCursor)
            if !UserDefaults.standard.bool(forKey: "v3k.touchCursorHint") {
                UserDefaults.standard.set(true, forKey: "v3k.touchCursorHint")
                showToast(L("Touch cursor: move it with the right stick, press R3 or R2 to touch"), duration: 4)
            }
            return
        }

        guard var point = cursorPoint else { return }
        if moving {
            // speed grows with the push: precise near the centre, across the screen in about a second
            let magnitude = min(hypot(stick.x, stick.y), 1)
            let speed = bounds.width * (0.15 + 0.85 * magnitude * magnitude) * CGFloat(dt)
            point.x = min(max(point.x + stick.x / max(magnitude, 0.001) * magnitude * speed, 0), bounds.width)
            point.y = min(max(point.y + stick.y / max(magnitude, 0.001) * magnitude * speed, 0), bounds.height)
            cursorPoint = point
            touchCursor.center = point
            cursorLastActive = now
            if touchCursor.alpha < 0.9 { touchCursor.alpha = 0.9 }
        }
        if !r3 { cursorArmed = true }
        let wantsTouch = (r3 && cursorArmed) || r2
        if wantsTouch {
            cursorLastActive = now
            if touchCursor.alpha < 0.9 { touchCursor.alpha = 0.9 }
        }
        guard bounds.width > 0, bounds.height > 0 else { return }
        let x = Float(point.x / bounds.width), y = Float(point.y / bounds.height)
        if wantsTouch && !cursorTouching {
            cursorTouching = true
            touchCursor.setPressed(true)
            v3k_touch_inject(0, TouchCursorView.finger, x, y)
        } else if wantsTouch && moving {
            v3k_touch_inject(1, TouchCursorView.finger, x, y)
        } else if !wantsTouch && cursorTouching {
            cursorTouching = false
            touchCursor.setPressed(false)
            v3k_touch_inject(2, TouchCursorView.finger, x, y)
        }
        // unused for a while: it fades away (R3 brings it back where it was)
        if !cursorTouching && now - cursorLastActive > 3.5 {
            hideTouchCursor()
        }
    }

    private func hideTouchCursor() {
        if cursorTouching, let point = cursorPoint, bounds.width > 0, bounds.height > 0 {
            v3k_touch_inject(3, TouchCursorView.finger, Float(point.x / bounds.width), Float(point.y / bounds.height))
        }
        cursorTouching = false
        touchCursor.setPressed(false)
        guard cursorPoint != nil else { return }
        cursorLastPoint = cursorPoint
        cursorPoint = nil
        UIView.animate(withDuration: 0.3) { self.touchCursor.alpha = 0 }
    }

    /// Once per game: when it settles at 30 FPS (after the first minute, for half a minute) and frame
    /// generation is off, says it is there
    private func checkFrameGenerationHint() {
        hintTicks += 1
        // The very first game: where the game menu is (once, a few seconds in)
        if hintTicks == 60, editor == nil, !UserDefaults.standard.bool(forKey: "hinoki.gameMenuHint") {
            UserDefaults.standard.set(true, forKey: "hinoki.gameMenuHint")
            let controller = GCController.controllers().contains { $0.extendedGamepad != nil }
            showToast(controller ? L("Game menu: press Home/PS or hold Select + Start. Save states, settings and Quit are there")
                                 : L("Game menu: tap HOME at the bottom left. Save states, settings and Quit are there"), duration: 5)
        }
        guard hintTicks % 50 == 0, hintTicks >= 600, let titleId = VitaSession.titleId, !titleId.isEmpty else { return }
        let shownKey = "v3k.frameGenHint.\(titleId)"
        guard !UserDefaults.standard.bool(forKey: shownKey), !v3k_frame_generation_enabled() else { return }
        var avg = 0
        if let pointer = v3k_perf_json() {
            let json = String(cString: pointer)
            v3k_free_string(pointer)
            if let data = json.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                avg = object["avgFps"] as? Int ?? 0
            }
        }
        thirtyChecks = (27...32).contains(avg) ? thirtyChecks + 1 : 0
        guard thirtyChecks >= 6, editor == nil else { return }
        UserDefaults.standard.set(true, forKey: shownKey)
        showToast(L("Runs at 30 FPS: try Frame generation in the menu"), duration: 4.5)
    }

    deinit {
        for token in padObservers { NotificationCenter.default.removeObserver(token) }
        inputTimer?.invalidate()
        shortcutTimer?.invalidate()
        cursorLink?.invalidate()
    }

    /// Before new controls take this one's place: nothing stays pressed, the timer stops
    func prepareForReplacement() {
        removePadObservers()
        releaseAll()
        shortcutTimer?.invalidate()
        shortcutTimer = nil
        inputTimer?.invalidate()
        inputTimer = nil
        hideTouchCursor()
        cursorLink?.invalidate()
        cursorLink = nil
    }

    /// The running game's PS TV mode (known once it has started): L2, R2, L3 and R3 appear with it
    private func checkPSTVMode() {
        let active = v3k_pstv_mode()
        guard active != pstvActive else { return }
        pstvActive = active
        applyVisibility()
        setNeedsLayout()
    }

    private func checkControllerShortcut() {
        // (no controller: nothing to ask GameController ten times a second)
        guard controllerConnected else {
            shortcutHeldSince = nil
            return
        }
        let held = activePads.contains { pad in
            return pad.buttonMenu.isPressed && (pad.buttonOptions?.isPressed ?? false)
        }
        guard held else {
            shortcutHeldSince = nil
            return
        }
        if let since = shortcutHeldSince {
            if Date().timeIntervalSince(since) > 1.2 && menuAlert == nil {
                shortcutHeldSince = .distantFuture // fire once per hold
                releaseAll()
                showMenu(fromController: true)
            }
        } else {
            shortcutHeldSince = Date()
        }
    }

    private func setInputHUD(_ enabled: Bool) {
        inputHUD.active = enabled
        v3k_set_input_overlay(enabled)
        inputTimer?.invalidate()
        inputTimer = nil
        if enabled {
            inputHUD.place(in: self)
            inputTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.inputHUD.updateVita() }
            }
        }
    }

    private func checkStateShortcut() {
        guard controllerConnected, activePads.contains(where: { $0.buttonOptions?.isPressed == true }),
              UserDefaults.standard.bool(forKey: "v3k.quickStateShortcuts"),
              editor == nil, quickMenu == nil, window?.rootViewController?.presentedViewController == nil else {
            stateShortcut = nil
            return
        }
        let action = activePads.lazy.compactMap { pad -> Int? in
            guard pad.buttonOptions?.isPressed == true,
                  !pad.buttonMenu.isPressed, pad.leftShoulder.isPressed != pad.rightShoulder.isPressed else { return nil }
            return pad.leftShoulder.isPressed ? 1 : 2
        }.first
        let now = ProcessInfo.processInfo.systemUptime
        if action != stateShortcut {
            stateShortcut = action
            stateShortcutStarted = now
        }
        guard let action, now - stateShortcutStarted >= (action == 1 ? 0.4 : 1.2) else { return }
        stateShortcutStarted = .infinity
        if action == 1 { saveQuickState(quit: false) } else { loadQuickState(confirm: false) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // Touches that miss every control go to the game (Vita touchscreen). With the game on a TV the
    // game window isn't under this one any more, so this view takes them and passes them on.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        // Touch reach: a tap just outside a button (or in a floating stick's area, near a button)
        // presses the nearest button
        let inStickArea = (hit as? StickView).map { $0.style != .fixed } ?? false
        if editor == nil, hit === self || inStickArea, let arrow = dpadRoll.arrow(betweenAt: point) { return arrow }
        if editor == nil, touchReach != .exact, hit === self || inStickArea, let near = nearestControl(to: point) {
            return near
        }
        return hit === self ? (forwardsTouches ? self : nil) : hit
    }

    private func nearestControl(to point: CGPoint) -> UIView? {
        var best: (view: UIView, distance: CGFloat)?
        for view in controls where !view.isHidden && view.alpha > 0.01 && view.isUserInteractionEnabled {
            if let stick = view as? StickView, stick.style != .fixed { continue }
            let frame = view.frame
            // (never further than a fingertip past the edge)
            let reach = min(min(frame.width, frame.height) * touchReach.share, 14)
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            let distance = sqrt(dx * dx + dy * dy)
            guard distance <= reach else { continue }
            if best == nil || distance < best!.distance { best = (view, distance) }
        }
        return best?.view
    }

    /// The game is on a TV: this phone is only the controller (black behind the controls, touches on
    /// empty space go to the game's touchscreen)
    var forwardsTouches = false {
        didSet {
            guard forwardsTouches != oldValue else { return }
            backgroundColor = forwardsTouches ? .black : .clear
            if forwardsTouches { showToast(L("Playing on the TV: this phone is the controller")) }
        }
    }

    private func forward(_ touches: Set<UITouch>, phase: Int32) {
        guard forwardsTouches, bounds.width > 0, bounds.height > 0 else { return }
        for touch in touches {
            let point = touch.location(in: self)
            let finger = UInt64(UInt(bitPattern: ObjectIdentifier(touch).hashValue))
            v3k_touch_inject(phase, finger, Float(point.x / bounds.width), Float(point.y / bounds.height))
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { forward(touches, phase: 0) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { forward(touches, phase: 1) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { forward(touches, phase: 2) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { forward(touches, phase: 3) }

    private func applyVisibility() {
        let hidden = editor == nil && (controlsHidden || (hideWithController && controllerConnected))
        controls.forEach { $0.isHidden = hidden }
        pstvButtons.forEach { $0.isHidden = hidden || !pstvActive }
        // HOME stays, faintly while the rest are hidden
        home.isHidden = false
        home.alpha = hidden ? min(opacity, 0.35) : opacity
        if hidden { releaseAll() }
    }

    /// Every on-screen and macro press let go
    private func releaseAll() {
        macroButtons.forEach { $0.releaseIfHeld() }
        leftStick.reset()
        rightStick.reset()
        PadPress.releaseAll()
    }

    @objc private func pauseTapped() {
        setUserPaused(!v3k_game_paused_by_user())
    }

    /// The pause button: the game stops (CPU, GPU and sound) until resumed; Quit works while paused
    func setUserPaused(_ paused: Bool) {
        // The game is held for a checkpoint: resuming now would be undone when that ends
        if !paused && AutoCheckpoint.shared.holding {
            resumeAfterCheckpoint = true
            return
        }
        if paused { hud.benchmark.cancel() }
        releaseAll()
        v3k_set_game_paused(1, paused)
        let isPaused = v3k_game_paused_by_user()
        pausedBanner.isHidden = !isPaused
        if isPaused {
            pausedBanner.frame = bounds
            insertSubview(pausedBanner, belowSubview: home)
            // Paused phones get put down, locked and left: a good moment for a checkpoint
            if AutoCheckpoint.shared.dueOnPause { runAutoCheckpoint() }
        }
    }

    /// Ten times a second: counts play time, and writes a checkpoint when one is due
    private func checkAutoCheckpoint() {
        let playing = !stateActionRunning && editor == nil && quickMenu == nil && menuAlert == nil
            && window?.rootViewController?.presentedViewController == nil
            && !v3k_game_paused_by_user()
            && UIApplication.shared.applicationState == .active
        if AutoCheckpoint.shared.tick(playing: playing) { runAutoCheckpoint() }
    }

    /// The game menu, the pause button and the state shortcuts wait while the game is held for it
    private func runAutoCheckpoint() {
        guard !stateActionRunning, VitaSession.titleId != nil else { return }
        stateActionRunning = true
        AutoCheckpoint.shared.save(released: { [weak self] in
            guard let self else { return }
            self.stateActionRunning = false
            if self.resumeAfterCheckpoint {
                self.resumeAfterCheckpoint = false
                self.setUserPaused(false)
            }
        }) { [weak self] saved, toast in
            if saved && toast { self?.showToast(L("Checkpoint saved"), duration: 1.5) }
        }
    }

    /// While the game menu is open the game is paused too; it resumes when the menu closes
    private func menuClosed() {
        menuAlert = nil
        quickMenu = nil
        v3k_set_game_paused(2, false)
    }

    func showMenu(fromController: Bool) {
        // HOME (or the controller's Home button) again closes it
        if let quickMenu {
            quickMenu.close()
            return
        }
        guard !stateActionRunning, menuAlert == nil, editor == nil, let host = window?.rootViewController?.view else { return }
        hud.benchmark.cancel()
        releaseAll()
        v3k_set_game_paused(2, true)
        let paused = v3k_game_paused_by_user()
        let menu = GameQuickMenuView(items: quickMenuItems(), paused: paused,
                                     rebuild: { [weak self] in self?.quickMenuItems() ?? [] },
                                     resume: { [weak self] in self?.setUserPaused(false) },
                                     onClose: { [weak self] in self?.menuClosed() })
        quickMenu = menu
        menu.present(in: host)
    }

    /// Game speeds the quick menu offers (percent)
    private static let gameSpeeds: [Int32] = [25, 50, 75, 100, 150, 200, 300, 400]

    private static func speedName(_ percent: Int32) -> String {
        percent == 100 ? L("Normal (100%)") : "\(percent)%"
    }

    /// The quick menu's items, as things are now (the menu asks again after a toggle or a choice)
    private func quickMenuItems() -> [GameQuickMenuView.Item] {
        let paused = v3k_game_paused_by_user()
        let rear = v3k_rear_touch()
        let titleId = VitaSession.titleId ?? ""
        let manualPages = VitaSession.gamePath.map { VitaManual.pages(appPath: $0) } ?? []
        let speed = v3k_game_speed()
        let frameGen = !v3k_frame_generation_enabled() ? 0 : (v3k_frame_generation_continuous() ? 2 : 1)
        let frameGenNames = [L("Off"), L("On"), L("Continuous")]
        let quickInfo = SaveStates.info(atPath: SaveStates.path(titleId, slot: SaveStates.quickSlot))

        var items: [GameQuickMenuView.Item] = [
            // Game
            .init(symbol: paused ? "play.fill" : "pause.fill", title: paused ? L("Resume game") : L("Pause game"), active: paused, section: .game) { [weak self] in
                self?.setUserPaused(!paused)
            },
            .init(symbol: "bolt.fill", title: L("Quick save"), section: .game) { [weak self] in self?.saveQuickState(quit: false) },
            .init(symbol: "bolt.arrow.circlepath", title: L("Quick load"), enabled: quickInfo != nil, section: .game) { [weak self] in
                self?.loadQuickState(confirm: true)
            },
            .init(symbol: "square.and.arrow.down.on.square.fill", title: L("Save state"), section: .game) { [weak self] in self?.showSaveStates(.save) },
            .init(symbol: "clock.arrow.circlepath", title: L("Load state"), section: .game) { [weak self] in self?.showSaveStates(.load) },
            .init(symbol: "door.left.hand.closed", title: L("Save & Quit"), section: .game) { [weak self] in self?.saveQuickState(quit: true) },
            .init(symbol: "xmark.circle.fill", title: L("Quit game"), destructive: true, section: .game) { [weak self] in self?.confirmQuit() },

            // Speed & performance
            .init(symbol: speed < 100 ? "tortoise.fill" : "hare.fill", title: L("Game speed"), active: speed != 100,
                  section: .performance, value: Self.speedName(speed),
                  choices: Self.gameSpeeds.map(Self.speedName), selectedChoice: Self.gameSpeeds.firstIndex(of: speed) ?? -1,
                  choose: { index in v3k_set_game_speed(Self.gameSpeeds[index]) }) {},
            .init(symbol: "square.stack.3d.forward.dottedline.fill", title: L("Frame generation"), active: frameGen != 0,
                  section: .performance, value: frameGenNames[frameGen],
                  choices: frameGenNames, selectedChoice: frameGen,
                  choose: { index in
                      let titleId = VitaSession.titleId ?? ""
                      FrameGeneration.setContinuous(index == 2, for: titleId)
                      FrameGeneration.set(index != 0, for: titleId)
                  }) {},
            .init(symbol: "gauge.with.dots.needle.67percent", title: L("Performance"), active: hud.active, section: .performance,
                  value: hud.active ? L("On") : L("Off"), keepsOpen: true) { [weak self] in
                self?.togglePerformanceOverlay()
            },
            .init(symbol: "timer", title: L("Benchmark scene"), enabled: !paused, section: .performance) { [weak self] in
                guard let self else { return }
                hud.benchmark.start(titleId: titleId, is3DS: false, profile: VitaSession.performanceProfile) { [weak self] in
                    self?.showToast(L("Benchmark saved in game settings"))
                }
                showToast(L("Benchmarking the next 10 seconds"))
            },
            .init(symbol: "waveform.path", title: L("Hitch report"), section: .performance) { [weak self] in
                guard let self, let root = window?.rootViewController else { return }
                v3k_set_game_paused(2, true)
                root.present(hud.hitchReport(title: VitaSession.title ?? titleId, id: titleId) {
                    v3k_set_game_paused(2, false)
                }, animated: true)
            },

            // Tools
            .init(symbol: "camera.fill", title: L("Screenshot"), section: .tools) { v3k_request_screenshot() },
            .init(symbol: "film.stack", title: L("Save clip"), section: .tools) { [weak self] in
                InstantReplay.shared.saveClip { self?.showToast($0, duration: 2.5) }
            },
            .init(symbol: "captions.bubble.fill", title: L("Live translation"), active: LiveTranslator.shared.running, section: .tools) { [weak self] in
                guard let self, let host = self.window?.rootViewController?.view else { return }
                LiveTranslator.shared.toggle(in: host, is3DS: false) { self.showToast($0, duration: 2.0) }
            },
            .init(symbol: "character.bubble.fill", title: L("Translate screen"), section: .tools) { [weak self] in
                self?.releaseAll()
                ScreenTranslator.start(pause: { v3k_set_game_paused(2, true) }, resume: { v3k_set_game_paused(2, false) }) {
                    self?.showToast($0, duration: 2.5)
                }
            },
            .init(symbol: "gamecontroller", title: L("Input overlay"), active: inputHUD.active, section: .tools,
                  value: inputHUD.active ? L("On") : L("Off"), keepsOpen: true) { [weak self] in
                guard let self else { return }
                let enabled = !inputHUD.active
                UserDefaults.standard.set(enabled, forKey: "v3k.showInputs")
                setInputHUD(enabled)
            },

            // Controls & screens
            .init(symbol: "hand.point.up.left.fill", title: L("Rear touchpad"), active: rear, section: .controls,
                  value: rear ? L("On") : L("Off"), keepsOpen: true) {
                v3k_set_rear_touch(!v3k_rear_touch())
            },
            .init(symbol: controlsHidden ? "gamecontroller.fill" : "eye.slash.fill",
                  title: controlsHidden ? L("Show controls") : L("Hide controls"), active: controlsHidden, section: .controls, keepsOpen: true) { [weak self] in
                self?.controlsHidden.toggle()
            },
            .init(symbol: "slider.horizontal.below.square.and.square.filled", title: L("Edit layout"), section: .controls) { [weak self] in self?.beginEditing() },
            .init(symbol: "hand.draw.fill", title: L("Touch settings"), section: .controls) { [weak self] in self?.showTouchSettings() },
        ]
        if !manualPages.isEmpty {
            items.insert(.init(symbol: "book.fill", title: L("Game manual"), section: .tools) { [weak self] in
                self?.showManual(pages: manualPages, titleId: titleId)
            }, at: items.firstIndex { $0.title == L("Input overlay") } ?? items.count)
        }
        return items
    }

    /// Quick menu › Touch settings: Advanced touch and the macros over the paused game; Done puts the
    /// controls back with them (they are read when the controls are made)
    private func showTouchSettings() {
        guard let root = window?.rootViewController as? ControlsViewController else { return }
        v3k_set_game_paused(2, true)
        let sheet = InGameTouchSettingsView.controller { [weak root] in
            v3k_set_game_paused(2, false)
            root?.reloadControls()
        }
        (root.presentedViewController ?? root).present(sheet, animated: true)
    }

    /// Quick menu › Save state / Load state: the slot list over the paused game
    private func showSaveStates(_ mode: SaveStateSheet.Mode) {
        guard let root = window?.rootViewController, let titleId = VitaSession.titleId, !titleId.isEmpty else { return }
        releaseAll()
        v3k_set_game_paused(2, true)
        let sheet = SaveStateSheet.controller(mode: mode, titleId: titleId, gameTitle: VitaSession.title ?? titleId) { [weak self] message in
            v3k_set_game_paused(2, false)
            if let message { self?.showToast(message, duration: 2.5) }
        }
        (root.presentedViewController ?? root).present(sheet, animated: true)
    }

    private func saveQuickState(quit: Bool) {
        guard let titleId = VitaSession.titleId, !stateActionRunning else { return }
        releaseAll()
        stateActionRunning = true
        v3k_set_game_paused(2, true)
        showToast(quit ? L("Saving checkpoint…") : L("Quick saving…"), duration: 3)
        let finish: (String?) -> Void = { [weak self] failure in
            self?.stateActionRunning = false
            if quit && failure == nil {
                v3k_set_game_paused(1, false)
                v3k_pad_request_exit()
            }
            v3k_set_game_paused(2, false)
            if let failure {
                self?.showToast(failure, duration: 4.5)
            } else if !quit {
                self?.showToast(L("Quick save complete"))
            }
        }
        if quit { SaveStates.saveCheckpoint(titleId, done: finish) }
        else { SaveStates.save(titleId, slot: SaveStates.quickSlot, done: finish) }
    }

    private func loadQuickState(confirm: Bool) {
        guard let titleId = VitaSession.titleId, !stateActionRunning,
              let root = window?.rootViewController else { return }
        releaseAll()
        v3k_set_game_paused(2, true)
        let load = { [weak self] in
            guard let self else { return }
            menuAlert = nil
            stateActionRunning = true
            SaveStates.loadNow(titleId, slot: SaveStates.quickSlot) { [weak self] failure in
                self?.stateActionRunning = false
                v3k_set_game_paused(2, false)
                self?.showToast(failure, duration: 4.5)
            }
        }
        guard confirm else { load(); return }
        let alert = UIAlertController(title: L("Load quick save?"), message: L("Your current progress goes into Undo load."), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("Load"), style: .default) { _ in load() })
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel) { [weak self] _ in self?.menuClosed() })
        menuAlert = alert
        root.present(alert, animated: true)
    }

    private func showManual(pages: [String], titleId: String) {
        guard let root = window?.rootViewController, root.presentedViewController == nil else { return }
        v3k_set_game_paused(2, true)
        let sheet = UIHostingController(rootView: VitaManual(pages: pages, titleId: titleId))
        sheet.rootView = VitaManual(pages: pages, titleId: titleId) { [weak sheet] in
            sheet?.dismiss(animated: true) { v3k_set_game_paused(2, false) }
        }
        sheet.modalPresentationStyle = .overFullScreen
        root.present(sheet, animated: true)
    }

    /// Same switch as Settings › Performance overlay, so the choice sticks for the next game
    private func togglePerformanceOverlay() {
        let on = !hud.active
        UserDefaults.standard.set(on, forKey: "v3k.hud.enabled")
        hud.setActive(on)
        setNeedsLayout()
    }

    private func confirmQuit() {
        guard let root = window?.rootViewController else { return }
        v3k_set_game_paused(2, true)
        let alert = UIAlertController(title: L("Quit game?"), message: L("Unsaved progress will be lost."), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("Quit"), style: .destructive) { [weak self] _ in
            self?.releaseAll()
            // the game closes faster running than paused
            self?.menuAlert = nil
            v3k_set_game_paused(2, false)
            v3k_set_game_paused(1, false)
            v3k_pad_request_exit()
        })
        alert.addAction(UIAlertAction(title: L("Keep playing"), style: .cancel) { [weak self] _ in
            self?.menuClosed()
        })
        menuAlert = alert
        (root.presentedViewController ?? root).present(alert, animated: true)
    }

    @objc private func rearTapped() {
        let rear = !v3k_rear_touch()
        v3k_set_rear_touch(rear)
        showToast(rear ? L("Touches go to the rear touchpad") : L("Touches go to the front screen"))
    }

    func showToast(_ message: String, duration: Double = 2.2) {
        toastGeneration += 1
        let generation = toastGeneration
        toastLabel.text = message
        let size = toastLabel.sizeThatFits(CGSize(width: bounds.width - 80, height: 40))
        toastLabel.bounds = CGRect(x: 0, y: 0, width: size.width + 32, height: 32)
        toastLabel.center = CGPoint(x: bounds.midX, y: safeAreaInsets.top + 70)
        bringSubviewToFront(toastLabel)
        UIView.animate(withDuration: 0.2) { self.toastLabel.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.toastGeneration == generation else { return }
            UIView.animate(withDuration: 0.3) { self.toastLabel.alpha = 0 }
        }
    }

    // MARK: Layout editing

    func beginEditing() {
        guard editor == nil else { return }
        releaseAll()
        hiddenBeforeEditing = controlsHidden
        if controlsHidden { controlsHidden = false }
        controls.forEach { $0.isHidden = false; $0.isUserInteractionEnabled = false }
        pstvButtons.forEach { $0.isHidden = !pstvActive }
        let newEditor = LayoutEditorView(overlay: self)
        newEditor.frame = bounds
        newEditor.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(newEditor)
        editor = newEditor
        setNeedsLayout()
        layoutIfNeeded()
        newEditor.refresh()
    }

    func endEditing(save: Bool, forGame: Bool = false) {
        guard let editor else { return }
        if save {
            TouchLayout.save(placements, portrait: isPortrait, forGame: forGame)
        } else {
            placements = TouchLayout.load(portrait: isPortrait)
        }
        editor.removeFromSuperview()
        self.editor = nil
        controls.forEach { $0.isUserInteractionEnabled = true }
        controlsHidden = hiddenBeforeEditing
        setNeedsLayout()
    }

    /// SELECT and START moved by the player before they went to the bottom-right corner: theirs stay put
    private var keepsOldStartSelect: Bool {
        [ControlGroup.startSelect, .select, .start].contains { placement(of: $0) != GroupPlacement() }
    }

    var layoutArea: CGRect { isPortrait ? portraitControlsArea : bounds.inset(by: safeAreaInsets).insetBy(dx: 12, dy: 10) }

    func views(of group: ControlGroup) -> [UIView] {
        switch group {
        case .l: [l]
        case .r: [r]
        case .dpad: [up, down, left, right]
        case .face: [triangle, circle, cross, square]
        case .leftStick: [leftStick]
        case .rightStick: [rightStick]
        case .startSelect: [select, start]
        case .l2: [l2]
        case .r2: [r2]
        case .l3: [l3]
        case .r3: [r3]
        case .macro1, .macro2, .macro3, .macro4, .macro5, .macro6, .macro7, .macro8, .macro9, .macro10:
            macroIndex(group).map { [macroButtons[$0] as UIView] } ?? []
        case .dpadUp: [up]
        case .dpadDown: [down]
        case .dpadLeft: [left]
        case .dpadRight: [right]
        case .triangle: [triangle]
        case .circle: [circle]
        case .cross: [cross]
        case .square: [square]
        case .select: [select]
        case .start: [start]
        case .home: [home]
        case .hud: [hud]
        }
    }

    /// The macro button a layout group stands for: the macro with that slot, wherever it is in the list
    private func macroIndex(_ group: ControlGroup) -> Int? {
        guard let slot = ControlGroup.macroSlot(group) else { return nil }
        return macroButtons.firstIndex { $0.macro.slot == slot }
    }

    /// Groups on screen now (PS TV buttons only in PS TV mode, macros only when set up; the sticks
    /// can't be moved in screen-halves style)
    func isShown(_ group: ControlGroup) -> Bool {
        let members = views(of: group)
        if members.isEmpty || members.allSatisfy(\.isHidden) { return false }
        if stickStyle == .zones && (group == .leftStick || group == .rightStick) { return false }
        // Advanced touch › move buttons one by one: the single buttons instead of their clusters
        if group.isSingleButton && !separateButtons { return false }
        if group.isCluster && separateButtons { return false }
        return true
    }

    func frame(of group: ControlGroup) -> CGRect {
        views(of: group).map { ($0 as? StickView)?.stickFrame ?? $0.frame }.reduce(CGRect.null) { $0.union($1) }
    }

    func group(at point: CGPoint) -> ControlGroup? {
        // Smallest group under the finger, so the sticks can sit inside a cluster's box
        ControlGroup.allCases
            .filter { isShown($0) && frame(of: $0).insetBy(dx: -12, dy: -12).contains(point) }
            .min { frame(of: $0).width * frame(of: $0).height < frame(of: $1).width * frame(of: $1).height }
    }

    func placement(of group: ControlGroup) -> GroupPlacement {
        placements[group.rawValue] ?? GroupPlacement()
    }

    func setPlacement(_ placement: GroupPlacement, of group: ControlGroup) {
        placements[group.rawValue] = placement == GroupPlacement() ? nil : placement
        setNeedsLayout()
        layoutIfNeeded()
    }

    func resetPlacements() {
        placements = [:]
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// Moves and scales each group from its default place, kept on screen
    private func applyPlacements(in area: CGRect) {
        for group in ControlGroup.allCases {
            // single-button moves count only while Advanced touch › Move buttons one by one is on (off,
            // the editor shows the groups and couldn't undo them)
            if group.isSingleButton && !separateButtons { continue }
            var placement = self.placement(of: group)
            guard placement != GroupPlacement() else { continue }
            // the performance overlay moves but keeps its size (its text doesn't scale)
            if group == .hud { placement.scale = 1 }
            let members = views(of: group)
            let box = frame(of: group)
            let center = CGPoint(x: box.midX, y: box.midY)
            var moved = members.map { view -> CGRect in
                let f = view.frame
                return CGRect(x: center.x + (f.minX - center.x) * placement.scale + placement.dx * area.width,
                              y: center.y + (f.minY - center.y) * placement.scale + placement.dy * area.height,
                              width: f.width * placement.scale, height: f.height * placement.scale)
            }
            let newBox = moved.reduce(CGRect.null) { $0.union($1) }
            let shiftX = max(bounds.minX - newBox.minX, 0) + min(bounds.maxX - newBox.maxX, 0)
            let shiftY = max(bounds.minY - newBox.minY, 0) + min(bounds.maxY - newBox.maxY, 0)
            moved = moved.map { $0.offsetBy(dx: shiftX, dy: shiftY) }
            for (view, frame) in zip(members, moved) { view.frame = frame }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if inputHUD.active { inputHUD.place(in: self) }
        pausedBanner.frame = bounds
        if isPortrait {
            layoutPortrait()
            return
        }
        v3k_set_portrait_top(-1)
        let area = layoutArea
        let unit = min(max(min(area.width, area.height) * 0.13, 40), 64) * scale // button size

        // Shoulder buttons
        l.frame = CGRect(x: area.minX, y: area.minY, width: unit * 1.9, height: unit * 0.8)
        r.frame = CGRect(x: area.maxX - unit * 1.9, y: area.minY, width: unit * 1.9, height: unit * 0.8)
        l.layer.cornerRadius = unit * 0.4
        r.layer.cornerRadius = unit * 0.4

        // D-pad (left) and face buttons (right), vertically centred
        let clusterSize = unit * 3
        let clusterY = area.midY - clusterSize / 2 - unit * 0.4
        layoutDiamond(top: up, right: right, bottom: down, left: left,
                      in: CGRect(x: area.minX, y: clusterY, width: clusterSize, height: clusterSize), unit: unit)
        layoutDiamond(top: triangle, right: circle, bottom: cross, left: square,
                      in: CGRect(x: area.maxX - clusterSize, y: clusterY, width: clusterSize, height: clusterSize), unit: unit)

        // Sticks below the clusters, pulled towards the centre
        let stickSize = unit * 2
        leftStick.frame = CGRect(x: area.minX + clusterSize * 0.75, y: area.maxY - stickSize, width: stickSize, height: stickSize)
        rightStick.frame = CGRect(x: area.maxX - clusterSize * 0.75 - stickSize, y: area.maxY - stickSize, width: stickSize, height: stickSize)

        // Where a Vita has them: HOME (the PS button) in the bottom-left corner, SELECT and START side by
        // side in the bottom-right one, each outside its stick. Someone who had moved SELECT and START
        // keeps them where they put them (their move counts from the old place, bottom centre).
        let smallWidth = unit * 1.05, smallHeight = unit * 0.5
        let bottomY = area.maxY - smallHeight
        if keepsOldStartSelect {
            let oldWidth = unit * 1.4, oldHeight = unit * 0.55
            select.frame = CGRect(x: area.midX - oldWidth - 8, y: area.maxY - oldHeight, width: oldWidth, height: oldHeight)
            start.frame = CGRect(x: area.midX + 8, y: area.maxY - oldHeight, width: oldWidth, height: oldHeight)
        } else {
            start.frame = CGRect(x: area.maxX - smallWidth, y: bottomY, width: smallWidth, height: smallHeight)
            select.frame = CGRect(x: start.frame.minX - unit * 0.15 - smallWidth, y: bottomY, width: smallWidth, height: smallHeight)
        }
        home.frame = CGRect(x: area.minX + unit * 0.15, y: bottomY, width: smallWidth, height: smallHeight)

        // PS TV: L2 / R2 beside the shoulder buttons, L3 / R3 just inside the sticks at the bottom
        l2.frame = CGRect(x: l.frame.maxX + 8, y: area.minY, width: unit * 1.4, height: unit * 0.8)
        r2.frame = CGRect(x: r.frame.minX - 8 - unit * 1.4, y: area.minY, width: unit * 1.4, height: unit * 0.8)
        l3.frame = CGRect(x: leftStick.frame.maxX + unit * 0.2, y: area.maxY - unit * 0.6, width: unit * 1.1, height: unit * 0.6)
        r3.frame = CGRect(x: rightStick.frame.minX - unit * 1.3, y: area.maxY - unit * 0.6, width: unit * 1.1, height: unit * 0.6)

        // Macros: a column beside the face buttons, five to a column (slots 6 to 10 make a second
        // column further in). A macro's place comes from its own slot, so adding, removing or
        // reordering macros moves none of the others
        let macroSize = unit * 0.9
        func macroDefault(_ position: Int, perColumn: Int) -> CGRect {
            let columnHeight = CGFloat(perColumn) * macroSize + CGFloat(max(perColumn - 1, 0)) * macroSize * 0.13
            let column = CGFloat(perColumn > 0 ? position / perColumn : 0), row = CGFloat(perColumn > 0 ? position % perColumn : 0)
            return CGRect(x: area.maxX - clusterSize - unit * 0.25 - macroSize - column * macroSize * 1.13,
                          y: clusterY + clusterSize / 2 - columnHeight / 2 + row * macroSize * 1.13,
                          width: macroSize, height: macroSize)
        }
        for macro in macroButtons {
            macro.frame = macroDefault((macro.macro.slot ?? 1) - 1, perColumn: 5)
            macro.lookRadius = unit * 1.3
        }
        // A layout saved before macros had slots moved them from places that depended on how many
        // macros there were: once, its moves are made from the new places instead, so nothing jumps
        if let migrated = TouchLayout.migrateMacroSlotsOnce(portrait: false, { saved in
            let count = macroButtons.count
            let oldPerColumn = count > 5 ? (count + 1) / 2 : count
            for (index, macro) in macroButtons.enumerated() {
                guard let slot = macro.macro.slot, let group = ControlGroup.macro(slot: slot),
                      var placement = saved[group.rawValue] else { continue }
                let old = macroDefault(index, perColumn: oldPerColumn)
                placement.dx += (old.minX - macro.frame.minX) / max(area.width, 1)
                placement.dy += (old.minY - macro.frame.minY) / max(area.height, 1)
                saved[group.rawValue] = placement
            }
        }) {
            landscapePlacements = migrated
        }

        comfortNudge(unit: unit)

        if !hud.isHidden {
            let size = hud.sizeThatFits(bounds.size)
            // Below where the shoulder buttons start out at the top, above the screen edge at the bottom.
            // Worked out before the moves: moving L or R no longer drags it along, it has its own move
            // in Edit layout.
            let top = max(l.frame.maxY, r.frame.maxY) + 8
            let bottom = area.maxY - size.height
            let origin: CGPoint
            switch hud.corner {
            case 1: origin = CGPoint(x: area.maxX - size.width, y: top)
            case 2: origin = CGPoint(x: area.minX, y: bottom)
            case 3: origin = CGPoint(x: area.maxX - size.width, y: bottom)
            default: origin = CGPoint(x: area.minX, y: top)
            }
            hud.frame = CGRect(origin: origin, size: size)
            hudSize = size
        }

        applyPlacements(in: area)
        applyStickStyle(zones: stickZones(top: area.minY + unit))

        if let editor { bringSubviewToFront(editor); editor.refresh() }
    }

    /// The overlay's size when last laid out (its text changes twice a second; a new layout only when
    /// the size does)
    private var hudSize = CGSize.zero

    /// The performance overlay's text changed: lay out again only if its size did
    func hudContentChanged() {
        guard !hud.isHidden else { return }
        if hud.sizeThatFits(bounds.size) != hudSize { setNeedsLayout() }
    }

    /// Portrait mode: the game picture sits at the top (the renderer is told where) and the controls
    /// share the space below it. Same controls and groups as landscape, laid out for a tall screen.
    private func layoutPortrait() {
        let insets = safeAreaInsets
        let scaleFactor = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        v3k_set_portrait_top(Float(insets.top * scaleFactor))
        let gameBottom = insets.top + bounds.width * 544 / 960
        let area = bounds.inset(by: insets).insetBy(dx: 12, dy: 8)
        let controls = CGRect(x: area.minX, y: gameBottom + 10, width: area.width, height: max(area.maxY - gameBottom - 10, 120))
        portraitControlsArea = controls
        let unit = min(max(area.width * 0.15, 44), 70) * scale

        // Shoulder buttons along the top of the controls
        l.frame = CGRect(x: controls.minX, y: controls.minY, width: unit * 1.7, height: unit * 0.75)
        r.frame = CGRect(x: controls.maxX - unit * 1.7, y: controls.minY, width: unit * 1.7, height: unit * 0.75)
        // Along the bottom as on a Vita: HOME at the left, SELECT and START at the right (or where the player
        // had moved them, from the old place in the middle); d-pad and face buttons above, sticks between
        let smallWidth = unit * 1.15, smallHeight = unit * 0.5
        let bottomY = controls.maxY - smallHeight
        if keepsOldStartSelect {
            let oldWidth = unit * 1.4, oldHeight = unit * 0.55
            select.frame = CGRect(x: controls.midX - oldWidth - 8, y: controls.maxY - oldHeight, width: oldWidth, height: oldHeight)
            start.frame = CGRect(x: controls.midX + 8, y: controls.maxY - oldHeight, width: oldWidth, height: oldHeight)
        } else {
            start.frame = CGRect(x: controls.maxX - smallWidth, y: bottomY, width: smallWidth, height: smallHeight)
            select.frame = CGRect(x: start.frame.minX - 8 - smallWidth, y: bottomY, width: smallWidth, height: smallHeight)
        }
        home.frame = CGRect(x: controls.minX, y: bottomY, width: smallWidth, height: smallHeight)

        // PS TV: L2 / R2 under L / R (the clusters move down to make room), L3 / R3 in the bottom corners
        l2.frame = CGRect(x: controls.minX, y: l.frame.maxY + 4, width: unit * 1.7, height: unit * 0.6)
        r2.frame = CGRect(x: controls.maxX - unit * 1.7, y: r.frame.maxY + 4, width: unit * 1.7, height: unit * 0.6)
        l3.frame = CGRect(x: home.frame.maxX + 8, y: bottomY, width: unit * 1.0, height: smallHeight)
        r3.frame = CGRect(x: (keepsOldStartSelect ? controls.maxX : select.frame.minX - 8) - unit * 1.0, y: bottomY, width: unit * 1.0, height: smallHeight)
        let shouldersBottom = pstvActive ? l2.frame.maxY : l.frame.maxY

        let clusterSize = unit * 3
        let free = select.frame.minY - shouldersBottom
        let clusterY = shouldersBottom + max((free - clusterSize - unit * 1.9) / 3, 8)
        layoutDiamond(top: up, right: right, bottom: down, left: left,
                      in: CGRect(x: controls.minX, y: clusterY, width: clusterSize, height: clusterSize), unit: unit)
        layoutDiamond(top: triangle, right: circle, bottom: cross, left: square,
                      in: CGRect(x: controls.maxX - clusterSize, y: clusterY, width: clusterSize, height: clusterSize), unit: unit)

        let stickSize = unit * 1.9
        let stickY = min(clusterY + clusterSize + max((free - clusterSize - stickSize) / 3, 6), select.frame.minY - stickSize - 6)
        leftStick.frame = CGRect(x: controls.minX + unit * 0.6, y: stickY, width: stickSize, height: stickSize)
        rightStick.frame = CGRect(x: controls.maxX - unit * 0.6 - stickSize, y: stickY, width: stickSize, height: stickSize)

        // Macros: a row at the bottom of the game picture, from the right
        let macroSize = unit * 0.8
        // (5 to a row; 6 to 10 make a second row above)
        for macro in macroButtons {
            let position = (macro.macro.slot ?? 1) - 1
            let column = CGFloat(position % 5), row = CGFloat(position / 5)
            macro.frame = CGRect(x: controls.maxX - (column + 1) * macroSize - column * 8,
                                 y: gameBottom - macroSize - 8 - row * (macroSize + 8), width: macroSize, height: macroSize)
            macro.lookRadius = unit * 1.3
        }

        if !hud.isHidden {
            // Over the game picture, in the chosen corner (before the moves: it has its own)
            let size = hud.sizeThatFits(bounds.size)
            let left = area.minX, rightEdge = area.maxX - size.width
            let top = insets.top + 8, bottom = gameBottom - size.height - 8
            let origin: CGPoint
            switch hud.corner {
            case 1: origin = CGPoint(x: rightEdge, y: top)
            case 2: origin = CGPoint(x: left, y: bottom)
            case 3: origin = CGPoint(x: rightEdge, y: bottom)
            default: origin = CGPoint(x: left, y: top)
            }
            hud.frame = CGRect(origin: origin, size: size)
            hudSize = size
        }

        applyPlacements(in: controls)
        applyStickStyle(zones: stickZones(top: controls.minY + unit))
        if let editor { bringSubviewToFront(editor); editor.refresh() }
    }

    /// Screen halves: the two stick areas below `top`. Advanced touch can move the split between them and
    /// keep more of the top of the screen for the game's touchscreen (defaults: halves, nothing more)
    private func stickZones(top: CGFloat) -> (left: CGRect, right: CGRect) {
        let zoneTopY = max(top, bounds.minY + bounds.height * zoneTop)
        let height = max(bounds.maxY - zoneTopY, 0)
        let split = bounds.minX + bounds.width * zoneSplit
        return (CGRect(x: bounds.minX, y: zoneTopY, width: split - bounds.minX, height: height),
                CGRect(x: split, y: zoneTopY, width: bounds.maxX - split, height: height))
    }

    /// Floating sticks get a landing area around where they're drawn; screen halves make each half of
    /// the screen (below the top buttons) a stick. Fixed sticks, and every stick while the layout is
    /// being edited, stay as drawn.
    private func applyStickStyle(zones: (left: CGRect, right: CGRect)) {
        let style = editor == nil ? stickStyle : .fixed
        for (stick, zone) in [(leftStick, zones.left), (rightStick, zones.right)] {
            let drawn = stick.frame
            switch style {
            case .fixed:
                stick.configure(style: .fixed, stick: drawn)
            case .floating:
                stick.frame = drawn.insetBy(dx: -drawn.width * 0.6, dy: -drawn.width * 0.6).intersection(bounds)
                stick.configure(style: .floating, stick: drawn)
            case .zones:
                stick.frame = zone
                stick.configure(style: .zones, stick: drawn)
            }
        }
    }

    /// A little more comfortable in the hand: the sticks off the bottom edge (the thumb no longer curls
    /// down into the corner) and the D-pad and face buttons a few points in from the sides (clear of the
    /// rounded corners and case lips). Only controls the player hasn't moved: theirs stay exactly put.
    private func comfortNudge(unit: CGFloat) {
        let lift = unit * 0.22, inward = unit * 0.12
        if placement(of: .leftStick) == GroupPlacement() { leftStick.frame = leftStick.frame.offsetBy(dx: inward, dy: -lift) }
        if placement(of: .rightStick) == GroupPlacement() { rightStick.frame = rightStick.frame.offsetBy(dx: -inward, dy: -lift) }
        let untouched: ([ControlGroup]) -> Bool = { groups in groups.allSatisfy { self.placement(of: $0) == GroupPlacement() } }
        if untouched([.dpad, .dpadUp, .dpadDown, .dpadLeft, .dpadRight]) {
            for view in [up, down, left, right] { view.frame = view.frame.offsetBy(dx: inward, dy: 0) }
        }
        if untouched([.face, .triangle, .circle, .cross, .square, .macro1, .macro2, .macro3, .macro4,
                      .macro5, .macro6, .macro7, .macro8, .macro9, .macro10]) {
            for view in [triangle, circle, cross, square] { view.frame = view.frame.offsetBy(dx: -inward, dy: 0) }
            // the macro column beside them keeps its gap
            for macro in macroButtons { macro.frame = macro.frame.offsetBy(dx: -inward, dy: 0) }
        }
    }

    private func layoutDiamond(top: UIView, right: UIView, bottom: UIView, left: UIView, in rect: CGRect, unit: CGFloat) {
        top.frame = CGRect(x: rect.midX - unit / 2, y: rect.minY, width: unit, height: unit)
        bottom.frame = CGRect(x: rect.midX - unit / 2, y: rect.maxY - unit, width: unit, height: unit)
        left.frame = CGRect(x: rect.minX, y: rect.midY - unit / 2, width: unit, height: unit)
        right.frame = CGRect(x: rect.maxX - unit, y: rect.midY - unit / 2, width: unit, height: unit)
    }
}

/// Root of the controls window: landscape like the game, and transparent to touches it doesn't use
final class ControlsViewController: UIViewController {
    override func loadView() {
        view = ControlsOverlayView(frame: .zero) // the window sizes it (a foldable's displays differ)
    }

    /// New controls in place of the current ones, made from the settings as they are now
    func reloadControls() {
        guard let old = view as? ControlsOverlayView else { return }
        old.prepareForReplacement()
        let fresh = ControlsOverlayView(frame: old.frame)
        fresh.autoresizingMask = old.autoresizingMask
        old.superview?.insertSubview(fresh, aboveSubview: old)
        old.removeFromSuperview()
        view = fresh
        fresh.setNeedsLayout()
        fresh.layoutIfNeeded()
        if v3k_game_paused_by_user() { fresh.setUserPaused(true) }
    }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { PortraitMode.allowed ? [.landscape, .portrait] : .landscape }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
}

/// A window above the game's: touches that miss every control fall through to the game window
final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === rootViewController?.view, TVMode.active { return hit }
        return (hit === self || hit === rootViewController?.view) ? nil : hit
    }
}

/// The phone's own scene (role "application"). A connected TV has a scene of its own, so anything
/// meant for the phone (library, controls, the game window when not on the TV) must be put here
/// explicitly: "the first connected scene" can be the TV's.
@MainActor
enum PhoneScene {
    static func isExternal(_ scene: UIWindowScene) -> Bool {
        if #available(iOS 16.0, *) {
            if scene.session.role == .windowExternalDisplayNonInteractive { return true }
        }
        return scene.session.role.rawValue == "UIWindowSceneSessionRoleExternalDisplay"
    }

    static var current: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.session.role == .windowApplication }
            ?? scenes.first { !isExternal($0) && $0.screen === UIScreen.main }
            ?? scenes.first { !isExternal($0) }
    }

    static var external: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { isExternal($0) }
    }
}

/// TV mode (Settings, on by default): while a TV is connected (AirPlay / Screen Mirroring or a cable)
/// the game's window moves onto the TV's own scene, full screen, and the phone keeps only the controls
/// on black. Disconnecting brings the game back. The TV's scene comes from ios_platform.mm
/// (V3KExternalDisplaySceneDelegate); with TV mode off it gives the scene back so iOS mirrors the phone.
@MainActor
enum TVMode {
    nonisolated(unsafe) private(set) static var active = false
    private static weak var gameWindow: UIWindow?
    private static var observers: [NSObjectProtocol] = []

    private static var mirroringNoticeShown = false

    /// Inside LiveContainer (or a similar app container), the container's own app settings decide
    /// whether a TV gets a scene of its own
    private static var inContainer: Bool {
        ProcessInfo.processInfo.environment["LC_HOME_PATH"] != nil || Bundle.main.bundlePath.contains("/Documents/Applications/")
    }

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "v3k.tvMode") as? Bool ?? true
    }

    static func start(gameWindow window: UIWindow) {
        stop()
        gameWindow = window
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let roles = scenes.map { "\($0.session.role.rawValue.replacingOccurrences(of: "UIWindowSceneSessionRole", with: ""))\($0.screen === UIScreen.main ? "" : " (other screen)")" }
        v3k_log_ui("TV: TV mode \(enabled ? "on" : "off"), \(UIScreen.screens.count) screen(s), scenes: \(roles.joined(separator: ", "))")
        guard enabled else { return }
        let center = NotificationCenter.default
        let check: (Notification) -> Void = { _ in MainActor.assumeIsolated { update() } }
        observers = [
            center.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: .main, using: check),
            center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main, using: check),
            center.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main, using: check),
            center.addObserver(forName: UIScreen.didConnectNotification, object: nil, queue: .main, using: check),
            center.addObserver(forName: UIScreen.didDisconnectNotification, object: nil, queue: .main, using: check),
        ]
        update()
        // a TV scene can finish connecting a moment after the notifications
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { update() }
    }

    /// On the TV when it has a scene, otherwise on the phone
    private static func update() {
        guard gameWindow != nil else { return }
        if let scene = PhoneScene.external, scene.activationState != .unattached {
            if !active || gameWindow?.windowScene !== scene { enter(scene) }
        } else if active {
            leave()
        } else if UIScreen.screens.count > 1 {
            v3k_log_ui("TV: a second screen is connected but iOS gave it no scene of its own, so it mirrors the phone\(inContainer ? " (Hinoki runs inside an app container, whose settings decide this)" : "")")
            if !mirroringNoticeShown {
                mirroringNoticeShown = true
                let message = inContainer
                    ? "The TV only mirrors the phone inside LiveContainer: install Hinoki on its own for TV mode"
                    : "The TV only mirrors the phone: stop and restart Screen Mirroring for TV mode"
                (ControlsHost.window?.rootViewController?.view as? ControlsOverlayView)?.showToast(message)
            }
        }
    }

    /// The game is ending: forget the window (it is being destroyed), nothing to move back
    static func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        if active {
            setOverlay(tv: false)
            v3k_set_tv_mode(false)
            v3k_tv_placeholder(true)
        }
        active = false
        gameWindow = nil
    }

    private static func enter(_ scene: UIWindowScene) {
        guard let window = gameWindow else { return }
        let screen = scene.screen
        // Lower latency: the stream to the TV is encoded at the display's mode, so a 4K mode costs a
        // much bigger encode per frame than 1080p; prefer a mode no larger than 1080p when the TV offers one
        if let mode = screen.availableModes.filter({ $0.size.width <= 1920 && $0.size.height <= 1080 })
            .max(by: { $0.size.width * $0.size.height < $1.size.width * $1.size.height }),
            mode != screen.currentMode {
            screen.currentMode = mode
        }
        screen.overscanCompensation = .none
        v3k_tv_placeholder(false)
        window.windowScene = scene
        window.frame = scene.coordinateSpace.bounds
        // shown, not made key: the TV's scene takes no input, and keyboard events go to the key window
        window.isHidden = false
        window.setNeedsLayout()
        window.layoutIfNeeded()
        active = true
        v3k_set_tv_mode(true)
        PadPress.releaseAll()
        setOverlay(tv: true)
        v3k_log_ui("TV: the game moved to a \(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height)) display (mode \(Int(screen.currentMode?.size.width ?? 0))x\(Int(screen.currentMode?.size.height ?? 0))), the phone is the controller")
    }

    private static func leave() {
        guard active, let window = gameWindow else { return }
        if let phone = PhoneScene.current {
            window.windowScene = phone
            window.frame = phone.coordinateSpace.bounds
        }
        window.isHidden = false
        window.setNeedsLayout()
        window.layoutIfNeeded()
        active = false
        v3k_set_tv_mode(false)
        PadPress.releaseAll()
        setOverlay(tv: false)
        v3k_tv_placeholder(true)
        v3k_log_ui("TV: disconnected, the game is back on the phone")
    }

    private static func setOverlay(tv: Bool) {
        guard let overlayWindow = ControlsHost.window else { return }
        (overlayWindow.rootViewController?.view as? ControlsOverlayView)?.forwardsTouches = tv
        overlayWindow.rootViewController?.compatUpdateSupportedOrientations()
        if tv, let scene = overlayWindow.windowScene, scene.interfaceOrientation.isPortrait {
            scene.compatRequestOrientations(.landscape)
        }
    }
}

@MainActor
enum ControlsHost {
    static var window: UIWindow?

    static func attach(over gameWindow: UIWindow) {
        detach()
        // A press the old controls never saw end (they went away under the finger, as when a state
        // loads) would otherwise keep its button counted as held: every new press of it then did nothing
        PadPress.releaseAll()
        TouchMapping.load()
        // SDL creates its window on whichever scene is active: with a TV connected that can be the TV's.
        // The game starts on the phone; TV mode moves it if it should be on the TV
        if let window = gameWindow.windowScene, PhoneScene.isExternal(window), let phone = PhoneScene.current {
            gameWindow.windowScene = phone
            gameWindow.frame = phone.coordinateSpace.bounds
        }
        let overlay: PassthroughWindow
        if let scene = PhoneScene.current ?? gameWindow.windowScene {
            overlay = PassthroughWindow(windowScene: scene)
        } else {
            overlay = PassthroughWindow(frame: gameWindow.bounds)
        }
        overlay.windowLevel = gameWindow.windowLevel + 1
        overlay.backgroundColor = .clear
        overlay.rootViewController = ControlsViewController()
        overlay.isHidden = false // shown but not key: the game window keeps keyboard/gamepad focus
        window = overlay
        TVMode.start(gameWindow: gameWindow)
    }

    static func detach() {
        TVMode.stop()
        window?.isHidden = true
        window = nil
    }
}

// Called from C++ (main_ios.cpp) when the game window is created and destroyed
@_cdecl("v3k_controls_attach")
public func v3kControlsAttach(_ uiWindow: UnsafeMutableRawPointer?) {
    guard let uiWindow else { return }
    let window = Unmanaged<UIWindow>.fromOpaque(uiWindow).takeUnretainedValue()
    MainActor.assumeIsolated { ControlsHost.attach(over: window) }
}

@_cdecl("v3k_controls_detach")
public func v3kControlsDetach() {
    MainActor.assumeIsolated { ControlsHost.detach() }
}

/// Controller guide / PS button pressed in game
@_cdecl("v3k_controls_show_menu")
public func v3kControlsShowMenu() {
    MainActor.assumeIsolated {
        PadPress.releaseAll()
        (ControlsHost.window?.rootViewController?.view as? ControlsOverlayView)?.showMenu(fromController: true)
    }
}

/// Shown over the controls while the player rearranges them: drag a group to move it, pinch to
/// resize it. Done saves, Reset goes back to the default layout.
final class LayoutEditorView: UIView {
    private weak var overlay: ControlsOverlayView?
    private var outlines: [ControlGroup: CAShapeLayer] = [:]
    private let bar = UIStackView()
    private var activeGroup: ControlGroup?
    private var dragStart = CGPoint.zero
    private var placementAtStart = GroupPlacement()
    private var pinchGroup: ControlGroup?
    private var lastGroup: ControlGroup?
    private var scaleAtStart: CGFloat = 1
    private let grid = LayoutGrid.makeLayer()

    init(overlay: ControlsOverlayView) {
        self.overlay = overlay
        super.init(frame: .zero)
        backgroundColor = UIColor.black.withAlphaComponent(0.35)
        isMultipleTouchEnabled = true
        layer.addSublayer(grid)

        for group in ControlGroup.allCases {
            let outline = CAShapeLayer()
            outline.fillColor = UIColor.white.withAlphaComponent(0.06).cgColor
            outline.strokeColor = UIColor.white.withAlphaComponent(0.8).cgColor
            outline.lineDashPattern = [6, 4]
            outline.lineWidth = 1.5
            layer.addSublayer(outline)
            outlines[group] = outline
        }

        let hint = UILabel()
        hint.text = "Drag to move · pinch to resize"
        hint.font = .systemFont(ofSize: 13, weight: .medium)
        hint.textColor = UIColor.white.withAlphaComponent(0.9)
        let reset = makeButton("Reset", action: #selector(resetTapped), filled: false)
        let cancel = makeButton("Cancel", action: #selector(cancelTapped), filled: false)
        let done = makeButton("Done", action: #selector(doneTapped), filled: true)
        // Save the layout for this game only (it keeps its own; the others keep the shared one)
        forGame = TouchLayout.gameHasOwn(portrait: overlay.bounds.height > overlay.bounds.width)
        gameOnly.addTarget(self, action: #selector(gameOnlyTapped), for: .touchUpInside)
        updateGameOnly()
        gameOnly.isHidden = VitaSession.titleId == nil
        let gridButton = LayoutGrid.makeButton { [weak self] in self?.refresh() }
        // (no room for the hint upright)
        hint.isHidden = overlay.bounds.height > overlay.bounds.width
        [hint, gridButton, gameOnly, reset, cancel, done].forEach { bar.addArrangedSubview($0) }
        bar.axis = .horizontal
        bar.spacing = 10
        bar.alignment = .center
        bar.isLayoutMarginsRelativeArrangement = true
        bar.layoutMargins = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 6)
        bar.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        bar.layer.cornerRadius = 20
        addSubview(bar)

        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func makeButton(_ title: String, action: Selector, filled: Bool) -> UIButton {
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
        let size = bar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        bar.frame = CGRect(x: bounds.midX - size.width / 2, y: safeAreaInsets.top + 8, width: size.width, height: max(size.height, 40))
        grid.frame = bounds
        refresh()
    }

    func refresh() {
        guard let overlay else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grid.path = LayoutGrid.path(in: overlay.layoutArea)
        for (group, outline) in outlines {
            guard overlay.isShown(group) else {
                outline.path = nil
                continue
            }
            let box = overlay.frame(of: group).insetBy(dx: -6, dy: -6)
            outline.path = UIBezierPath(roundedRect: box, cornerRadius: 12).cgPath
            outline.strokeColor = (group == activeGroup || group == pinchGroup ? Theme.accentUIColor : UIColor.white.withAlphaComponent(0.8)).cgColor
        }
        CATransaction.commit()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeGroup == nil, let touch = touches.first, let overlay else { return }
        let point = touch.location(in: self)
        guard let group = overlay.group(at: point) else { return }
        activeGroup = group
        lastGroup = group
        dragStart = point
        placementAtStart = overlay.placement(of: group)
        refresh()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let group = activeGroup, pinchGroup == nil, let touch = touches.first, let overlay else { return }
        let point = touch.location(in: self)
        let area = overlay.layoutArea
        var placement = placementAtStart
        placement.dx += (point.x - dragStart.x) / max(area.width, 1)
        placement.dy += (point.y - dragStart.y) / max(area.height, 1)
        overlay.setPlacement(placement, of: group)
        snapToGrid(group)
        refresh()
    }

    /// With the grid on: the group's corner onto the grid
    private func snapToGrid(_ group: ControlGroup) {
        guard let overlay, LayoutGrid.size > 0 else { return }
        let area = overlay.layoutArea
        let offset = LayoutGrid.snapOffset(for: overlay.frame(of: group), in: area)
        guard offset != .zero else { return }
        var placement = overlay.placement(of: group)
        placement.dx += offset.x / max(area.width, 1)
        placement.dy += offset.y / max(area.height, 1)
        overlay.setPlacement(placement, of: group)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { endDrag() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { endDrag() }

    private func endDrag() {
        activeGroup = nil
        refresh()
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        guard let overlay else { return }
        switch recognizer.state {
        case .began:
            pinchGroup = overlay.group(at: recognizer.location(in: self)) ?? lastGroup
            if let pinchGroup { scaleAtStart = overlay.placement(of: pinchGroup).scale }
        case .changed:
            guard let pinchGroup else { return }
            var placement = overlay.placement(of: pinchGroup)
            placement.scale = min(max(scaleAtStart * recognizer.scale, 0.6), 1.8)
            overlay.setPlacement(placement, of: pinchGroup)
            // with the grid on: whole grid steps wide, the corner on the grid
            if LayoutGrid.size > 0, pinchGroup != .hud {
                placement.scale = min(max(LayoutGrid.snappedScale(width: overlay.frame(of: pinchGroup).width, scale: placement.scale), 0.6), 1.8)
                overlay.setPlacement(placement, of: pinchGroup)
                snapToGrid(pinchGroup)
            }
        default:
            pinchGroup = nil
            activeGroup = nil
        }
        refresh()
    }

    @objc private func resetTapped() {
        overlay?.resetPlacements()
        refresh()
    }

    private let gameOnly = UIButton(type: .system)
    private var forGame = false

    private func updateGameOnly() {
        var config = forGame ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        config.title = L("This game only")
        config.image = UIImage(systemName: forGame ? "checkmark.circle.fill" : "circle")
        config.imagePadding = 4
        config.cornerStyle = .capsule
        config.buttonSize = .small
        if forGame { config.baseBackgroundColor = Theme.accentUIColor }
        gameOnly.configuration = config
    }

    @objc private func gameOnlyTapped() {
        forGame.toggle()
        updateGameOnly()
        setNeedsLayout()
    }

    @objc private func cancelTapped() { overlay?.endEditing(save: false) }
    @objc private func doneTapped() { overlay?.endEditing(save: true, forGame: forGame) }
}

/// A short message over the game (from C++: screenshot saved, ...)
@_cdecl("v3k_controls_toast")
public func v3kControlsToast(_ message: UnsafePointer<CChar>?) {
    guard let message else { return }
    let text = String(cString: message)
    MainActor.assumeIsolated {
        (ControlsHost.window?.rootViewController?.view as? ControlsOverlayView)?.showToast(text)
    }
}

/// The renderer began building the effects (pipelines) of earlier sessions: said once, so the player
/// knows the stutters they hit last time are being taken care of
@_cdecl("v3k_pipeline_warmup_started")
public func v3kPipelineWarmupStarted(_ count: UInt32) {
    guard count >= 20 else { return }
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            let text = String(format: L("Getting %lld effects ready from your last sessions"), Int64(count))
            (ControlsHost.window?.rootViewController?.view as? ControlsOverlayView)?.showToast(text)
        }
    }
}

/// CADisplayLink keeps its target: this holds the controls view weakly so the view can go
private final class CursorLinkTarget: NSObject {
    weak var owner: ControlsOverlayView?
    init(owner: ControlsOverlayView) { self.owner = owner }
    @objc func tick() {
        MainActor.assumeIsolated { owner?.updateTouchCursor() }
    }
}

/// The controller touch cursor: a small ring with a soft shadow; filled while touching
final class TouchCursorView: UIView {
    static let finger: UInt64 = 0x48_49_4E_4F_4B_49_52_33 // one finger of its own
    private let ring = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        ring.frame = bounds
        ring.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3)).cgPath
        ring.lineWidth = 2
        ring.strokeColor = UIColor.white.cgColor
        ring.fillColor = UIColor.white.withAlphaComponent(0.12).cgColor
        ring.shadowColor = UIColor.black.cgColor
        ring.shadowOpacity = 0.45
        ring.shadowRadius = 3
        ring.shadowOffset = .zero
        layer.addSublayer(ring)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setPressed(_ pressed: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        ring.fillColor = UIColor.white.withAlphaComponent(pressed ? 0.55 : 0.12).cgColor
        ring.transform = pressed ? CATransform3DMakeScale(0.85, 0.85, 1) : CATransform3DIdentity
        CATransaction.commit()
    }
}
