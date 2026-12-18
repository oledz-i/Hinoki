import SwiftUI

/// The website's compatibility list (players' reports, https://oledz-i.github.io/Hinoki/compat.html) inside
/// the app: each game's page shows how it runs for others, opens the report form already filled in, and
/// offers the settings players who got it running well used (a "hinoki-settings:" line Hinoki writes into
/// their report, which the site's list builder picks up).
@MainActor
final class CommunityCompat: ObservableObject {
    static let shared = CommunityCompat()
    static let site = URL(string: "https://oledz-i.github.io/Hinoki/")!
    private static let dataURL = URL(string: "data/compat.json", relativeTo: site)!.absoluteURL
    private static let refreshEvery: TimeInterval = 3 * 60 * 60

    struct Report: Codable, Hashable {
        var issue: Int?
        var url: String?
        var status: String
        var speed: String?
        var device: String?
        var ios: String?
        var hinokiVersion: String?
        var settings: String?
        var notes: String?
        var author: String?
        var created: String?
    }

    struct Recommended: Codable, Hashable {
        var settings: [String: String]
        var status: String
        var issue: Int?
    }

    struct Game: Codable, Hashable {
        var system: String
        var title: String
        var titleId: String?
        var status: String
        var reports: [Report]
        var recommended: Recommended?
    }

    private struct Payload: Codable {
        var generated: String?
        var games: [Game]
    }

    @Published private(set) var games: [Game] = []
    @Published private(set) var loading = false
    private var fetchedAt: Date?

