// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI
import UIKit

/// What the in-game performance overlay shows, and where (Settings › Performance overlay)
enum HUDSettings {
    struct Item: Identifiable {
        let key: String
        let title: String
        let detail: String
        let defaultOn: Bool
        var id: String { key }
    }

    static let items: [Item] = [
        Item(key: "fps", title: "Frame rate", detail: "Frames per second", defaultOn: true),
        Item(key: "frametime", title: "Frame time", detail: "Milliseconds per frame", defaultOn: true),
        Item(key: "presentation", title: "Presentation stalls", detail: "Skipped screen submissions and time spent waiting to present, per second", defaultOn: false),
        Item(key: "minmax", title: "Min / average / max FPS", detail: "Over the last seconds", defaultOn: false),
        Item(key: "cpu", title: "CPU use", detail: "Share of all CPU cores the emulator uses", defaultOn: true),
        Item(key: "memory", title: "Memory", detail: "Used, and left before iOS would close the app; with RAM helpers on, what they lend", defaultOn: true),
        Item(key: "thermal", title: "Thermal state", detail: "As reported by iOS: Normal, Fair, Serious, Critical", defaultOn: true),
        Item(key: "battery", title: "Battery", detail: "Level and charging", defaultOn: true),
        Item(key: "resolution", title: "Resolution", detail: "Internal rendering resolution", defaultOn: false),
        Item(key: "shaders", title: "New shaders", detail: "Shaders compiled recently (stutter source)", defaultOn: false),
    ]

    static let positions = ["Top left", "Top right", "Bottom left", "Bottom right"]
    static let sizes = ["Small", "Medium", "Large"]

    static var enabled: Bool { UserDefaults.standard.object(forKey: "v3k.hud.enabled") as? Bool ?? false }
    static func isOn(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: "v3k.hud.\(key)") as? Bool ?? items.first { $0.key == key }?.defaultOn ?? false
    }
    static var position: Int { UserDefaults.standard.object(forKey: "v3k.hud.position") as? Int ?? 0 }
    static var size: Int { UserDefaults.standard.object(forKey: "v3k.hud.size") as? Int ?? 1 }
    static var backgroundOpacity: Double { UserDefaults.standard.object(forKey: "v3k.hud.opacity") as? Double ?? 0.35 }
}

private struct PerfSample: Decodable {
    var fps: Int = 0
    var avgFps: Int = 0
    var minFps: Int = 0
    var maxFps: Int = 0
    var frameMs: Int = 0
    var cpu: Double = 0
    var memoryUsed: UInt64 = 0
    var memoryAvailable: UInt64 = 0
    var resolutionScale: Double = 1
    var width: Int = 960
    var height: Int = 544
    var shadersCompiled: Int = 0
}

