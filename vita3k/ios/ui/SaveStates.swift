// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

// Save states of PS Vita games (experimental): six slots per game, plus "Undo load", the state the
// game was in before the last load. The screens follow the PS Vita's own saved data list: the Vita's
// blue, a row per slot with its picture and when it was saved.

import SwiftUI
import UIKit

enum SaveStates {
    static let slotCount = 6
    static let quickSlot = 7
    private static let resumeSlots = [8, 9]
    @MainActor private static var writing = false

    struct Info: Decodable {
        let titleId: String
        let title: String
        let appVersion: String
        let build: String
        let savedAt: Double
        let size: UInt64
    }

    struct Slot: Identifiable {
        /// 1...slotCount, 0 for "Undo load"
        let index: Int
        let path: String
        let info: Info?
        let thumbnail: UIImage?
        var name: String? = nil
        var isProtected = false
        var issue: String? = nil
        var id: Int { index }
        var isEmpty: Bool { info == nil && issue == nil }
        var canOrganize: Bool { (1...SaveStates.slotCount).contains(index) }
        var label: String { name ?? SaveStates.label(index) }
    }

    static func folder(_ titleId: String) -> String {
        guard let pointer = v3k_savestate_folder(titleId) else { return NSTemporaryDirectory() }
        defer { v3k_free_string(pointer) }
        return String(cString: pointer)
    }

    static func path(_ titleId: String, slot: Int) -> String {
        let name: String
        switch slot {
        case 0: name = "undo"
        case quickSlot: name = "quick"
        case 8, 9: name = "resume-\(slot - 7)"
        default: name = "slot\(slot)"
        }
        return (folder(titleId) as NSString).appendingPathComponent(name + ".hnkstate")
    }

    private struct ReadError: Decodable {
        let error: String
    }

    private static func inspect(_ path: String) -> (info: Info?, issue: String?) {
        guard FileManager.default.fileExists(atPath: path) else { return (nil, nil) }
        if let json = takeString(v3k_savestate_info_json(path)), let data = json.data(using: .utf8) {
            let decoder = JSONDecoder()
            if let info = try? decoder.decode(Info.self, from: data) { return (info, nil) }
            if let error = try? decoder.decode(ReadError.self, from: data) { return (nil, L(error.error)) }
        }
        return (nil, L("The save state couldn't be read."))
    }

    static func info(atPath path: String) -> Info? { inspect(path).info }

    static func loadIssue(atPath path: String, titleId: String, version: String?) -> String? {
        let state = inspect(path)
        if let issue = state.issue { return issue }
        guard let info = state.info, info.titleId == titleId, info.appVersion == version else {
            return L("This state is missing or belongs to a different game version.")
        }
        return nil
    }

    private static func preferenceKey(_ titleId: String, _ slot: Int, _ property: String) -> String {
        "v3k.state.\(titleId).\(slot).\(property)"
    }

    private static func isProtected(_ titleId: String, _ slot: Int) -> Bool {
        (1...slotCount).contains(slot) && UserDefaults.standard.bool(forKey: preferenceKey(titleId, slot, "protected"))
    }

    static func setProtected(_ protected: Bool, _ titleId: String, slot: Int) {
        guard (1...slotCount).contains(slot) else { return }
        UserDefaults.standard.set(protected, forKey: preferenceKey(titleId, slot, "protected"))
    }

