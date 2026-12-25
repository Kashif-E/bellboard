import Foundation
import Observation

/// The new session page: which folder, and what Claude should do there.
@MainActor @Observable
final class Start {
    /// The chosen folder, as the engine needs it.
    struct Chosen: Equatable {
        let name: String
        let path: String
        /// Someone works there already, so this one gets a copy of its own.
        let copies: Bool
        let isOpen: Bool
    }

    private(set) var folders: [Folder] = []
    private(set) var arrived = false
    var picked: String?
    /// Typing a path instead of picking.
    var typing = false
    var path = ""
    var task = ""
    /// What Claude may do there without asking. Nil leaves that to its settings.
    var mode: Mode?
    var wantsPath = 0
    var wantsTask = 0

    /// How many are offered before "Another folder".
    static let few = 5

    func begin() {
        (typing, path, mode) = (false, "", nil)
        picked = folders.first?.path
        wantsTask += 1
    }

    func take(_ new: [Folder]) {
        (folders, arrived) = (new, true)
        if picked == nil || !new.contains(where: { $0.path == picked }) { picked = new.first?.path }
        raise()
    }

    /// The one picked from further down the list comes up to where it can be seen.
    private func raise() {
        if let at = folders.firstIndex(where: { $0.path == picked }), at >= Self.few { folders.insert(folders.remove(at: at), at: 0) }
    }

    /// While typing: what matches, wherever it is in the list.
    var offered: [Folder] {
        guard typing else { return Array(folders.prefix(Self.few)) }
        let words = path.trimmed.lowercased(), whole = full(path.trimmed).lowercased()
        guard !words.isEmpty else { return Array(folders.dropFirst(Self.few).prefix(Self.few)) }
        return Array(folders.filter { $0.name.lowercased().contains(words) || $0.path.lowercased().contains(whole) }.prefix(Self.few))
    }

    var place: Folder? { typing ? folders.first { $0.path == typedPath } : folders.first { $0.path == picked } }

    var chosen: Chosen? {
        if let place { return Chosen(name: place.name, path: place.path, copies: place.open && place.git, isOpen: place.open) }
        guard typing, let typedPath else { return nil }
        return Chosen(name: typedPath.fileName, path: typedPath, copies: false, isOpen: false)
    }

    func pick(_ folder: Folder) {
        (picked, typing, path) = (folder.path, false, "")
        raise()
        wantsTask += 1
    }

    func typePath() {
        typing = true
        wantsPath += 1
    }

    private var typedPath: String? {
        let typed = full(path.trimmed)
        guard typed.hasPrefix("/"), typed.count > 1 else { return nil }
        return typed.hasSuffix("/") ? String(typed.dropLast()) : typed
    }

    private func full(_ path: String) -> String { (path as NSString).expandingTildeInPath }

    /// The words beside the buddy.
    var note: String {
        guard let chosen else { return arrived ? "Which folder?" : "" }
        return chosen.copies ? "Ready in a copy of \(chosen.name)" : "Ready in \(chosen.name)"
    }

    func note(_ folder: Folder, at now: Date) -> String {
        guard folder.open else { return folder.used > 0 ? Date(engine: folder.used).words(at: now, today: false) : "" }
        return folder.git ? "Open already, so this gets its own copy" : "Open already. Both would change the same files"
    }
}