/// A small glass pill above the game: the frame rate first, the rest smaller and dimmer under it, an
/// icon for each value instead of a label, colour only when something needs a look. It never takes touches.
final class PerformanceHUDView: UIView {
    private let label = UILabel()
    private let glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private var timer: Timer?
    private var helperUse: UInt64 = 0
    private var helperUseCheckedAt = Date.distantPast
    private var batteryStart: (level: Float, time: TimeInterval)?
    // frame generation: in-between frames counted at the last update
    private var presentedCount = v3k_presented_frame_count()
    private var generatedCount = v3k_frame_generation_count()
    private var generatedAt = ProcessInfo.processInfo.systemUptime
    private var unevenCount = v3k_uneven_frame_count()
    private var skippedCount = v3k_skipped_frame_count()
    private var presentationWait = v3k_presentation_wait_ns()
    private let history = GameHitchHistory()
    let benchmark = GameSceneBenchmark()
    private var recordAfter = 0.0
    let corner = HUDSettings.position
    private let fontSize: CGFloat = [9.5, 11, 13.5][min(max(HUDSettings.size, 0), 2)]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        glass.isUserInteractionEnabled = false
        glass.clipsToBounds = true
        glass.layer.cornerCurve = .continuous
        // the opacity setting now sets how much glass shows (0.35, the default, is a light frost)
        glass.alpha = CGFloat(min(max(HUDSettings.backgroundOpacity * 1.6 + 0.25, 0.2), 1))
        glass.layer.borderWidth = 0.5
        glass.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        addSubview(glass)
        label.numberOfLines = 0
        label.textColor = .white
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 0.55
        label.layer.shadowRadius = 1
        label.layer.shadowOffset = .zero
        addSubview(label)
        alpha = 0.92
        isHidden = true
    }

    /// Shown and updating, or hidden and idle (the game menu can turn it on and off mid-game)
    private(set) var active = false

    func setActive(_ active: Bool) {
        self.active = active
        timer?.invalidate()
        timer = nil
        isHidden = !active
        UIDevice.current.isBatteryMonitoringEnabled = HUDSettings.isOn("battery")
        update()
        timer = Timer.scheduledTimer(withTimeInterval: active ? 0.5 : 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { timer?.invalidate() }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text = label.sizeThatFits(CGSize(width: 420, height: 400))
        return CGSize(width: ceil(text.width) + 20, height: ceil(text.height) + 9)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        // a capsule for one line, a rounded card for two
        glass.layer.cornerRadius = min(bounds.height / 2, 12)
        label.frame = bounds.insetBy(dx: 10, dy: 4.5)
    }

    /// The overlay redraws twice a second: its few icons are drawn once and kept
    private var symbolCache: [String: UIImage] = [:]

    private func symbolImage(_ symbol: String, color: UIColor, size: CGFloat) -> UIImage? {
        let key = "\(symbol)|\(color.hashValue)|\(size)"
        if let cached = symbolCache[key] { return cached }
        let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 0.82, weight: .semibold))?
            .withTintColor(color.withAlphaComponent(0.8), renderingMode: .alwaysOriginal)
        if let image, symbolCache.count < 64 { symbolCache[key] = image }
        return image
    }

    /// A value with its icon, e.g. a gauge and "30"
    private func segment(_ symbol: String, _ value: String, color: UIColor = .white, size: CGFloat, weight: UIFont.Weight) -> NSAttributedString {
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        let out = NSMutableAttributedString()
        if let image = symbolImage(symbol, color: color, size: size) {
            let attachment = NSTextAttachment(image: image)
            attachment.bounds = CGRect(x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
            out.append(NSAttributedString(attachment: attachment))
            out.append(NSAttributedString(string: " ", attributes: [.font: font]))
        }
        out.append(NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color]))
        return out
    }

    func hitchReport(title: String, id: String, close: @escaping () -> Void) -> UIViewController {
        let settings = takeString(v3k_game_settings_json(id)) ?? "{}"
        return history.controller(title: title, id: id, settings: settings, close: close)
    }

    private func update() {
        guard let json = takeString(v3k_perf_json()),
              let data = json.data(using: .utf8),
              let sample = try? JSONDecoder().decode(PerfSample.self, from: data) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let seconds = max(now - generatedAt, 0.001)
        let count = v3k_frame_generation_count()
        let presented = v3k_presented_frame_count()
        let uneven = v3k_uneven_frame_count()
        let skipped = v3k_skipped_frame_count()
        let wait = v3k_presentation_wait_ns()
        let skipsPerSecond = Double(skipped >= skippedCount ? skipped - skippedCount : 0) / seconds
        let waitMsPerSecond = Double(wait >= presentationWait ? wait - presentationWait : 0) / seconds / 1_000_000
        skippedCount = skipped
        presentationWait = wait
        let outputFPS = Int((Double(presented >= presentedCount ? presented - presentedCount : 0) / seconds).rounded())
        let generatedFPS = Int((Double(count >= generatedCount ? count - generatedCount : 0) / seconds).rounded())
        let irregular = uneven >= unevenCount ? uneven - unevenCount : 0
        let peak = Double(v3k_take_longest_frame_gap_us()) / 1000
        presentedCount = presented
        generatedCount = count
        unevenCount = uneven
        generatedAt = now

        if sample.fps > 0 && now >= recordAfter {
            history.add(json)
            let pacing = String(format: "%.1f skipped/s, %.0f ms/s waiting", skipsPerSecond, waitMsPerSecond)
            history.add("Output \(outputFPS) FPS, generated \(generatedFPS) FPS, uneven \(irregular), peak present gap \(peak.formatted()) ms, \(pacing)")
            benchmark.sample(fps: Double(sample.fps), outputFPS: Double(outputFPS), gap: peak, memory: sample.memoryUsed, skips: skipsPerSecond, shaders: sample.shadersCompiled)
            recordAfter = now + 0.9
        }
        guard active else { return }
        let big = fontSize * 1.18
        let small = fontSize
        let dim = UIColor.white.withAlphaComponent(0.72)
        var primary: [NSAttributedString] = []
        var secondary: [NSAttributedString] = []
        if HUDSettings.isOn("fps") {
            let color: UIColor = sample.fps >= 28 ? .white : sample.fps >= 20 ? .systemYellow : .systemOrange
            primary.append(segment("gauge.with.dots.needle.67percent", "\(sample.fps) FPS", color: color, size: big, weight: .bold))
            if generatedFPS > 0 || (v3k_frame_generation_enabled() && outputFPS > 0) {
                // what reaches the screen with frame generation (the in-between frames in it)
                primary.append(segment("sparkles", "\(outputFPS) (+\(generatedFPS))", color: UIColor.systemTeal, size: small, weight: .semibold))
            }
        }
        // Game speed: shown whenever it isn't 100% (slow motion or fast forward is on)
        let speed = Int(v3k_game_speed())
        if speed > 0 && speed != 100 {
            primary.append(segment(speed > 100 ? "forward.fill" : "tortoise.fill", "\(speed)%", color: .systemYellow, size: small, weight: .semibold))
        }
        if HUDSettings.isOn("frametime") {
            primary.append(segment("timer", "\(sample.frameMs) ms", color: dim, size: small, weight: .medium))
            if outputFPS > 0, irregular > 0 || peak > 50 {
                primary.append(segment("waveform.path", String(format: "%.0f ms · %llu", peak, irregular), color: .systemYellow, size: small, weight: .medium))
            }
        }
        if HUDSettings.isOn("presentation") {
            let color: UIColor = skipsPerSecond >= 1 ? .systemYellow : dim
            secondary.append(segment("hourglass", String(format: L("%.0f ms/s · %.1f skipped/s"), waitMsPerSecond, skipsPerSecond),
                                     color: color, size: small, weight: .medium))
        }
        if HUDSettings.isOn("minmax") {
            secondary.append(segment("chart.bar.fill", "\(sample.minFps)/\(sample.avgFps)/\(sample.maxFps)", color: dim, size: small, weight: .medium))
        }
        if HUDSettings.isOn("cpu") {
            let cores = Double(max(ProcessInfo.processInfo.activeProcessorCount, 1))
            secondary.append(segment("cpu", "\(Int((sample.cpu / cores).rounded()))%", color: dim, size: small, weight: .medium))
        }
        if HUDSettings.isOn("memory") {
            let used = ByteCountFormatter.string(fromByteCount: Int64(sample.memoryUsed), countStyle: .memory)
            let free = ByteCountFormatter.string(fromByteCount: Int64(sample.memoryAvailable), countStyle: .memory)
            let low = sample.memoryAvailable < 600_000_000
            secondary.append(segment("memorychip", low ? "\(used) · \(free) " + L("left") : used, color: low ? .systemOrange : dim, size: small, weight: .medium))
            // RAM helpers: what they carry of the game's memory right now (Settings › Memory)
            if v3k_ram_helpers_enabled() {
                let lent = v3k_ram_helpers_backed()
                if lent > 0 {
                    // Counting the touched pages walks the memory map: every 2 seconds is plenty
                    if Date().timeIntervalSince(helperUseCheckedAt) > 2 {
                        helperUse = v3k_ram_helpers_in_use()
                        helperUseCheckedAt = Date()
                    }
                    let usedText = ByteCountFormatter.string(fromByteCount: Int64(helperUse), countStyle: .memory)
                    let alive = v3k_ram_helpers_live()
                    secondary.append(segment("arrow.left.arrow.right", "\(alive)× \(usedText)", color: alive > 0 ? dim : .systemYellow, size: small, weight: .medium))
                } else {
                    secondary.append(segment("arrow.left.arrow.right", L("Off"), color: .systemOrange, size: small, weight: .medium))
                }
            }
        }
        if HUDSettings.isOn("thermal") {
            // only when it matters: a normal phone says nothing
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: break
            case .fair: secondary.append(segment("thermometer.medium", L("Fair"), color: .systemYellow, size: small, weight: .medium))
            case .serious: secondary.append(segment("thermometer.high", L("Serious"), color: .systemOrange, size: small, weight: .semibold))
            case .critical: secondary.append(segment("thermometer.sun.fill", L("Critical"), color: .systemRed, size: small, weight: .bold))
            @unknown default: break
            }
        }
        if HUDSettings.isOn("battery") {
            let device = UIDevice.current
            if device.batteryLevel >= 0 {
                let charging = device.batteryState == .charging || device.batteryState == .full
                let level = device.batteryLevel
                let now = ProcessInfo.processInfo.systemUptime
                // Drain per hour and time left, measured from the moment it was last unplugged (after 3 minutes)
                if charging || batteryStart == nil || level > (batteryStart?.level ?? 0) { batteryStart = charging ? nil : (level, now) }
                var drain = ""
                if let start = batteryStart, now - start.time > 180, start.level - level > 0.005 {
                    let perHour = Double(start.level - level) / ((now - start.time) / 3600)
                    let left = Double(level) / perHour
                    drain = " · \(Int(left))h\(String(format: "%02d", Int(left * 60) % 60))"
                }
                let symbol = charging ? "battery.100percent.bolt" : level > 0.5 ? "battery.75percent" : level > 0.2 ? "battery.25percent" : "battery.0percent"
                secondary.append(segment(symbol, "\(Int(level * 100))%\(drain)", color: drain.isEmpty || level > 0.2 ? dim : .systemOrange, size: small, weight: .medium))
            }
        }
        if HUDSettings.isOn("resolution") {
            secondary.append(segment("viewfinder", "\(sample.width)×\(sample.height)", color: dim, size: small, weight: .medium))
        }
        if HUDSettings.isOn("shaders") && sample.shadersCompiled > 0 {
            secondary.append(segment("hammer.fill", "\(sample.shadersCompiled)", color: .systemYellow, size: small, weight: .medium))
        }

        let text = NSMutableAttributedString()
        func join(_ parts: [NSAttributedString], size: CGFloat) {
            for (index, part) in parts.enumerated() {
                if index > 0 { text.append(NSAttributedString(string: "   ", attributes: [.font: UIFont.systemFont(ofSize: size)])) }
                text.append(part)
            }
        }
        join(primary, size: big)
        if !primary.isEmpty && !secondary.isEmpty { text.append(NSAttributedString(string: "\n", attributes: [.font: UIFont.systemFont(ofSize: 3)])) }
        join(secondary, size: small)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 1
        style.alignment = corner % 2 == 1 ? .right : .left
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))

        label.attributedText = text
        let wasHidden = isHidden
        isHidden = text.length == 0
        // The controls lay themselves out again only when the overlay's size changed (it used to be the
        // whole overlay, every half second)
        if let controls = superview as? ControlsOverlayView, wasHidden == isHidden {
            controls.hudContentChanged()
        } else {
            superview?.setNeedsLayout()
        }
    }
}


