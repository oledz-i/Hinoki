// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

// Extras for the on-screen PS Vita controls (TouchControls.swift): buttons held by more than one
// control at once, the stick styles (fixed, floating, screen zones), the touch reach around buttons,
// and macro buttons the player sets up (one button that holds several, optionally steering a stick
// while held: aim and look around with one thumb).

import GameController
import SwiftUI
import UIKit

// MARK: - Presses shared between controls

/// A button that two controls hold at once (a macro and the button itself) stays down until both let
/// go. Buttons are SDL gamepad buttons; L2/R2 are the trigger axes.
@MainActor
enum PadPress {
    private static var buttons: [Int32: Int] = [:]
    private static var triggers: [Int32: Int] = [:]

    static func button(_ button: Int32, _ pressed: Bool) {
        let count = max((buttons[button] ?? 0) + (pressed ? 1 : -1), 0)
        buttons[button] = count
        v3k_pad_set_button(button, count > 0)
    }

    static func trigger(_ axis: Int32, _ pressed: Bool) {
        let count = max((triggers[axis] ?? 0) + (pressed ? 1 : -1), 0)
        triggers[axis] = count
        v3k_pad_set_axis(axis, count > 0 ? 1 : 0)
    }

    /// Everything up (menu opened, controls hidden, game paused)
    static func releaseAll() {
        buttons.removeAll()
        triggers.removeAll()
        v3k_pad_release_all()
    }
}

/// The Vita's inputs a macro can hold
enum VitaInput: Int, CaseIterable, Codable, Identifiable {
    case cross, circle, square, triangle, l, r, up, down, left, right, start, select, l2, r2, l3, r3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .cross: "✕"
        case .circle: "○"
        case .square: "□"
        case .triangle: "△"
        case .l: "L"
        case .r: "R"
        case .up: "▲"
        case .down: "▼"
        case .left: "◀"
        case .right: "▶"
        case .start: "Start"
        case .select: "Select"
        case .l2: "L2"
        case .r2: "R2"
        case .l3: "L3"
        case .r3: "R3"
        }
    }

    /// L2, R2, L3 and R3 only reach the game in PS TV mode
    var pstvOnly: Bool { self == .l2 || self == .r2 || self == .l3 || self == .r3 }

    /// SDL gamepad button (before the player's mapping), or nil for the triggers
    private var sdlButton: Int32? {
        switch self {
        case .cross: 0
        case .circle: 1
        case .square: 2
        case .triangle: 3
        case .select: 4
        case .start: 6
        case .l3: 7
        case .r3: 8
        case .l: 9
        case .r: 10
        case .up: 11
        case .down: 12
        case .left: 13
        case .right: 14
        case .l2, .r2: nil
        }
    }

    @MainActor
    func send(_ pressed: Bool) {
        if let button = sdlButton {
            PadPress.button(TouchMapping.button(for: button), pressed)
        } else {
            PadPress.trigger(self == .l2 ? 4 : 5, pressed) // SDL left / right trigger
        }
    }
}

// MARK: - Settings

/// Settings › Controls › Sticks
enum StickStyle: String, CaseIterable, Identifiable {
    /// The sticks stay where they are drawn
    case fixed
    /// The stick starts wherever the thumb lands near it
    case floating
    /// No sticks drawn: the left and right halves of the screen are the sticks (drag from anywhere)
    case zones

    var id: String { rawValue }

    var name: String {
        switch self {
        case .fixed: "Fixed"
        case .floating: "Floating"
        case .zones: "Screen halves"
        }
    }

    static var current: StickStyle {
        StickStyle(rawValue: UserDefaults.standard.string(forKey: "v3k.touchStickStyle") ?? "") ?? .fixed
    }
}

/// Settings › Controls › Touch reach: how far outside a button a tap still presses it, as a share of
/// the button's size (the nearest button wins)
enum TouchReach: String, CaseIterable, Identifiable {
    case exact, larger, largest

    var id: String { rawValue }

    var name: String {
        switch self {
        case .exact: "On the button"
        case .larger: "Near the button"
        case .largest: "Generous"
        }
    }

    /// The same as the 3DS's Button touch area: a game's own touch screen sits right next to the
    /// buttons, and a wider reach took taps meant for it
    var share: CGFloat {
        switch self {
        case .exact: 0
        case .larger: 0.12
        case .largest: 0.25
        }
    }

    static var current: TouchReach {
        TouchReach(rawValue: UserDefaults.standard.string(forKey: "v3k.touchReach") ?? "") ?? .exact
    }
}

// MARK: - Advanced touch (Settings › Controls › Advanced touch)

/// Opt-in tuning for the sticks and macro buttons. Every default keeps the controls as they were.
enum TouchTuning {
    /// Which sticks turn like a mouse: they move only while the finger moves, by how fast it moves, and
    /// go back to neutral the moment it stops (no lifting needed). Macro buttons that steer a stick
    /// follow the stick they steer.
    enum MouseLook: String, CaseIterable, Identifiable {
        case off, rightStick, bothSticks
        var id: String { rawValue }
        var name: String {
            switch self {
            case .off: "Off"
            case .rightStick: "Right stick (camera)"
            case .bothSticks: "Both sticks"
            }
        }
    }

    private static let defaults = UserDefaults.standard

    static var mouseLook: MouseLook {
        MouseLook(rawValue: defaults.string(forKey: "v3k.touchMouseLook") ?? "") ?? .off
    }

