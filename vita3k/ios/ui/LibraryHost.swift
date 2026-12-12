// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

import CoreSpotlight
import SwiftUI
import UIKit

/// Owns the window that shows the SwiftUI library. SDL creates its own window for the game, so the
/// library window is hidden while a game runs and shown again when the game exits.
@MainActor
enum LibraryHost {
    static var window: UIWindow?
    static let model = LibraryModel()

    /// RAM helpers on, but the container (LiveContainer/Strata) won't start them: say what to change,
    /// once per kind of problem (it is also in Settings > Memory and the PS Vita home notices)
    private static func showContainerHelperHintOnce() {
        guard UserDefaults.standard.bool(forKey: "v3k.ramHelpers") else { return }
        let hint = String(cString: v3k_ram_helpers_container_hint())
        guard !hint.isEmpty else { return }
        let key = "v3k.ramHelpers.containerHintShown.\(v3k_ram_helpers_container_setup())"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard let presenter = window?.rootViewController, presenter.presentedViewController == nil else { return }
            UserDefaults.standard.set(true, forKey: key)
            let alert = UIAlertController(title: L("RAM helpers need attention"), message: hint, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L("OK"), style: .default))
            presenter.present(alert, animated: true)
        }
    }

    static func show() {
        BackgroundMotion.shared.setActive(true)
        // back from a game: its save goes up to the cloud folder (if set up)
        CloudSaves.shared.gameEnded()
        InstantReplay.shared.gameEnded()
        DualSenseExtras.shared.gameEnded()
        HinokiHandoff.stopped()
        LiveTranslator.shared.stop()
        if window == nil {
            let newWindow: UIWindow
            if let scene = PhoneScene.current {
                newWindow = UIWindow(windowScene: scene)
            } else {
                newWindow = UIWindow(frame: UIScreen.main.bounds)
            }
            let controller = LibraryHostingController(rootView: AnyView(LibraryView().environmentObject(model)))
            controller.view.backgroundColor = .black
            newWindow.rootViewController = controller
            newWindow.overrideUserInterfaceStyle = .dark
            window = newWindow
        }
        let firstShow = !hasShown
        if firstShow && !UserDefaults.standard.bool(forKey: "v3k.surfaceSyncOffByDefault") {
            UserDefaults.standard.set(true, forKey: "v3k.surfaceSyncOffByDefault")
            model.setBool("surface-sync", false)
        }
        model.reload(deferHousekeeping: firstShow)
        updateQuickActions()
        // How the last game ended, when there is something to say (e.g. the GPU kept failing)
        if let message = takeString(v3k_take_session_message()) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.lastMessage = message }
        }
        hasShown = true
        if firstShow {
            // After JIT setup (StikDebug pauses the app while it works)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { model.updateOnlineLists() }
            NotificationCenter.default.addObserver(forName: Notification.Name("V3KLaunchRequest"), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { takeLaunchRequest() }
            }
            observeReturnForJIT()
        }
        // A launch link or quick action may have opened the app; give JIT setup a moment to begin
        DispatchQueue.main.asyncAfter(deadline: .now() + (firstShow ? 0.6 : 0.3)) { takeLaunchRequest() }
        window?.alpha = 0
        window?.isHidden = false
        updateOrientation()
        window?.makeKeyAndVisible()
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut]) {
            window?.alpha = 1
        }
        if firstShow { showContainerHelperHintOnce() }
        if firstShow && v3k_jit_can_request() {
            // Prepare JIT right away (StikDebug briefly pauses the app while it works), and start the
            // menu music only once that's done, so the music doesn't stutter as it begins
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                // Use the same request and retry path whether the debugger is already attached or arrives later.
                watchForJITScript(until: .distantFuture)
            }
        } else {
            MenuMusic.shared.libraryShown()
            // StikDebug opens Vita3K first and attaches its script a few seconds later (it shows
            // "Connecting..." meanwhile): the one check above came too early and JIT stayed off for
            // the whole session. Keep looking for the debugger for as long as Vita3K is open: a debugger
            // can attach at any time (StikDebug, LiveContainer, a late "Connecting...")
            if firstShow { v3k_log_jit_state("library shown") }
            if firstShow && !v3k_is_jit_enabled() {
                watchForJITScript(until: .distantFuture)
                // Built-in JIT with an imported pairing file: no JIT app, no tap
                BuiltinJIT.shared.enableAtLaunchIfPossible()
            }
        }
    }

    private static func requestJIT() {
        v3k_jit_request()
        model.reloadJIT()
        startMusicWhenJITIsReady()
    }

    private static var watchingForJIT = false
    /// JIT setups started while the same debugger stayed attached, and when the last one started
    private static var jitAttempts = 0
    private static var lastJITAttempt = Date.distantPast
    private static var lastBuiltinFallback = Date.distantPast
    private static var askedStikDebugAgain = false

    /// Keeps JIT coming until it's ready, for as long as Hinoki is open: checks 5 times a second for a
    /// debugger (StikDebug, LiveContainer, SideStore, built-in JIT), prepares JIT the moment one is there,
    /// tries again if a setup fails while it's still attached, and when the debugger let go too early on
    /// iOS 26 uses the built-in JIT (pairing file) by itself. It used to stop at its first try: a setup that
    /// failed, or a debugger that came during a game, left JIT off until the next Enable JIT.
    static func watchForJITScript(until deadline: Date) {
        guard !watchingForJIT else { return }
        watchingForJIT = true
        func check() {
            if v3k_is_jit_enabled() {
                watchingForJIT = false
                jitAttempts = 0
                model.reloadJIT()
                return
            }
            if Date() > deadline {
                watchingForJIT = false
                return
            }
            let interval = UIApplication.shared.applicationState == .active ? 0.2 : 0.4
            if v3k_jit_preparing() {
                // a setup is running: look again after it (it may fail and need another)
                DispatchQueue.main.asyncAfter(deadline: .now() + interval) { check() }
                return
            }
            if v3k_jit_can_request() {
                // the library is where the short pause of a setup is expected; during a game, after it
                let backoff = min(0.4 * Double(jitAttempts), 3.0)
                if window?.isHidden == false && Date().timeIntervalSince(lastJITAttempt) >= backoff && jitAttempts < 8 {
                    jitAttempts += 1
                    lastJITAttempt = Date()
                    v3k_log_ui(jitAttempts == 1 ? "JIT: debugger attached, preparing JIT now" : "JIT: setting up again (try \(jitAttempts))")
                    MenuMusic.shared.libraryHidden()
                    requestJIT()
                }
            } else {
                jitAttempts = 0
                // JIT was granted but the debugger left before Hinoki was ready (iOS 26), or the app
                // that attached had a script that doesn't answer Hinoki (LiveContainer's own, an old
                // StikDebug script): attach again with Hinoki's own script. The built-in JIT does it with
                // no app switch where a pairing file was imported; otherwise StikDebug, once per launch
                let stranded = v3k_jit_needs_reattach() || v3k_jit_request_unanswered()
                if stranded && window?.isHidden == false {
                    if BuiltinJIT.usable && !BuiltinJIT.shared.busy && Date().timeIntervalSince(lastBuiltinFallback) > 20 {
                        lastBuiltinFallback = Date()
                        v3k_log_ui("JIT: attached without being made ready, attaching the built-in JIT")
                        BuiltinJIT.shared.enable()
                    } else if !BuiltinJIT.usable && !askedStikDebugAgain && JITProvider.stikDebug.isInstalled {
                        askedStikDebugAgain = true
                        v3k_log_ui("JIT: attached without being made ready, asking StikDebug again with Hinoki's script")
                        JITEnabler.enable(with: .stikDebug)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + interval) { check() }
        }
        check()
    }

    /// Coming back from StikDebug (or the app switcher) with JIT still off: look for the debugger again
    static func observeReturnForJIT() {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if hasShown && !v3k_is_jit_enabled() && window?.isHidden == false {
                    watchForJITScript(until: .distantFuture)
                }
            }
        }
    }

    private static var hasShown = false
    private static var externalLaunch: String?

    /// Siri and Shortcuts (GameIntents.swift): like a vita3k://launch/<ID> link
    static func requestLaunch(_ titleId: String) {
        externalLaunch = titleId
        // Starting up, the library takes it when it first shows; a running game isn't interrupted
        guard hasShown else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { takeLaunchRequest() }
    }

    /// vita3k://launch/<ID> links and Home Screen quick actions
    static func takeLaunchRequest() {
        // Files opened with "Open in Vita3K" are installed once the library is showing
        if window?.isHidden == false {
            var urls: [URL] = []
            while let path = takeString(v3k_take_import_request()) {
                urls.append(URL(fileURLWithPath: path))
            }
            if !urls.isEmpty { model.enqueue(urls) }
        }
        if let titleId = takeString(v3k_take_launch_request()) {
            externalLaunch = titleId
        }
        // vita3k://launch/library switches the PS Vita home screen off (a way out that needs no taps in the app)
        if let request = externalLaunch, ["library", "classic"].contains(request.lowercased()) {
            externalLaunch = nil
            UserDefaults.standard.set(false, forKey: "v3k.vitaHome")
            updateOrientation()
            return
        }
        guard let titleId = externalLaunch else { return }
        // Only from the library: a running game isn't interrupted
        guard window?.isHidden == false else {
            externalLaunch = nil
            return
        }
        if v3k_jit_preparing() || model.settingUpJIT {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { takeLaunchRequest() }
            return
        }
        externalLaunch = nil
        model.reload()
        if let app = model.apps.first(where: { $0.titleId.caseInsensitiveCompare(titleId) == .orderedSame }) {
            model.launchRequested = app
        } else {
            model.lastMessage = "\(titleId) isn't installed in Hinoki."
        }
    }

    /// Long-pressing the app icon lists the last games played
    static func updateQuickActions() {
        let recent = model.apps.filter { $0.lastPlayed > 0 }.sorted { $0.lastPlayed > $1.lastPlayed }.prefix(4)
        UIApplication.shared.shortcutItems = recent.map { app in
            UIApplicationShortcutItem(type: "org.vita3k.ios.launch", localizedTitle: app.title, localizedSubtitle: app.titleId,
                                      icon: UIApplicationShortcutIcon(systemImageName: "play.fill"),
                                      userInfo: ["titleId": app.titleId as NSString])
        }
    }

    private static func startMusicWhenJITIsReady() {
        if v3k_jit_preparing() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { startMusicWhenJITIsReady() }
        } else if window?.isHidden == false {
            MenuMusic.shared.libraryShown()
        }
    }

    /// The PS Vita home screen is landscape only, like the Vita; the normal library turns freely
    static var wantsLandscape: Bool { UserDefaults.standard.bool(forKey: "v3k.vitaHome") }

    static func updateOrientation() {
        guard let window, let controller = window.rootViewController else { return }
        controller.compatUpdateSupportedOrientations()
        controller.setNeedsStatusBarAppearanceUpdate()
        controller.setNeedsUpdateOfHomeIndicatorAutoHidden()
        controller.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        if let scene = window.windowScene {
            let mask: UIInterfaceOrientationMask = wantsLandscape ? .landscape : .allButUpsideDown
            scene.compatRequestOrientations(mask) { error in
                v3k_log_ui("Library orientation: \(error.localizedDescription)")
            }
        }
    }

    static func hide() {
        BackgroundMotion.shared.setActive(false)
        // The game is about to start: the menu music fades out and stops
        MenuMusic.shared.libraryHidden()
        window?.isHidden = true
        VitaImageCache.trimForGameplay()
    }
}