/// A short rolling buffer kept in memory. Sharing always starts from a preview.
@MainActor
final class GameHitchHistory {
    private var entries: [String] = []
    private let start = ProcessInfo.processInfo.systemUptime

    func add(_ sample: String) {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        entries.append(String(format: "+%.1fs  %@", elapsed, sample))
        if entries.count > 60 { entries.removeFirst() }
    }

    func controller(title: String, id: String, settings: String, close: @escaping () -> Void) -> UIViewController {
        let device = takeString(v3k_perf_device_json()) ?? "{}"
        let report = ([
            "Hinoki hitch report · \(SaveStates.build)",
            "\(title) (\(id))",
            "iOS \(UIDevice.current.systemVersion) · thermal \(ProcessInfo.processInfo.thermalState.rawValue)",
            "Memory \(device)",
            "Settings \(settings)",
        ] + entries).joined(separator: "\n")
        let host = UIHostingController(rootView: HitchReportPreview(report: report, done: {}))
        host.rootView = HitchReportPreview(report: report) { [weak host] in
            host?.dismiss(animated: true, completion: close)
        }
        host.modalPresentationStyle = .overFullScreen
        return host
    }
}

private struct HitchReportPreview: View {
    let report: String
    let done: () -> Void

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                Text(report)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .background(.background)
            .navigationTitle("Hitch report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done", action: done) }
                ToolbarItem(placement: .primaryAction) { CompatShareLink(item: report) }
            }
        }
    }
}