    /// Mouse-style turning speed (1 = a 900 pt/s swipe is a full stick push)
    static var mouseSensitivity: CGFloat {
        CGFloat(defaults.object(forKey: "v3k.touchMouseSensitivity") as? Double ?? 1)
    }

    /// 0: turning follows finger speed one to one. Up to 1: slow drags turn finely, fast ones much more
    static var mouseAcceleration: CGFloat {
        CGFloat(defaults.object(forKey: "v3k.touchMouseAcceleration") as? Double ?? 0)
    }

    /// Share of a stick push the smallest movement already gives (0: none). Games ignore a small push
    /// (their dead zone): with this, aiming answers from the first millimetre of a drag
    static var deadZoneSkip: CGFloat {
        CGFloat(defaults.object(forKey: "v3k.touchDeadZoneSkip") as? Double ?? 0)
    }

    /// Screen-halves sticks: where the left stick's area ends (share of the width) and how much of the
    /// top of the screen stays for the game's touchscreen (share of the height)
    static var zoneSplit: CGFloat {
        CGFloat(defaults.object(forKey: "v3k.touchZoneSplit") as? Double ?? 0.5)
    }

    static var zoneTop: CGFloat {
        CGFloat(defaults.object(forKey: "v3k.touchZoneTop") as? Double ?? 0)
    }

    /// The layout editor moves each d-pad, face, Start and Select button on its own
    static var separateButtons: Bool {
        defaults.bool(forKey: "v3k.touchSeparateButtons")
    }

    static func usesMouse(rightStick: Bool) -> Bool {
        switch mouseLook {
        case .off: false
        case .rightStick: rightStick
        case .bothSticks: true
        }
    }

    /// A touch stick push with the dead zone, then the dead-zone skip applied (see StickShape). The
    /// settings are read once and kept (this runs on every finger movement).
    @MainActor static func shaped(_ x: CGFloat, _ y: CGFloat, skip: CGFloat? = nil, dead: CGFloat? = nil, square: Bool = false) -> (CGFloat, CGFloat) {
        let tuned = StickZones.current
        return StickShape.shaped(x, y, skip: skip ?? tuned.touchSkip, dead: dead ?? tuned.touchDead, square: square)
    }
}

/// Stick dead zones (Settings › Controls › Sticks): for controllers' sticks (a worn stick that drifts on its
/// own is ignored inside the dead zone; "full push at" reaches the edge sooner) and the touch sticks.
/// Shared by PS Vita and 3DS games. Kept in memory and read again when a setting changes, so the
/// per-frame input code never touches UserDefaults.
struct StickZones {
    var leftDead: CGFloat = 0
    var rightDead: CGFloat = 0
    var fullPush: CGFloat = 1
    var touchDead: CGFloat = 0
    var touchSkip: CGFloat = 0

    static let leftKey = "v3k.padDeadZoneLeft", rightKey = "v3k.padDeadZoneRight", fullKey = "v3k.padFullPush"
    static let touchKey = "v3k.touchStickDeadZone"

    @MainActor private static var cached: StickZones?
    @MainActor private static var observer: NSObjectProtocol?

    @MainActor static var current: StickZones {
        if let cached { return cached }
        let fresh = read()
        cached = fresh
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in
                DispatchQueue.main.async { cached = nil }
            }
        }
        return fresh
    }

    private static func read() -> StickZones {
        let d = UserDefaults.standard
        func value(_ key: String, _ fallback: Double, _ low: Double, _ high: Double) -> CGFloat {
            CGFloat(min(max(d.object(forKey: key) as? Double ?? fallback, low), high))
        }
        return StickZones(leftDead: value(leftKey, 0, 0, 0.5), rightDead: value(rightKey, 0, 0, 0.5),
                          fullPush: value(fullKey, 1, 0.5, 1), touchDead: value(touchKey, 0, 0, 0.4),
                          touchSkip: value("v3k.touchDeadZoneSkip", 0, 0, 0.4))
    }

    /// A controller stick's position with a round dead zone: nothing inside it, then the rest of the
    /// travel spread from zero to a full push at fullPush (direction kept)
    static func apply(_ x: CGFloat, _ y: CGFloat, dead: CGFloat, full: CGFloat) -> (CGFloat, CGFloat) {
        let length = sqrt(x * x + y * y)
        guard length > 0.0001, length > dead else { return (0, 0) }
        if dead <= 0 && full >= 1 { return (x, y) }
        let span = max(full - dead, 0.05)
        let out = min((length - dead) / span, 1)
        return (x / length * out, y / length * out)
    }
}

/// A stick steered like a mouse: the push follows how fast the finger moves, and drops to neutral as
/// soon as it stops moving (the finger can stay down)
@MainActor
final class MouseLookStick {
    private let send: (CGFloat, CGFloat) -> Void
    private var last: CGPoint?
    private var lastTime: TimeInterval = 0
    private var value = CGVector.zero
    private var stop: DispatchWorkItem?
    private let sensitivity: CGFloat
    private let acceleration = min(max(TouchTuning.mouseAcceleration, 0), 1)
    private let skip = TouchTuning.deadZoneSkip
    /// The push now (the on-screen knob shows it)
    private(set) var current = CGVector.zero

    /// sensitivity: a macro's own (otherwise Advanced touch's)
    init(sensitivity: CGFloat? = nil, send: @escaping (CGFloat, CGFloat) -> Void) {
        self.send = send
        self.sensitivity = max(sensitivity ?? TouchTuning.mouseSensitivity, 0.1)
    }