    static func rename(_ titleId: String, slot: Int, name: String) {
        guard (1...slotCount).contains(slot) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = preferenceKey(titleId, slot, "name")
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(String(trimmed.prefix(48)), forKey: key)
        }
    }

    static func slot(_ titleId: String, _ index: Int) -> Slot {
        let file = path(titleId, slot: index)
        let state = inspect(file)
        let name = UserDefaults.standard.string(forKey: preferenceKey(titleId, index, "name"))
        let thumbnail = state.info == nil ? nil : UIImage(contentsOfFile: file + ".png")
        return Slot(index: index, path: file, info: state.info, thumbnail: thumbnail,
                    name: name, isProtected: isProtected(titleId, index), issue: state.issue)
    }

    static func slots(_ titleId: String) -> [Slot] {
        ((1...quickSlot).map { slot(titleId, $0) }) + resumeSlots.map { slot(titleId, $0) }
    }

    static func hasAny(_ titleId: String) -> Bool {
        (0...9).contains { FileManager.default.fileExists(atPath: path(titleId, slot: $0)) }
    }

    static func label(_ index: Int) -> String {
        switch index {
        case 0: return L("Undo load")
        case quickSlot: return L("Quick save")
        case 8, 9: return L("Save & Quit checkpoint")
        default: return String(format: L("Slot %lld"), index)
        }
    }

    /// Older state headers store whole seconds, so quick successive saves can have matching times.
    private static func checkpointOrder(titleId: String) -> [(index: Int, info: Info?, edited: Date)] {
        resumeSlots.map { index in
            let file = path(titleId, slot: index)
            let edited = (try? URL(fileURLWithPath: file).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (index, info(atPath: file), edited)
        }.sorted {
            let first = $0.info?.savedAt ?? 0
            let second = $1.info?.savedAt ?? 0
            if first != second { return first > second }
            if $0.edited != $1.edited { return $0.edited > $1.edited }
            return $0.index < $1.index
        }
    }

    static func checkpoints(for app: GameApp) -> [Slot] {
        guard !app.is3DS else { return [] }
        return checkpointOrder(titleId: app.titleId).compactMap { checkpoint in
            guard let info = checkpoint.info, info.titleId == app.titleId, info.appVersion == app.version else { return nil }
            let file = path(app.titleId, slot: checkpoint.index)
            return Slot(index: checkpoint.index, path: file, info: info, thumbnail: UIImage(contentsOfFile: file + ".png"))
        }
    }

    @MainActor
    static func saveCheckpoint(_ titleId: String, done: @escaping (String?) -> Void) {
        save(titleId, slot: checkpointOrder(titleId: titleId).last?.index ?? 8, done: done)
    }

    /// Which Hinoki made a state (shown when it can't be loaded)
    @MainActor
    static var build: String {
        Updater.isReleaseBuild ? Updater.currentVersion : "test \(Updater.commit ?? "")"
    }

    /// Saves the running game into a slot, off the main thread; done gets nil or why it failed
    @MainActor
    static func save(_ titleId: String, slot: Int, done: @escaping (String?) -> Void) {
        guard !writing, !v3k_savestate_busy() else {
            done(L("A save state operation is already running."))
            return
        }
        guard !isProtected(titleId, slot) else {
            done(L("This save state slot is protected."))
            return
        }
        writing = true
        let file = path(titleId, slot: slot)
        let buildName = build
        DispatchQueue.global(qos: .userInitiated).async {
            var message: UnsafeMutablePointer<CChar>?
            let ok = v3k_savestate_save(file, buildName, &message)
            var error: String?
            if !ok {
                error = message.map { L(String(cString: $0)) } ?? L("The state couldn't be saved.")
            }
            if let message { v3k_free_string(message) }
            DispatchQueue.main.async {
                writing = false
                done(error)
            }
        }
    }

    /// Keep the current game in Undo load before restarting from the selected slot.
    @MainActor
    static func loadNow(_ titleId: String, slot: Int, preserveUndo: Bool = true,
                        undoFailed: ((String) -> Void)? = nil, failed: @escaping (String) -> Void) {
        let target = path(titleId, slot: slot)
        if let issue = loadIssue(atPath: target, titleId: titleId, version: VitaSession.appVersion) {
            failed(issue)
            return
        }
        guard !writing, !v3k_savestate_busy() else {
            failed(L("A save state operation is already running."))
            return
        }
        guard slot != 0, preserveUndo else {
            v3k_savestate_load_now(titleId, target)
            return
        }
        save(titleId, slot: 0) { error in
            if let error {
                (undoFailed ?? failed)(error)
                return
            }
            v3k_savestate_load_now(titleId, target)
        }
    }

    @MainActor
    static func launch(_ app: GameApp, slot: Int, model: LibraryModel) {
        model.launch(app, stateSlot: slot)
    }

    @MainActor
    static func delete(_ titleId: String, slot: Int) -> String? {
        guard !writing, !v3k_savestate_busy() else { return L("A save state operation is already running.") }
        guard !isProtected(titleId, slot) else { return L("This save state slot is protected.") }
        let file = path(titleId, slot: slot)
        do {
            if FileManager.default.fileExists(atPath: file) {
                try FileManager.default.removeItem(atPath: file)
            }
        } catch {
            return L("The save state couldn't be deleted.")
        }
        try? FileManager.default.removeItem(atPath: file + ".png")
        rename(titleId, slot: slot, name: "")
        return nil
    }

    static func dateText(_ seconds: Double) -> String {
        let date = Date(timeIntervalSince1970: seconds)
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

// MARK: - In game

/// The slot list over the paused game: tap a slot to save into it, or to load it
struct SaveStateSheet: View {
    enum Mode { case save, load }

    let mode: Mode
    let titleId: String
    let gameTitle: String
    /// Closes the sheet; the message (if any) is shown over the game as a toast
    let close: (String?) -> Void

    @State private var slots: [SaveStates.Slot] = []
    @State private var undo: SaveStates.Slot?
    @State private var working = false
    @State private var error: String?
    @State private var confirm: SaveStates.Slot?
    @State private var loadWithoutUndo: Int?

    var body: some View {
        ZStack {
            VitaDefaultBackground().ignoresSafeArea()
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(spacing: 10) {
                        if mode == .load, let undo, !undo.isEmpty {
                            row(undo)
                        }
                        ForEach(slots) { row($0) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                Text("Save states are experimental: keep saving in the game too.")
                    .font(VitaFont.font(12))
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }
            if working { SaveStateWorking(text: mode == .save ? L("Saving…") : L("Loading…")) }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: reload)
        .alert(mode == .save ? L("Replace this state?") : L("Load this state?"), isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { slot in
            Button(mode == .save ? L("Replace") : L("Load"), role: mode == .save ? .destructive : nil) { act(slot) }
            Button(L("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(mode == .save ? L("The state in this slot is replaced by the game as it is now.") : L("The game goes back to this moment. Where you are now is kept in Undo load."))
        }
        .alert(mode == .load ? L("Load state") : L("Save state"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            if let index = loadWithoutUndo {
                Button(L("Load without creating Undo"), role: .destructive) {
                    loadWithoutUndo = nil
                    working = true
                    SaveStates.loadNow(titleId, slot: index, preserveUndo: false) { failure in
                        working = false
                        error = failure
                    }
                }
            }
            Button(L("OK"), role: .cancel) { loadWithoutUndo = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: mode == .save ? "square.and.arrow.down.on.square.fill" : "clock.arrow.circlepath")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(LinearGradient(colors: [Color(red: 0.4, green: 0.82, blue: 1), Color(red: 0.04, green: 0.42, blue: 0.86)],
                                                         startPoint: .top, endPoint: .bottom)))
                .overlay(Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text(mode == .save ? "Save State" : "Load State")
                    .font(VitaFont.font(20, bold: true))
                    .foregroundStyle(.white)
                Text(gameTitle)
                    .font(VitaFont.font(13))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
            Spacer()
            Button { close(nil) } label: {
                Text("Back")
                    .font(VitaFont.font(15, bold: true))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(.white.opacity(0.18)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.4), lineWidth: 0.5))
            }
            .disabled(working)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.1)], startPoint: .top, endPoint: .bottom))
    }

    private func row(_ slot: SaveStates.Slot) -> some View {
        Button {
            if mode == .save {
                if slot.isEmpty { act(slot) } else { confirm = slot }
            } else if !slot.isEmpty {
                confirm = slot
            }
        } label: {
            SaveStateRow(slot: slot)
        }
        .buttonStyle(.plain)
        .disabled(working || (mode == .load ? slot.info == nil : slot.isProtected))
        .opacity(mode == .load && slot.isEmpty ? 0.55 : 1)
    }

    private func reload() {
        slots = SaveStates.slots(titleId).filter { $0.index <= SaveStates.slotCount || (mode == .load && !$0.isEmpty) }
        undo = SaveStates.slot(titleId, 0)
    }

    private func act(_ slot: SaveStates.Slot) {
        switch mode {
        case .save:
            working = true
            SaveStates.save(titleId, slot: slot.index) { failure in
                working = false
                if let failure {
                    error = failure
                    reload()
                } else {
                    close(slot.name.map { String(format: L("Saved to %@"), $0) }
                        ?? String(format: L("Saved to slot %lld"), slot.index))
                }
            }
        case .load:
            working = true
            SaveStates.loadNow(titleId, slot: slot.index, undoFailed: { failure in
                working = false
                loadWithoutUndo = slot.index
                error = "\(L("Couldn't create Undo load.")) \(failure)"
            }) { failure in
                working = false
                error = failure
            }
        }
    }

    /// The sheet to present over the game; closed gets the toast to show (if any) once it has gone
    @MainActor
    static func controller(mode: Mode, titleId: String, gameTitle: String, closed: @escaping (String?) -> Void) -> UIViewController {
        let sheet = UIHostingController(rootView: SaveStateSheet(mode: mode, titleId: titleId, gameTitle: gameTitle, close: { _ in }))
        sheet.rootView = SaveStateSheet(mode: mode, titleId: titleId, gameTitle: gameTitle, close: { [weak sheet] message in
            guard let sheet else { return }
            sheet.dismiss(animated: true) { closed(message) }
        })
        sheet.modalPresentationStyle = .overFullScreen
        sheet.modalTransitionStyle = .crossDissolve
        sheet.overrideUserInterfaceStyle = .dark
        return sheet
    }
}

/// One slot: its picture, its number and when it was saved, on a glass row like the Vita's saved data list
struct SaveStateRow: View {
    let slot: SaveStates.Slot

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.35))
                if let thumbnail = slot.thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    Image(systemName: slot.isEmpty ? "plus" : "photo")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            .frame(width: 128, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(slot.label).lineLimit(1)
                    if slot.isProtected {
                        Image(systemName: "lock.fill")
                            .accessibilityLabel(L("Protected"))
                    }
                }
                .font(VitaFont.font(17, bold: true))
                .foregroundStyle(.white)
                if slot.name != nil {
                    Text(SaveStates.label(slot.index))
                        .font(VitaFont.font(11))
                        .foregroundStyle(.white.opacity(0.7))
                }
                if let info = slot.info {
                    Text(SaveStates.dateText(info.savedAt))
                        .font(VitaFont.font(14))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("\(info.titleId) · v\(info.appVersion) · \(info.build)")
                        .font(VitaFont.font(11))
                        .foregroundStyle(.white.opacity(0.7))
                    Text(ByteCountFormatter.string(fromByteCount: Int64(info.size), countStyle: .file))
                        .font(VitaFont.font(12))
                        .foregroundStyle(.white.opacity(0.6))
                } else {
                    Text(slot.issue ?? L("Empty"))
                        .font(VitaFont.font(14))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.1)], startPoint: .top, endPoint: .bottom))
        )
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
        .contentShape(Rectangle())
    }
}

