import AppKit

// MARK: - On-disk format (~/Library/Application Support/HyprMac/session.json)

struct SavedWindow: Codable, Equatable {
    var id: CGWindowID
    var bundleID: String?
    var title: String
    var document: String?
}

struct SavedWorkspace: Codable, Equatable {
    var name: String?
    var windows: [SavedWindow]
}

struct SavedSession: Codable, Equatable {
    var workspaces: [SavedWorkspace]
    var current: Int
}

/// A saved window that hasn't been found yet, and the workspace it should go to.
struct PendingWindow {
    let workspace: Workspace
    let info: SavedWindow
}

/// Restores workspaces across HyprMac restarts, app relaunches and reboots:
///  1. every window whose id (and app) matches a saved one goes back to its workspace;
///  2. saved windows still missing are matched best-guess (same app + document, then same
///     app + title, then just same app) against the windows that weren't matched exactly;
///  3. any remaining windows go into a new, unnamed workspace.
/// Saved windows still missing after that are matched against windows that appear during the
/// next minute (apps launching at login), so they land in their old workspace too.
extension WindowManager {
    private static var sessionURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HyprMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("session.json")
    }

    private static let lateMatchWindow: TimeInterval = 60

    // MARK: Restore

    func restoreSession() {
        guard let data = try? Data(contentsOf: Self.sessionURL),
              let saved = try? JSONDecoder().decode(SavedSession.self, from: data),
              !saved.workspaces.isEmpty else {
            refresh()  // first run: everything goes into workspace 1
            return
        }

        let templates = saved.workspaces.map { Workspace(name: $0.name) }
        var waiting = zip(templates, saved.workspaces).flatMap { ws, s in s.windows.map { PendingWindow(workspace: ws, info: $0) } }

        collectNew = []
        refresh()
        let found = collectNew ?? []
        collectNew = nil

        // 1. Exact: same window id and same app (ids are reused after a reboot).
        var unmatched: [ManagedWindow] = []
        for w in found {
            if let i = waiting.firstIndex(where: { $0.info.id == w.id && $0.info.bundleID == w.bundleID }) {
                waiting.remove(at: i).workspace.windows.append(w.id)
            } else {
                unmatched.append(w)
            }
        }

        // 2. Best guess for the saved windows that are still missing, best matches first.
        var pairs: [(score: Int, w: Int, p: Int)] = []
        let fingerprints = unmatched.map { (bundle: $0.bundleID, title: $0.title, doc: $0.document) }
        for (wi, f) in fingerprints.enumerated() {
            for (pi, p) in waiting.enumerated() {
                if let s = Self.score(bundle: f.bundle, title: f.title, doc: f.doc, against: p.info) {
                    pairs.append((s, wi, pi))
                }
            }
        }
        var usedW = Set<Int>(), usedP = Set<Int>()
        for pair in pairs.sorted(by: { $0.score > $1.score }) where !usedW.contains(pair.w) && !usedP.contains(pair.p) {
            waiting[pair.p].workspace.windows.append(unmatched[pair.w].id)
            usedW.insert(pair.w)
            usedP.insert(pair.p)
        }
        pending = waiting.enumerated().filter { !usedP.contains($0.offset) }.map(\.element)
        restoreDeadline = Date().addingTimeInterval(Self.lateMatchWindow)

        // 3. Everything else goes into a new workspace with no name.
        var list = templates.filter { !$0.windows.isEmpty }
        let extras = unmatched.enumerated().filter { !usedW.contains($0.offset) }.map(\.element.id)
        if !extras.isEmpty {
            let ws = Workspace()
            ws.windows = extras
            list.append(ws)
        }
        if list.isEmpty { list = [Workspace()] }

        let savedCurrent = templates.indices.contains(saved.current) ? templates[saved.current] : nil
        let target = list.first { $0 === savedCurrent } ?? list[0]
        workspaces = list
        currentIndex = workspaces.firstIndex { $0 === target } ?? 0
        activate(target, force: true)
    }

    /// Higher is better; nil means "not the same app".
    private static func score(bundle: String?, title: String, doc: String?, against s: SavedWindow) -> Int? {
        guard let bundle, bundle == s.bundleID else { return nil }
        if let doc, doc == s.document { return 3 }
        if !title.isEmpty, title == s.title { return 2 }
        return 1
    }

    /// Where a window that just appeared should go: a saved slot (shortly after launch) or here.
    func place(_ w: ManagedWindow) {
        if Date() < restoreDeadline, !pending.isEmpty {
            let title = w.title, doc = w.document
            let best = pending.enumerated()
                .compactMap { i, p -> (Int, Int)? in
                    if p.info.id == w.id && p.info.bundleID == w.bundleID { return (4, i) }
                    return Self.score(bundle: w.bundleID, title: title, doc: doc, against: p.info).map { ($0, i) }
                }
                .max { $0.0 < $1.0 }
            if let (_, i) = best {
                let ws = pending.remove(at: i).workspace
                ws.windows.append(w.id)
                if !workspaces.contains(where: { $0 === ws }) { workspaces.append(ws) }
                if ws !== current {
                    suppressFollowUntil = Date().addingTimeInterval(1.5)  // don't get dragged there
                    hide(w)
                }
                return
            }
        } else if !pending.isEmpty {
            pending = []
        }
        current.windows.append(w.id)  // new windows open in the active workspace
    }

    // MARK: Save

    func scheduleSave() {
        guard !saveScheduled, collectNew == nil else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.saveScheduled = false
            self?.saveSession()
        }
    }

    func saveSession() {
        guard collectNew == nil else { return }
        // Saved windows still expected to show up stay in the file, so restarting HyprMac
        // during the first minute doesn't lose them.
        let waiting = Date() < restoreDeadline ? pending : []
        var all = workspaces
        for p in waiting where !all.contains(where: { $0 === p.workspace }) { all.append(p.workspace) }

        let session = SavedSession(
            workspaces: all.map { ws in
                SavedWorkspace(
                    name: ws.name,
                    windows: ws.windows.compactMap { id in
                        windows[id].map { SavedWindow(id: $0.id, bundleID: $0.bundleID, title: $0.title, document: $0.document) }
                    } + waiting.filter { $0.workspace === ws }.map(\.info)
                )
            },
            current: currentIndex
        )
        guard let data = try? JSONEncoder().encode(session), data != lastSavedSession else { return }
        try? data.write(to: Self.sessionURL, options: .atomic)
        lastSavedSession = data
    }
}