    func begin(at point: CGPoint, time: TimeInterval) {
        last = point
        lastTime = time
        value = .zero
        output(.zero)
    }

    func move(to point: CGPoint, time: TimeInterval) {
        guard let previous = last else {
            begin(at: point, time: time)
            return
        }
        // A resting finger still reports sub-point jitter: below this it counts as still (the stop timer
        // brings the stick back), and the movement adds up until it is real
        let travel = hypot(point.x - previous.x, point.y - previous.y)
        guard travel >= 0.75 else { return }
        // touches come every 8-16 ms; a longer gap means the finger had stopped
        let dt = min(max(time - lastTime, 1.0 / 240), 0.05)
        last = point
        lastTime = time
        let fullSpeed = 900 / sensitivity // points per second for a full push
        var vx = (point.x - previous.x) / dt / fullSpeed
        var vy = (point.y - previous.y) / dt / fullSpeed
        let speed = sqrt(vx * vx + vy * vy)
        if speed > 0.0001, acceleration > 0 {
            let curved = pow(min(speed, 4), 1 + acceleration)
            vx *= curved / speed
            vy *= curved / speed
        }
        // a little smoothing: touch samples are uneven
        value = CGVector(dx: value.dx * 0.35 + vx * 0.65, dy: value.dy * 0.35 + vy * 0.65)
        output(value)
        // no movement for a moment: back to neutral, the finger's spot is the new centre
        stop?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.value = .zero
            self.output(.zero)
        }
        stop = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    func end() {
        stop?.cancel()
        stop = nil
        last = nil
        value = .zero
        output(.zero)
    }

    private func output(_ push: CGVector) {
        let (x, y) = TouchTuning.shaped(push.dx, push.dy, skip: skip, dead: 0)
        current = CGVector(dx: x, dy: y)
        send(x, y)
    }
}

// MARK: - Macro buttons

struct TouchMacro: Codable, Identifiable, Equatable {
    enum Look: Int, Codable, CaseIterable, Identifiable {
        case none, rightStick, leftStick
        var id: Int { rawValue }
        var name: String {
            switch self {
            case .none: "Nothing"
            case .rightStick: "Right stick (camera)"
            case .leftStick: "Left stick"
            }
        }
    }

    var id = UUID()
    var name = "M1"
    var inputs: [VitaInput] = []
    /// A tap turns it on, the next tap off (otherwise held while touched)
    var toggle = false
    /// Dragging the finger while it is held steers this stick
    var look: Look = .none
    /// Also touches the game's screen here while held (0...1 across the game picture). Optional so
    /// macros saved before it existed still load
    var touchX: Double?
    var touchY: Double?
    /// Its own steering for the stick it drags instead of the Advanced touch settings (optional: macros
    /// saved before it existed follow those)
    var ownSteering: Bool?
    var steeringMouse: Bool?
    var steeringSensitivity: Double?
    /// Its place among the ten macro buttons of the layout (1...10). Where it is drawn and the moves Edit
    /// layout saved for it belong to it, not to its place in the list: adding, removing or reordering
    /// macros used to hand one macro's spot and size to another. Optional: macros saved before it get
    /// the slot of their place in the list, which is what their layout meant then.
    var slot: Int?

    /// Mouse-style turning for the stick it drags (its own choice, or Advanced touch's)
    var steersLikeMouse: Bool {
        if ownSteering == true { return steeringMouse == true }
        return look != .none && TouchTuning.usesMouse(rightStick: look == .rightStick)
    }

    /// Its own sensitivity, if it has one
    var ownSensitivity: CGFloat? {
        ownSteering == true ? CGFloat(min(max(steeringSensitivity ?? 1, 0.25), 6)) : nil
    }

    var touchPoint: CGPoint? {
        get {
            guard let touchX, let touchY else { return nil }
            return CGPoint(x: touchX, y: touchY)
        }
        set {
            touchX = newValue.map { Double(min(max($0.x, 0), 1)) }
            touchY = newValue.map { Double(min(max($0.y, 0), 1)) }
        }
    }

    static let limit = 10
    private static let key = "v3k.touchMacros"
    /// A game's own list (it then ignores the shared one)
    private static func gameKey(_ titleId: String) -> String { key + ".game." + titleId }