/// The Vita's spinning save icon while a state is written or read
struct SaveStateWorking: View {
    let text: String
    @State private var spinning = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 14) {
                ZStack {
                    Circle().stroke(.white.opacity(0.2), lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(LinearGradient(colors: [Color(red: 0.4, green: 0.82, blue: 1), .white], startPoint: .leading, endPoint: .trailing),
                                style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(spinning ? 360 : 0))
                        .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
                }
                .frame(width: 46, height: 46)
                Text(text)
                    .font(VitaFont.font(16, bold: true))
                    .foregroundStyle(.white)
            }
            .padding(28)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.ultraThinMaterial))
        }
        .onAppear { spinning = true }
    }
}

// MARK: - Library

/// A game's save states from its settings: start the game from one, or delete it
struct SaveStatesSection: View {
    let app: GameApp
    @EnvironmentObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var slots: [SaveStates.Slot] = []
    @State private var undo: SaveStates.Slot?
    @State private var deleting: SaveStates.Slot?
    @State private var renaming: SaveStates.Slot?
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        Section {
            if slots.allSatisfy(\.isEmpty) && (undo?.isEmpty ?? true) {
                Text("No save states yet. While playing, open the game menu and choose Save state.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let undo, !undo.isEmpty { slotRow(undo) }
            ForEach(slots.filter { !$0.isEmpty }) { slotRow($0) }
        } header: {
            Text("Save states (experimental)")
        } footer: {
            Text("A save state keeps the whole game as it was, to go back to in a moment. They can stop working after an update of Hinoki or of the game: keep saving in the game too.")
        }
        .onAppear(perform: reload)
        .confirmationDialog(L("Delete this state?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { slot in
            Button(L("Delete"), role: .destructive) {
                error = SaveStates.delete(app.titleId, slot: slot.index)
                reload()
            }
            Button(L("Cancel"), role: .cancel) {}
        }
        .sheet(item: $renaming) { slot in
            CompatNavigationStack {
                Form {
                    Section {
                        TextField(L("Slot name"), text: $name)
                            .submitLabel(.done)
                            .onSubmit { saveName(for: slot) }
                    } footer: {
                        Text(L("Clear the name to show the slot number again."))
                    }
                }
                .navigationTitle(L("Name this save state"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L("Cancel")) { renaming = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("Save")) { saveName(for: slot) }
                    }
                }
            }
        }
        .alert(L("Save states"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func saveName(for slot: SaveStates.Slot) {
        SaveStates.rename(app.titleId, slot: slot.index, name: name)
        renaming = nil
        reload()
    }

    private func slotRow(_ slot: SaveStates.Slot) -> some View {
        HStack(spacing: 12) {
            SaveStateRow(slot: slot)
                .environment(\.colorScheme, .dark)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(red: 0.06, green: 0.22, blue: 0.66)))
            VStack(spacing: 8) {
                Button {
                    dismiss()
                    SaveStates.launch(app, slot: slot.index, model: model)
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(slot.info?.titleId != app.titleId || slot.info?.appVersion != app.version)
                .accessibilityLabel(L("Load state"))
                CompatShareLink(item: URL(fileURLWithPath: slot.path)) {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(L("Export state file"))
                Menu {
                    if slot.canOrganize {
                        Button {
                            name = slot.name ?? ""
                            renaming = slot
                        } label: {
                            Label(L("Rename"), systemImage: "pencil")
                        }
                        Button {
                            SaveStates.setProtected(!slot.isProtected, app.titleId, slot: slot.index)
                            reload()
                        } label: {
                            Label(slot.isProtected ? L("Unprotect slot") : L("Protect slot"),
                                  systemImage: slot.isProtected ? "lock.open" : "lock")
                        }
                    }
                    Button(role: .destructive) { deleting = slot } label: {
                        Label(L("Delete"), systemImage: "trash")
                    }
                    .disabled(slot.isProtected)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(L("Save state options"))
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
    }

    private func reload() {
        slots = SaveStates.slots(app.titleId)
        undo = SaveStates.slot(app.titleId, 0)
    }
}