/// Controller state and the most recent touch, visible in system screen recordings.
final class GameInputHUD: UILabel {
    static let vitaButtons: [(UInt32, String)] = [
        (0x01, "Select"), (0x02, "L3"), (0x04, "R3"), (0x08, "Start"),
        (0x10, "↑"), (0x20, "→"), (0x40, "↓"), (0x80, "←"),
        (0x100, "L"), (0x200, "R"), (0x400, "L1"), (0x800, "R1"),
        (0x1000, "△"), (0x2000, "○"), (0x4000, "×"), (0x8000, "□"),
    ]
    static let n3dsButtons: [(UInt32, String)] = [
        (1, "A"), (2, "B"), (4, "X"), (8, "Y"), (16, "↑"), (32, "↓"), (64, "←"), (128, "→"),
        (256, "L"), (512, "R"), (1024, "Start"), (2048, "Select"), (4096, "ZL"), (8192, "ZR"),
    ]
    private var lastActivity = 0.0
    var touch: CGPoint?
    var active = false {
        didSet {
            isHidden = !active
            text = active ? L("Inputs") : nil
            touch = nil
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        textAlignment = .center
        textColor = .white
        backgroundColor = UIColor.black.withAlphaComponent(0.7)
        layer.cornerRadius = 8
        clipsToBounds = true
        adjustsFontSizeToFitWidth = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func place(in view: UIView) {
        let width = max(0, min(340, view.bounds.width - 24))
        frame = CGRect(x: (view.bounds.width - width) / 2, y: view.safeAreaInsets.top + 6, width: width, height: 24)
    }

    func update(buttons: UInt32, left: CGPoint, right: CGPoint, names: [(UInt32, String)]) {
        guard active else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var values = names.compactMap { buttons & $0.0 == 0 ? nil : $0.1 }
        for (name, point) in [("L", left), ("R", right)] where hypot(point.x, point.y) > 0.15 {
            values.append("\(name) \(Int(point.x * 100)),\(Int(point.y * 100))")
        }
        if let touch { values.append("Touch \(Int(touch.x)),\(Int(touch.y))") }
        if !values.isEmpty {
            lastActivity = now
            let next = values.joined(separator: "  ·  ")
            if text != next { text = next }
        } else if now - lastActivity > 0.65 {
            let idle = L("Inputs")
            if text != idle { text = idle }
        }
    }

    func updateVita() {
        let packed = v3k_input_overlay_pad()
        let value = v3k_input_overlay_touch()
        touch = value == 0 ? nil : CGPoint(x: Int((value - 1) / 101), y: Int((value - 1) % 101))
        func axis(_ shift: Int) -> CGFloat {
            packed == 0 ? 0 : (CGFloat((packed >> shift) & 255) - 128) / 128
        }
        update(buttons: UInt32(truncatingIfNeeded: packed), left: CGPoint(x: axis(32), y: axis(40)),
               right: CGPoint(x: axis(48), y: axis(56)), names: Self.vitaButtons)
    }
}

@MainActor
final class GameSceneBenchmark {
    private var destination: String?
    private var historyKey = ""
    private var setup = ""
    private var readings: [SceneRun.Reading] = []
    private var samples: [Double] = []
    private var outputs: [Double] = []
    private var lastSampleAt = 0.0
    private var largestGap = 0.0
    private var peakMemory: UInt64 = 0
    private var highestThermal = 0
    private var finish: (() -> Void)?

    var isRunning: Bool { destination != nil }

    static func key(titleId: String, is3DS: Bool, profile: GamePerformanceProfile) -> String {
        "hinoki.benchmark.\(is3DS ? "3ds" : "vita").\(titleId).\(profile.rawValue)"
    }

    func start(titleId: String, is3DS: Bool, profile: GamePerformanceProfile, finish: @escaping () -> Void) {
        cancel()
        destination = Self.key(titleId: titleId, is3DS: is3DS, profile: profile)
        historyKey = SceneRun.key(titleId, is3DS)
        let backend = is3DS ? ((N3DSSettings.sessionUsesMetal ?? (N3DSSettings.effective("graphics_api") == "3")) ? "Metal" : "Vulkan") : (ProcessInfo.processInfo.environment["V3K_RENDERER"] ?? Renderer.effective(for: titleId)).capitalized
        let fg = is3DS ? N3DSSettings.effective("frame_generation") != "0" : v3k_frame_generation_enabled()
        setup = [backend, profile.title, fg ? "FG on" : "FG off"].joined(separator: " · ")
        highestThermal = ProcessInfo.processInfo.thermalState.rawValue
        self.finish = finish
    }

    func cancel() {
        destination = nil
        readings.removeAll(keepingCapacity: true)
        samples.removeAll(keepingCapacity: true)
        outputs.removeAll(keepingCapacity: true)
        lastSampleAt = 0
        largestGap = 0
        peakMemory = 0
        finish = nil
    }

    func sample(fps: Double, outputFPS: Double? = nil, gap: Double, memory: UInt64, skips: Double? = nil, shaders: Int? = nil) {
        guard let destination else { return }
        guard UIApplication.shared.applicationState == .active else { cancel(); return }
        let now = ProcessInfo.processInfo.systemUptime
        if lastSampleAt > 0 && now - lastSampleAt > 2.5 { cancel(); return }
        guard fps.isFinite, fps > 0 else { return }
        lastSampleAt = now
        readings.append(.init(fps: fps, output: outputFPS, gap: gap, mib: Double(memory) / 1048576,
                              skips: skips, shaders: shaders, thermal: ProcessInfo.processInfo.thermalState.rawValue))
        samples.append(fps)
        if let outputFPS, outputFPS > 0 { outputs.append(outputFPS) }
        largestGap = max(largestGap, gap)
        peakMemory = max(peakMemory, memory)
        highestThermal = max(highestThermal, ProcessInfo.processInfo.thermalState.rawValue)
        guard samples.count >= 10 else { return }
        let average = samples.reduce(0, +) / Double(samples.count)
        var report = String(format: "%.1f FPS avg · %.1f FPS low", average, samples.min() ?? 0)
        if !outputs.isEmpty {
            report += String(format: " · %.1f presented", outputs.reduce(0, +) / Double(outputs.count))
        }
        if largestGap > 0 {
            report += String(format: " · %.1f ms peak gap", largestGap)
        }
        if peakMemory > 0 {
            report += " · \(peakMemory / 1_048_576) MiB"
        }
        let thermal = ["Nominal", "Fair", "Serious", "Critical"]
        if thermal.indices.contains(highestThermal) { report += " · \(L(thermal[highestThermal]))" }
        let run = SceneRun(id: UUID(), date: Date(), setup: setup, build: String(cString: v3k_version()), report: report, readings: readings)
        SceneRun.save([run] + SceneRun.load(historyKey).prefix(11), historyKey)
        UserDefaults.standard.set(report, forKey: destination)
        let complete = finish
        cancel()
        complete?()
    }
}