    private static func decode(_ key: String) -> [TouchMacro]? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let macros = try? JSONDecoder().decode([TouchMacro].self, from: data) else { return nil }
        return withSlots(Array(macros.prefix(limit)))
    }

    /// Every macro with a slot of its own: those without one (or sharing one) get the first free slot,
    /// in list order
    static func withSlots(_ macros: [TouchMacro]) -> [TouchMacro] {
        var taken = Set<Int>()
        var result = macros
        // first, the ones that already have a slot keep it (the first of any two sharing one)
        var keeps = [Bool](repeating: false, count: macros.count)
        for (index, macro) in macros.enumerated() {
            if let slot = macro.slot, (1...limit).contains(slot), !taken.contains(slot) {
                taken.insert(slot)
                keeps[index] = true
            }
        }
        for index in result.indices where !keeps[index] {
            let free = (1...limit).first { !taken.contains($0) } ?? 1
            result[index].slot = free
            taken.insert(free)
        }
        return result
    }

    /// The slot a new macro gets
    static func nextSlot(in macros: [TouchMacro]) -> Int {
        let taken = Set(macros.compactMap(\.slot))
        return (1...limit).first { !taken.contains($0) } ?? macros.count + 1
    }

    /// Whether this game has macros of its own
    static func gameHasOwn(_ titleId: String?) -> Bool {
        guard let titleId, !titleId.isEmpty else { return false }
        return UserDefaults.standard.data(forKey: gameKey(titleId)) != nil
    }

    /// The macros a game uses: its own if it has them, otherwise the shared ones (no game: the shared ones)
    static func load(for titleId: String? = nil) -> [TouchMacro] {
        if gameHasOwn(titleId), let titleId, let own = decode(gameKey(titleId)) { return own }
        return decode(key) ?? []
    }

    /// Saves the game's own list when it has one, otherwise the shared list
    static func save(_ macros: [TouchMacro], for titleId: String? = nil) {
        guard let data = try? JSONEncoder().encode(Array(macros.prefix(limit))) else { return }
        if gameHasOwn(titleId), let titleId {
            UserDefaults.standard.set(data, forKey: gameKey(titleId))
        } else {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// Gives a game its own list (starting as a copy of the shared one) or takes it away (back to the shared one)
    static func setGameHasOwn(_ own: Bool, for titleId: String) {
        if own {
            guard !gameHasOwn(titleId) else { return }
            let data = (try? JSONEncoder().encode(decode(key) ?? [])) ?? Data("[]".utf8)
            UserDefaults.standard.set(data, forKey: gameKey(titleId))
        } else {
            UserDefaults.standard.removeObject(forKey: gameKey(titleId))
        }
    }

    /// What it does, in a few words (settings list)
    var summary: String {
        var text = inputs.isEmpty ? (touchPoint == nil ? "No buttons" : "Touch only") : inputs.map(\.title).joined(separator: " + ")
        if toggle { text += " · toggle" }
        if let point = touchPoint { text += " · touch \(Int(point.x * 100))%, \(Int(point.y * 100))%" }
        if look != .none { text += " · drag: \(look == .rightStick ? "camera" : "left stick")" }
        return text
    }
}

/// A macro on screen: holds its buttons while touched (or until tapped again), and steers a stick when
/// the finger drags
final class MacroButtonView: UIView {
    let macro: TouchMacro
    private let label = UILabel()
    private var touch: UITouch?
    private var origin = CGPoint.zero
    private var latched = false
    private var baseFill = UIColor.black.withAlphaComponent(0.62)
    private var pressedFill = UIColor.white.withAlphaComponent(0.45)
    private let haptics = UserDefaults.standard.object(forKey: "v3k.touchHaptics") as? Bool ?? true
    private let feedback = UIImpactFeedbackGenerator(style: .medium)
    /// Finger travel for a full stick push
    var lookRadius: CGFloat = 60
    /// Advanced touch › mouse-style turning, for the stick this macro steers
    private lazy var mouse: MouseLookStick? = {
        guard macro.look != .none, macro.steersLikeMouse else { return nil }
        return MouseLookStick(sensitivity: macro.ownSensitivity) { [weak self] x, y in self?.steer(x, y) }
    }()
    /// A finger id of its own for the touch it places on the game's screen
    private lazy var touchFinger: UInt64 = 0x4D41_4352_4F00 | UInt64(UInt(bitPattern: macro.id.hashValue) & 0xFF)
    private var touching = false

    init(macro: TouchMacro, tint: UIColor) {
        self.macro = macro
        super.init(frame: .zero)
        isMultipleTouchEnabled = false
        label.text = macro.name
        label.font = .systemFont(ofSize: 14, weight: .heavy)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        label.textAlignment = .center
        label.textColor = tint
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 0.7
        label.layer.shadowRadius = 2
        label.layer.shadowOffset = .zero
        addSubview(label)
        backgroundColor = baseFill
        pressedFill = Theme.accentUIColor.withAlphaComponent(0.6)
        layer.borderWidth = 1.5
        layer.borderColor = Theme.accentUIColor.withAlphaComponent(0.8).cgColor
        accessibilityLabel = "Macro \(macro.name)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 4, dy: 2)
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    private var holding = false

    private func hold(_ on: Bool) {
        guard on != holding else { return }
        holding = on
        for input in macro.inputs { input.send(on) }
        if let point = macro.touchPoint, on != touching {
            touching = on
            v3k_touch_inject_game(on ? 0 : 2, touchFinger, Float(point.x), Float(point.y))
        }
        backgroundColor = on ? pressedFill : baseFill
        if on && haptics { feedback.impactOccurred() }
    }

    private func steer(_ x: CGFloat, _ y: CGFloat) {
        switch macro.look {
        case .none: return
        case .rightStick:
            v3k_pad_set_axis(2, Float(x))
            v3k_pad_set_axis(3, Float(y))
        case .leftStick:
            v3k_pad_set_axis(0, Float(x))
            v3k_pad_set_axis(1, Float(y))
        }
    }

    /// Lets go of everything (controls hidden, menu opened)
    func releaseIfHeld() {
        latched = false
        hold(false)
        if touch != nil {
            mouse?.end()
            steer(0, 0)
        }
        touch = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touch == nil, let first = touches.first else { return }
        touch = first
        origin = first.location(in: superview)
        mouse?.begin(at: origin, time: first.timestamp)
        if macro.toggle {
            latched.toggle()
            hold(latched)
        } else {
            hold(true)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch), macro.look != .none else { return }
        let point = touch.location(in: superview)
        if let mouse {
            mouse.move(to: point, time: touch.timestamp)
            return
        }
        // tracked from where the finger landed (on the button itself); Advanced touch › dead-zone skip
        // makes the first millimetres count
        // a macro's own sensitivity: a shorter drag for a full push
        let radius = lookRadius / (macro.ownSensitivity ?? 1)
        let (dx, dy) = TouchTuning.shaped((point.x - origin.x) / radius, (point.y - origin.y) / radius)
        steer(dx, dy)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        self.touch = nil
        if macro.look != .none {
            mouse?.end()
            steer(0, 0)
        }
        if !macro.toggle { hold(false) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { touchesEnded(touches, with: event) }
}

// MARK: - Settings › Controls › Macro buttons

struct MacroButtonsView: View {
    /// A game's macros (from its settings or in game); nil: the shared list every other game uses
    var titleId: String?
    var gameName: String?
    @State private var macros: [TouchMacro]
    @State private var ownList: Bool

    init(titleId: String? = nil, gameName: String? = nil) {
        self.titleId = titleId
        self.gameName = gameName
        _macros = State(initialValue: TouchMacro.load(for: titleId))
        _ownList = State(initialValue: TouchMacro.gameHasOwn(titleId))
    }

    var body: some View {
        Form {
            if let titleId {
                Section {
                    Toggle("Macros for this game only", isOn: Binding(get: { ownList }, set: { on in
                        TouchMacro.setGameHasOwn(on, for: titleId)
                        ownList = on
                        macros = TouchMacro.load(for: titleId)
                    }))
                } header: {
                    if let gameName { Text(verbatim: gameName) }
                } footer: {
                    Text(ownList ? "This game has its own macro buttons. Turn this off to go back to the ones every game shares (this game's own are removed)."
                         : "This game uses the macro buttons every game shares. Turn this on to give it its own, starting from a copy of those.")
                }
            }
            Section {
                ForEach($macros) { $macro in
                    NavigationLink {
                        MacroEditorView(macro: $macro)
                    } label: {
                        HStack(spacing: 12) {
                            Text(macro.name)
                                .font(.system(size: 13, weight: .heavy))
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(Color.black.opacity(0.75)))
                                .overlay(Circle().stroke(Theme.accent, lineWidth: 1.5))
                                .foregroundStyle(.white)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(macro.inputs.isEmpty && macro.touchPoint == nil ? "Not set up yet"
                                     : macro.inputs.isEmpty ? "Touches the screen" : "Holds \(macro.inputs.map(\.title).joined(separator: " + "))")
                                Text(macro.summary).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete { macros.remove(atOffsets: $0) }
                .onMove { macros.move(fromOffsets: $0, toOffset: $1) }
                if macros.count < TouchMacro.limit {
                    Button {
                        let slot = TouchMacro.nextSlot(in: macros)
                        macros.append(TouchMacro(name: "M\(slot)", slot: slot))
                    } label: {
                        Label("Add a macro button", systemImage: "plus.circle.fill")
                    }
                    Button {
                        macros.append(TouchMacro(name: "AIM", inputs: [.l], look: .rightStick, slot: TouchMacro.nextSlot(in: macros)))
                    } label: {
                        Label("Add \"aim and look\" (holds L, drag to turn the camera)", systemImage: "scope")
                    }
                }
            } footer: {
                Text("Up to ten buttons that hold several Vita buttons at once. One can also steer a stick while you hold it: hold to aim and drag the same finger to look around. They appear on screen the next time a game starts; move and resize them with Edit layout in the quick menu (HOME).")
            }
        }
        .navigationTitle("Macro buttons")
        .toolbar { if !macros.isEmpty { EditButton() } }
        .onValueChange(of: macros) { _, updated in
            // every macro keeps a slot of its own (macros from older versions get theirs here)
            let slotted = TouchMacro.withSlots(updated)
            if slotted != updated {
                macros = slotted
                return
            }
            TouchMacro.save(updated, for: titleId)
        }
    }
}

struct MacroEditorView: View {
    @Binding var macro: TouchMacro

    var body: some View {
        Form {
            Section {
                TextField("Label", text: Binding(get: { macro.name }, set: { macro.name = String($0.prefix(4)) }))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
            } header: {
                Text("Label")
            } footer: {
                Text("Up to four letters, shown on the button.")
            }
            Section {
                ForEach(VitaInput.allCases) { input in
                    Button {
                        if let index = macro.inputs.firstIndex(of: input) {
                            macro.inputs.remove(at: index)
                        } else {
                            macro.inputs.append(input)
                        }
                    } label: {
                        HStack {
                            Text(input.title).foregroundStyle(.primary)
                            if input.pstvOnly {
                                Text("PS TV mode").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if macro.inputs.contains(input) {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            }
                        }
                    }
                }
            } header: {
                Text("Buttons it holds")
            }
            Section {
                Toggle("Tap to turn on, tap again to turn off", isOn: $macro.toggle)
                Picker("Dragging while held moves", selection: $macro.look) {
                    ForEach(TouchMacro.Look.allCases) { look in
                        Text(look.name).tag(look)
                    }
                }
            } footer: {
                Text("Example for shooters: hold L and set dragging to the right stick. Press to aim, and slide the same thumb to look around while aiming.")
            }
            if macro.look != .none {
                Section {
                    Toggle("Own stick settings", isOn: Binding(get: { macro.ownSteering == true }, set: { on in
                        macro.ownSteering = on
                        if on && macro.steeringSensitivity == nil {
                            // starts from the settings it followed until now
                            macro.steeringMouse = TouchTuning.usesMouse(rightStick: macro.look == .rightStick)
                            macro.steeringSensitivity = Double(TouchTuning.mouseSensitivity)
                        }
                    }))
                    if macro.ownSteering == true {
                        Picker("Steering", selection: Binding(get: { macro.steeringMouse == true }, set: { macro.steeringMouse = $0 })) {
                            Text("Mouse-style").tag(true)
                            Text("Like a stick").tag(false)
                        }
                        VStack(alignment: .leading) {
                            let value = macro.steeringSensitivity ?? 1
                            Text("Sensitivity: \(value, specifier: "%.2f")×")
                            Slider(value: Binding(get: { macro.steeringSensitivity ?? 1 }, set: { macro.steeringSensitivity = $0 }), in: 0.25...6, step: 0.05)
                        }
                    }
                } footer: {
                    Text("Off: dragging with this macro follows Advanced touch, like the stick. On: this macro steers its own way, for example faster turning while aiming than when just looking around.")
                }
            }
            Section {
                Toggle("Touch the game's screen", isOn: Binding(get: { macro.touchPoint != nil },
                                                                set: { macro.touchPoint = $0 ? CGPoint(x: 0.5, y: 0.5) : nil }))
                if let point = macro.touchPoint {
                    TouchSpotPicker(point: Binding(get: { point }, set: { macro.touchPoint = $0 }))
                        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                }
            } footer: {
                Text("While the macro is held, the game feels a finger on this spot of its touchscreen: for corner taps and other touch controls, even with screen-halves sticks. Tap or drag in the box to place it.")
            }
        }
        .navigationTitle(macro.name.isEmpty ? "Macro" : macro.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The Vita's screen in small: tap or drag to place the spot a macro touches
struct TouchSpotPicker: View {
    @Binding var point: CGPoint

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.85))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.accent.opacity(0.6), lineWidth: 1))
                // thirds, to aim at corners and edges
                Path { path in
                    for i in 1...2 {
                        let x = size.width * CGFloat(i) / 3, y = size.height * CGFloat(i) / 3
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
                Circle()
                    .fill(Theme.accent)
                    .overlay(Circle().stroke(.white, lineWidth: 2))
                    .frame(width: 22, height: 22)
                    .position(x: point.x * size.width, y: point.y * size.height)
                Text("\(Int(point.x * 960)), \(Int(point.y * 544))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(6)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                point = CGPoint(x: min(max(value.location.x / max(size.width, 1), 0), 1),
                                y: min(max(value.location.y / max(size.height, 1), 0), 1))
            })
        }
        .aspectRatio(960.0 / 544.0, contentMode: .fit)
        .accessibilityLabel("Touch spot")
    }
}

// MARK: - Settings › Controls › Advanced touch

struct AdvancedTouchView: View {
    /// Opened from the quick menu in game: macros are here too, and the changes apply on Done
    var inGame = false
    @AppStorage("v3k.touchMouseLook") private var mouseLook = TouchTuning.MouseLook.off.rawValue
    @AppStorage("v3k.touchMouseSensitivity") private var sensitivity = 1.0
    @AppStorage("v3k.touchMouseAcceleration") private var acceleration = 0.0
    @AppStorage("v3k.touchDeadZoneSkip") private var deadZoneSkip = 0.0
    @AppStorage("v3k.touchZoneSplit") private var zoneSplit = 0.5
    @AppStorage("v3k.touchZoneTop") private var zoneTop = 0.0
    @AppStorage("v3k.touchSeparateButtons") private var separateButtons = false

    var body: some View {
        Form {
            if inGame {
                Section {
                    NavigationLink {
                        MacroButtonsView(titleId: VitaSession.titleId)
                    } label: {
                        Label("Macro buttons", systemImage: "square.grid.2x2")
                    }
                    NavigationLink {
                        StickDeadZoneView()
                    } label: {
                        Label("Stick dead zones", systemImage: "dot.circle.and.hand.point.up.left.fill")
                    }
                }
            }
            Section {
                Picker("Mouse-style turning", selection: $mouseLook) {
                    ForEach(TouchTuning.MouseLook.allCases) { mode in
                        Text(LocalizedStringKey(mode.name)).tag(mode.rawValue)
                    }
                }
                if mouseLook != TouchTuning.MouseLook.off.rawValue {
                    VStack(alignment: .leading) {
                        Text("Sensitivity: \(sensitivity, specifier: "%.2f")×")
                        Slider(value: $sensitivity, in: 0.25...6, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        Text("Acceleration: \(Int(acceleration * 100))%")
                        Slider(value: $acceleration, in: 0...1, step: 0.05)
                    }
                }
            } header: {
                Text("Camera")
            } footer: {
                Text("Like a mouse: the stick moves only while your finger moves, by how fast it moves, and the camera stops the moment your finger stops, without lifting it. Aim macros follow the stick they steer. Acceleration makes slow drags finer and fast ones turn further.")
            }
            Section {
                VStack(alignment: .leading) {
                    if deadZoneSkip == 0 {
                        Text("Skip the game's dead zone: off")
                    } else {
                        Text("Skip the game's dead zone: \(Int(deadZoneSkip * 100))%")
                    }
                    Slider(value: $deadZoneSkip, in: 0...0.4, step: 0.05)
                }
            } footer: {
                Text("Games ignore a small stick push. With this, the smallest drag already pushes the stick this far, so aiming answers from the first millimetre (also with aim macros). Around 20% suits most games; too much makes small moves jumpy.")
            }
            Section {
                VStack(alignment: .leading) {
                    Text("Left stick area: \(Int(zoneSplit * 100))% of the width")
                    Slider(value: $zoneSplit, in: 0.25...0.75, step: 0.05)
                }
                VStack(alignment: .leading) {
                    if zoneTop == 0 {
                        Text("Top kept for the touchscreen: only the buttons' row")
                    } else {
                        Text("Top kept for the touchscreen: \(Int(zoneTop * 100))% of the height")
                    }
                    Slider(value: $zoneTop, in: 0...0.6, step: 0.05)
                }
            } header: {
                Text("Screen-halves sticks")
            } footer: {
                Text("Where the left and right stick areas meet, and how much of the top of the screen still touches the game's touchscreen. Only with Sticks set to Screen halves.")
            }
            Section {
                Toggle("Move buttons one by one", isOn: $separateButtons)
            } footer: {
                Text("Edit control layout moves and resizes each d-pad, face, Start and Select button on its own instead of as a group. Where you already moved a group, the buttons start from there.")
            }
            Section {
                Button("Back to the defaults", role: .destructive) {
                    mouseLook = TouchTuning.MouseLook.off.rawValue
                    sensitivity = 1
                    acceleration = 0
                    deadZoneSkip = 0
                    zoneSplit = 0.5
                    zoneTop = 0
                    separateButtons = false
                }
            } footer: {
                if inGame {
                    Text("Changes apply to the game when you tap Done.")
                } else {
                    Text("Changes take effect the next time a game starts.")
                }
            }
        }
        .navigationTitle("Advanced touch")
    }
}

/// Advanced touch and the macro buttons over a running game (quick menu › Touch settings): the game
/// stays paused, and Done puts the controls back with the new settings
struct InGameTouchSettingsView: View {
    let done: () -> Void

    var body: some View {
        CompatNavigationStack {
            AdvancedTouchView(inGame: true)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: done)
                    }
                }
        }
        .interactiveDismissDisabled()
    }

    /// The sheet to present; closed is called once it has gone
    @MainActor
    static func controller(closed: @escaping () -> Void) -> UIViewController {
        let sheet = UIHostingController(rootView: InGameTouchSettingsView(done: {}))
        sheet.rootView = InGameTouchSettingsView(done: { [weak sheet] in
            guard let sheet else { return }
            sheet.dismiss(animated: true, completion: closed)
        })
        sheet.modalPresentationStyle = .formSheet
        sheet.overrideUserInterfaceStyle = .dark
        return sheet
    }
}

// MARK: - Settings › Controls › Stick dead zones

/// Dead zones for controllers' sticks and the touch sticks, with a live view of what the controller's
/// sticks send so a drifting stick can be tuned out on the spot. Shared by PS Vita and 3DS games.
struct StickDeadZoneView: View {
    /// Opened over a running game: Done closes it
    var done: (() -> Void)? = nil
    @AppStorage(StickZones.leftKey) private var leftDead = 0.0
    @AppStorage(StickZones.rightKey) private var rightDead = 0.0
    @AppStorage(StickZones.fullKey) private var fullPush = 1.0
    @AppStorage(StickZones.touchKey) private var touchDead = 0.0

    var body: some View {
        Form {
            Section {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                    StickTester(left: leftDead, right: rightDead, full: fullPush)
                }
                .frame(height: 150)
                .listRowBackground(Color.clear)
            } footer: {
                Text("Your controller's sticks, live: the faint dot is where the stick really is, the bright one what the game gets. The inner ring is the dead zone, the outer one where a full push starts.")
            }
            Section {
                slider("Left stick dead zone", value: $leftDead, range: 0...0.5)
                slider("Right stick dead zone", value: $rightDead, range: 0...0.5)
                VStack(alignment: .leading) {
                    Text(verbatim: L("Full push at") + ": \(Int((fullPush * 100).rounded()))%")
                    Slider(value: $fullPush, in: 0.5...1, step: 0.05)
                }
            } header: {
                Text("Controller")
            } footer: {
                Text("A stick that drifts or moves the camera on its own: raise its dead zone until the bright dot stays in the middle when you let go (around 10–15% for a worn stick). Full push at under 100% gives a full push before the stick reaches the edge, for sticks that never quite get there.")
            }
            Section {
                slider("Touch stick dead zone", value: $touchDead, range: 0...0.4)
            } header: {
                Text("Touch sticks")
            } footer: {
                Text("A small drag from the middle of a touch stick does nothing, so a resting thumb doesn't walk your character. Off by default.")
            }
            Section {
                Button("Back to the defaults", role: .destructive) {
                    leftDead = 0
                    rightDead = 0
                    fullPush = 1
                    touchDead = 0
                }
            } footer: {
                Text("For PS Vita and 3DS games. Changes apply right away, also during a game.")
            }
        }
        .navigationTitle("Stick dead zones")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if let done {
                    Button("Done", action: done)
                }
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: L(title) + ": " + (value.wrappedValue == 0 ? L("Off") : "\(Int((value.wrappedValue * 100).rounded()))%"))
            Slider(value: value, in: range, step: 0.01)
        }
    }

    /// Over a running game (3DS quick menu): a sheet with Done
    @MainActor
    static func sheet(closed: @escaping () -> Void) -> UIViewController {
        let sheet = UIHostingController(rootView: AnyView(EmptyView()))
        sheet.rootView = AnyView(CompatNavigationStack {
            StickDeadZoneView(done: { [weak sheet] in sheet?.dismiss(animated: true, completion: closed) })
        })
        sheet.modalPresentationStyle = .formSheet
        sheet.overrideUserInterfaceStyle = .dark
        sheet.isModalInPresentation = true
        return sheet
    }
}