/// Hosts the library; turns to landscape for the PS Vita home screen
final class LibraryHostingController: UIHostingController<AnyView> {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        UserDefaults.standard.bool(forKey: "v3k.vitaHome") ? .landscape : .allButUpsideDown
    }

    override var prefersStatusBarHidden: Bool { UserDefaults.standard.bool(forKey: "v3k.vitaHome") }
    override var prefersHomeIndicatorAutoHidden: Bool { UserDefaults.standard.bool(forKey: "v3k.vitaHome") }
    // The PS Vita home screen folds its pages from the top-right corner, where Control Center is pulled
    // down: the first swipe there folds the page, a second one opens Control Center (as in games)
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        UserDefaults.standard.bool(forKey: "v3k.vitaHome") ? .top : []
    }
}

// Called from C++ (ios_platform.mm) on the main thread
@_cdecl("v3k_ui_show")
public func v3kUIShow() {
    MainActor.assumeIsolated { LibraryHost.show() }
}

@_cdecl("v3k_ui_hide")
public func v3kUIHide() {
    MainActor.assumeIsolated { LibraryHost.hide() }
}

/// Handoff: the game being played shows on the user's other devices (Dock on iPad, app switcher on
/// iPhone); opening it there starts the same game (from its last save, which iCloud saves bring over)
@MainActor
enum HinokiHandoff {
    private static var activity: NSUserActivity?