    private var cacheFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("community-compat.json")
    }

    private init() {
        if let data = try? Data(contentsOf: cacheFile), let payload = try? JSONDecoder().decode(Payload.self, from: data) {
            games = payload.games
            fetchedAt = (try? cacheFile.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }

    /// Fetches the list if it's a few hours old (or `force`)
    func refresh(force: Bool = false) {
        guard !loading else { return }
        if !force, let fetchedAt, Date().timeIntervalSince(fetchedAt) < Self.refreshEvery { return }
        loading = true
        Task {
            defer { loading = false }
            var request = URLRequest(url: Self.dataURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("Hinoki", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return }
            games = payload.games
            fetchedAt = Date()
            try? data.write(to: cacheFile, options: .atomic)
        }
    }

    static func system(of app: GameApp) -> String { app.is3DS ? "3ds" : "vita" }

    private static func simplified(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The list's entry for a game: by title ID, else by name
    func game(for app: GameApp) -> Game? {
        let system = Self.system(of: app)
        let id = app.titleId.uppercased()
        if let match = games.first(where: { $0.system == system && ($0.titleId ?? "").uppercased() == id && !id.isEmpty }) {
            return match
        }
        let name = Self.simplified(app.title)
        return games.first { $0.system == system && ($0.titleId ?? "").isEmpty && Self.simplified($0.title) == name }
    }

    // MARK: Links

    static func listURL(for app: GameApp) -> URL {
        var parts = URLComponents(url: URL(string: "compat.html", relativeTo: site)!.absoluteURL, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "q", value: app.titleId.isEmpty ? app.title : app.titleId),
                            URLQueryItem(name: "system", value: system(of: app))]
        return parts.url!
    }

    /// The website's report form with the game, this device, iOS, Hinoki's version and the game's own
    /// settings already filled in
    static func reportURL(for app: GameApp) -> URL {
        var parts = URLComponents(url: URL(string: "report.html", relativeTo: site)!.absoluteURL, resolvingAgainstBaseURL: false)!
        let version = Updater.isReleaseBuild ? Updater.currentVersion : "test build \(Updater.commit ?? "")"
        var items = [
            URLQueryItem(name: "system", value: system(of: app)),
            URLQueryItem(name: "game", value: app.title),
            URLQueryItem(name: "title_id", value: app.titleId),
            URLQueryItem(name: "hinoki_version", value: version),
            URLQueryItem(name: "device", value: GitHubReport.deviceName()),
            URLQueryItem(name: "ios_version", value: UIDevice.current.systemVersion),
            URLQueryItem(name: "jit", value: jitName()),
        ]
        let code = settingsCode(for: app)
        if !code.isEmpty { items.append(URLQueryItem(name: "settings", value: code)) }
        parts.queryItems = items
        return parts.url!
    }

    /// How JIT is on, as the report form names it (empty: let the player pick)
    private static func jitName() -> String {
        guard v3k_is_jit_enabled() else { return "" }
        if ProcessInfo.processInfo.environment["LC_HOME_PATH"] != nil || Bundle.main.bundlePath.contains("LiveContainer") { return "LiveContainer" }
        return ""
    }

    // MARK: Settings codes

    static let vitaBools = ["high-accuracy", "texture-cache", "async-shaders", "shader-cache", "cpu-opt", "v-sync", "fps-hack",
                            "disable-surface-sync", "stretch-display", "widescreen", "frame-generation"]
    static let vitaChoices: [String: [String]] = [
        "resolution-multiplier": VitaResolution.factors.map { String($0) },
        "screen-filter": ["Nearest", "Bilinear", "Bicubic", "FXAA", "SMAA", "FSR", "MetalFX"],
        "anisotropic-filtering": ["1", "2", "4", "8", "16"],
        "memory-mapping-mode": MemoryMappingMode.allCases.map(\.rawValue),
    ]

    /// "hinoki-settings: key=value; …" for the game's own settings (empty when it follows the global ones)
    static func settingsCode(for app: GameApp) -> String {
        var pairs: [(String, String)] = []
        if app.is3DS {
            for key in N3DSSettings.perGameKeys {
                if let value = N3DSSettings.gameValue(key, for: app.titleId), !value.isEmpty { pairs.append((key, value)) }
            }
        } else if let json = takeString(v3k_game_settings_json(app.titleId)), let data = json.data(using: .utf8),
                  let s = try? JSONDecoder().decode(GameSettings.self, from: data), s.custom {
            let flag = { (on: Bool) in on ? "true" : "false" }
            pairs = [
                ("resolution-multiplier", String(s.resolutionMultiplier)),
                ("screen-filter", s.screenFilter),
                ("anisotropic-filtering", String(s.anisotropicFiltering)),
                ("memory-mapping-mode", s.mappingMode),
                ("high-accuracy", flag(s.highAccuracy)),
                ("texture-cache", flag(s.textureCache)),
                ("async-shaders", flag(s.asyncShaders)),
                ("shader-cache", flag(s.shaderCache)),
                ("cpu-opt", flag(s.cpuOpt)),
                ("v-sync", flag(s.vSync)),
                ("fps-hack", flag(s.fpsHack)),
                ("disable-surface-sync", flag(s.disableSurfaceSync)),
                ("stretch-display", flag(s.stretchDisplay)),
                ("widescreen", flag(s.widescreen)),
            ]
        }
        if !app.is3DS && FrameGeneration.isOn(for: app.titleId) { pairs.append(("frame-generation", "true")) }
        guard !pairs.isEmpty else { return "" }
        return "hinoki-settings: " + pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "; ")
    }

    /// The recommended settings Hinoki knows how to apply, checked one by one
    static func applicable(_ settings: [String: String], for app: GameApp) -> [(String, String)] {
        settings.compactMap { key, value -> (String, String)? in
            if app.is3DS {
                guard N3DSSettings.perGameKeys.contains(key), value.count <= 4, Int(value) != nil else { return nil }
                return (key, value)
            }
            if vitaBools.contains(key) { return value == "true" || value == "false" ? (key, value) : nil }
            if key == "resolution-multiplier", let number = Double(value),
               let match = vitaChoices[key]?.first(where: { Double($0) == number }) { return (key, match) }
            if let choices = vitaChoices[key], choices.contains(value) { return (key, value) }
            return nil
        }
        .sorted { $0.0 < $1.0 }
    }

    /// Writes them as the game's own settings. Returns how many were set
    @discardableResult
    static func apply(_ settings: [String: String], to app: GameApp) -> Int {
        let pairs = applicable(settings, for: app)
        for (key, value) in pairs {
            if app.is3DS {
                v3k_n3ds_set_game_setting(app.titleId, key, value)
            } else if key == "frame-generation" {
                FrameGeneration.set(value == "true", for: app.titleId)
            } else {
                _ = v3k_set_game_setting(app.titleId, key, value)
            }
        }
        return pairs.count
    }

    static func label(_ key: String) -> String {
        let names: [String: String] = [
            "resolution-multiplier": "Resolution", "screen-filter": "Screen filter", "anisotropic-filtering": "Anisotropic filtering",
            "memory-mapping-mode": "Memory mapping", "high-accuracy": "High accuracy", "texture-cache": "Texture cache",
            "async-shaders": "Compile shaders in the background", "shader-cache": "Shader cache", "cpu-opt": "CPU optimisations",
            "v-sync": "V-Sync", "fps-hack": "60 FPS mode", "disable-surface-sync": "Surface sync off", "stretch-display": "Stretch to screen",
            "widescreen": "Widescreen", "frame-generation": "Frame generation", "resolution_factor": "Internal resolution", "texture_filter": "Texture filter",
            "async_shader_compilation": "Async shader compilation", "shaders_accurate_mul": "Accurate shader multiplication",
            "custom_textures": "Custom textures", "is_new_3ds": "New 3DS", "region_value": "Region", "system_language": "System language", "cpu_clock_percentage": "CPU clock",
        ]
        return L(names[key] ?? key)
    }

    static func valueLabel(_ value: String) -> String {
        switch value {
        case "true": return L("On")
        case "false": return L("Off")
        default: return value
        }
    }

    static func color(_ status: String) -> Color {
        switch status {
        case "Playable": return .green
        case "Ingame+": return Color(red: 0.55, green: 0.8, blue: 0.25)
        case "Ingame-": return .yellow
        case "Menu", "Intro": return .orange
        default: return .red
        }
    }
}

/// A game page's "Community" section
struct CommunityCompatSection: View {
    let app: GameApp
    /// called after recommended settings were applied, so the page reloads its values
    var onApplied: () -> Void = {}
    @ObservedObject private var compat = CommunityCompat.shared
    @Environment(\.openURL) private var openURL
    @State private var confirmApply = false
    @State private var appliedCount: Int?

    var body: some View {
        let game = compat.game(for: app)
        Section {
            if let game {
                HStack(spacing: 10) {
                    Text(game.status)
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Capsule().fill(CommunityCompat.color(game.status).opacity(0.18)))
                        .foregroundStyle(CommunityCompat.color(game.status))
                    Text(game.reports.count == 1 ? L("1 report") : String(format: L("%lld reports"), game.reports.count))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                }
                if let latest = game.reports.first {
                    VStack(alignment: .leading, spacing: 4) {
                        let meta = [latest.device, latest.ios.map { "iOS \($0)" }, latest.hinokiVersion.map { "Hinoki \($0)" }, latest.speed]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
                        if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary) }
                        if let notes = latest.notes, !notes.isEmpty {
                            Text(notes).font(.footnote).lineLimit(4)
                        }
                    }
                }
                if let recommended = game.recommended {
                    let pairs = CommunityCompat.applicable(recommended.settings, for: app)
                    if !pairs.isEmpty {
                        Button { confirmApply = true } label: {
                            Label("Use the settings players recommend", systemImage: "wand.and.stars")
                        }
                        .confirmationDialog("Use these settings for \(app.title)?", isPresented: $confirmApply, titleVisibility: .visible) {
                            Button("Use them") {
                                appliedCount = CommunityCompat.apply(recommended.settings, to: app)
                                onApplied()
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(pairs.map { "\(CommunityCompat.label($0.0)): \(CommunityCompat.valueLabel($0.1))" }.joined(separator: "\n"))
                        }
                        if let appliedCount {
                            Label(String(format: L("%lld settings set for this game. Change them any time above."), appliedCount), systemImage: "checkmark.circle.fill")
                                .font(.caption).foregroundStyle(.green)
                        }
                    }
                }
                Button { openURL(CommunityCompat.listURL(for: app)) } label: {
                    Label("See every report", systemImage: "list.bullet.rectangle")
                }
            } else if compat.loading {
                HStack { ProgressView(); Text("Loading players' reports…").foregroundStyle(.secondary) }
            } else {
                Text("No one has reported this game yet. Be the first: it helps everyone with the same game.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button { openURL(CommunityCompat.reportURL(for: app)) } label: {
                Label("Report how it runs", systemImage: "square.and.pencil")
            }
        } header: {
            Text("Community")
        } footer: {
            Text("From players' reports on Hinoki's website. Reporting opens the form with this game, your device and its settings filled in.")
        }
        .onAppear { compat.refresh() }
    }
}