/// Two circles showing a controller's sticks: raw (faint) and after the dead zones (bright)
private struct StickTester: View {
    let left: Double
    let right: Double
    let full: Double

    var body: some View {
        let pad = GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad
        HStack(spacing: 24) {
            stick(pad.map { CGPoint(x: CGFloat($0.leftThumbstick.xAxis.value), y: CGFloat($0.leftThumbstick.yAxis.value)) },
                  dead: left, label: "Left")
            stick(pad.map { CGPoint(x: CGFloat($0.rightThumbstick.xAxis.value), y: CGFloat($0.rightThumbstick.yAxis.value)) },
                  dead: right, label: "Right")
        }
        .frame(maxWidth: .infinity)
        .overlay {
            if pad == nil {
                Text("Connect a controller to see its sticks here.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func stick(_ raw: CGPoint?, dead: Double, label: LocalizedStringKey) -> some View {
        let size: CGFloat = 120
        let r = size / 2
        let point = raw ?? .zero
        let (sx, sy) = StickZones.apply(point.x, point.y, dead: CGFloat(dead), full: CGFloat(full))
        return VStack(spacing: 4) {
            ZStack {
                Circle().fill(Color.primary.opacity(0.06))
                Circle().stroke(Color.primary.opacity(0.3), lineWidth: 1)
                Circle().stroke(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .frame(width: size * CGFloat(full), height: size * CGFloat(full))
                Circle().fill(Color.red.opacity(0.18))
                    .frame(width: max(size * CGFloat(dead), 1), height: max(size * CGFloat(dead), 1))
                Circle().fill(Color.primary.opacity(0.3)).frame(width: 10, height: 10)
                    .offset(x: point.x * r, y: -point.y * r)
                Circle().fill(Color.accentColor).frame(width: 14, height: 14)
                    .offset(x: sx * r, y: -sy * r)
            }
            .frame(width: size, height: size)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Snap to grid (both systems' layout editors)

/// Edit layout's grid: moving a control snaps its corner to the grid, resizing snaps its width to
/// whole grid steps. The size is the player's (Off, or 8 to 48 points), the same for both systems.
@MainActor
enum LayoutGrid {
    static let sizes = [0, 8, 12, 16, 24, 32, 48]
    private static let key = "hinoki.layoutGrid"

    static var size: CGFloat {
        get { CGFloat(UserDefaults.standard.integer(forKey: key)) }
        set { UserDefaults.standard.set(Int(newValue), forKey: key) }
    }

    /// How far a frame has to move for its top-left corner to sit on the grid (counted from the area's corner)
    static func snapOffset(for frame: CGRect, in area: CGRect) -> CGPoint {
        let g = size
        guard g > 0, !frame.isNull, !frame.isEmpty else { return .zero }
        let x = frame.minX - area.minX, y = frame.minY - area.minY
        return CGPoint(x: (x / g).rounded() * g - x, y: (y / g).rounded() * g - y)
    }

    /// The scale that makes a group's width a whole number of grid steps (width: its width at `scale`)
    static func snappedScale(width: CGFloat, scale: CGFloat) -> CGFloat {
        let g = size
        guard g > 0, width > 0, scale > 0 else { return scale }
        let base = width / scale
        let snapped = max((width / g).rounded() * g, g)
        return snapped / base
    }

    /// The grid's lines over the area
    static func path(in area: CGRect) -> CGPath? {
        let g = size
        guard g > 0, !area.isEmpty else { return nil }
        let path = UIBezierPath()
        var x = area.minX
        while x <= area.maxX + 0.5 {
            path.move(to: CGPoint(x: x, y: area.minY))
            path.addLine(to: CGPoint(x: x, y: area.maxY))
            x += g
        }
        var y = area.minY
        while y <= area.maxY + 0.5 {
            path.move(to: CGPoint(x: area.minX, y: y))
            path.addLine(to: CGPoint(x: area.maxX, y: y))
            y += g
        }
        return path.cgPath
    }

    static func makeLayer() -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.strokeColor = UIColor.white.withAlphaComponent(0.13).cgColor
        layer.lineWidth = 0.5
        layer.fillColor = nil
        return layer
    }

    private static func title() -> String {
        L("Grid") + ": " + (size > 0 ? "\(Int(size))" : L("Off"))
    }

    /// The editor bar's Grid button: a menu of sizes. changed runs after a new size is picked.
    static func makeButton(changed: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.cornerStyle = .capsule
        config.buttonSize = .small
        config.image = UIImage(systemName: "grid")
        config.imagePadding = 4
        config.title = title()
        let button = UIButton(configuration: config)
        func menu() -> UIMenu {
            UIMenu(title: L("Snap to grid"), children: sizes.map { value in
                UIAction(title: value == 0 ? L("Off") : "\(value) pt", state: Int(size) == value ? .on : .off) { [weak button] _ in
                    size = CGFloat(value)
                    button?.configuration?.title = title()
                    button?.menu = menu()
                    changed()
                }
            })
        }
        button.menu = menu()
        button.showsMenuAsPrimaryAction = true
        return button
    }
}