    static func playing(titleId: String, title: String) {
        let activity = NSUserActivity(activityType: "org.hinoki.play")
        activity.title = title
        activity.userInfo = ["titleId": titleId]
        activity.isEligibleForHandoff = true
        activity.becomeCurrent()
        self.activity = activity
    }

    static func stopped() {
        activity?.invalidate()
        activity = nil
    }
}

/// The library in Spotlight: searching a game's name on the Home Screen shows it, and tapping it starts
/// the game (ios_platform.mm, take_activity)
enum HinokiSpotlight {
    private static let domain = "org.hinoki.games"
    private static let stampKey = "hinoki.spotlightStamp"

    static func index(_ apps: [GameApp]) {
        // A stable hash (hashValue changes every launch): reindex only when the library changed
        let stamp = apps.map { $0.titleId + $0.title }.sorted().joined(separator: "|").utf8
            .reduce(5381) { ($0 &* 33) ^ Int($1) }
        guard UserDefaults.standard.integer(forKey: stampKey) != stamp else { return }
        UserDefaults.standard.set(stamp, forKey: stampKey)
        let items = apps.map { app -> CSSearchableItem in
            let attributes = CSSearchableItemAttributeSet(contentType: .content)
            attributes.title = app.title
            attributes.contentDescription = app.is3DS ? "Nintendo 3DS · Hinoki" : "PS Vita · Hinoki"
            if !app.iconPath.isEmpty { attributes.thumbnailURL = URL(fileURLWithPath: app.iconPath) }
            return CSSearchableItem(uniqueIdentifier: app.titleId, domainIdentifier: domain, attributeSet: attributes)
        }
        let index = CSSearchableIndex.default()
        index.deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in
            index.indexSearchableItems(items) { error in
                if let error { v3k_log_ui("Spotlight: \(error.localizedDescription)") }
            }
        }
    }
}
