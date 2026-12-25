import Buddies
import Foundation
import Observation
import SwiftUI

/// The page with every earlier conversation: find one, and carry on where it was left.
@MainActor @Observable
final class Resume {
    struct Found: Equatable, Identifiable {
        let id: SessionID
        let title: String
        /// The first thing the person wrote, when the title is not that already.
        let said: String
        let folder: Place
        let used: Double
        let stands: Stands

        var isFree: Bool { if case .elsewhere = stands { false } else { true } }
    }

    struct Place: Equatable {
        let name: String
        let path: String
    }

    /// Where a conversation is now.
    enum Stands: Equatable {
        case asleep
        /// On the board already.
        case here
        /// Running in another app, such as Terminal.
        case elsewhere(app: String)
    }

    var query = "" { didSet { if query != oldValue { picked = nil } } }
    /// Moved to with the arrow keys. Without one, the first that can go on here is meant.
    private(set) var picked: SessionID?
    var wantsKeys = 0
    /// Goes up with every arrow key, so that the choice can be read out.
    private(set) var moves = 0

    func begin(_ words: String) {
        (query, picked) = (words, nil)
        wantsKeys += 1
    }

    /// By name and not by place: the list may grow at the top while someone looks at it.
    func current(in found: [Found]) -> Found? { found.first { $0.id == picked } ?? found.first(where: \.isFree) ?? found.first }

    func move(_ by: Int, in found: [Found]) {
        guard let current = current(in: found), let at = found.firstIndex(of: current) else { return }
        picked = found[min(max(at + by, 0), found.count - 1)].id
        moves += 1
    }

    func stay(in found: [Found]) { picked = current(in: found)?.id }

    /// Newest first, each with everything it can be found by, made once when the list arrives and not at every letter.
    private(set) var all: [(one: Found, words: String)] = []

    func take(_ folders: [Folder]) {
        let names = Dictionary(grouping: folders, by: \.name)
        all = folders.flatMap { folder in
            let path = folder.path.tilde
            let place = Place(name: names[folder.name, default: []].count > 1 ? path : folder.name, path: folder.path)
            return folder.earlier.map {
                let one = Found(id: $0.id, title: $0.title, said: $0.said, folder: place, used: $0.used, stands: $0.elsewhere.map { .elsewhere(app: $0) } ?? .asleep)
                return (one: one, words: Self.words(one))
            }
        }
        .sorted { $0.one.used > $1.one.used }
    }

    /// Capitals and accents do not matter.
    static func plain(_ words: String) -> String { words.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }

    static func words(_ one: Found) -> String { plain([one.title, one.said, one.folder.name, one.folder.path.tilde].joined(separator: "\n")) }

    /// Every word has to be somewhere in it. An id counts too, as after `claude --resume`.
    static func holds(_ one: Found, _ words: String, _ wanted: [Substring]) -> Bool {
        wanted.allSatisfy { words.contains($0) || ($0.count >= 6 && one.id.hasPrefix($0)) }
    }

    /// What follows "/resume" or "/continue" in a message box, which mean this page as they do in Claude Code. Nil for anything else.
    static func asked(_ words: String) -> String? {
        let parts = words.trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let first = parts.first, ["/resume", "/continue"].contains(first) else { return nil }
        return parts.count > 1 ? String(parts[1]) : ""
    }
}

extension BoardModel {
    /// Newest first, with those closed a moment ago. Those on the board only come up when they are looked for.
    var resumable: [Resume.Found] {
        let wanted = Resume.plain(resume.query).split(whereSeparator: \.isWhitespace)
        let earlier = resume.all.filter { talks[$0.one.id] == nil && Resume.holds($0.one, $0.words, wanted) }.map(\.one)
        let here = wanted.isEmpty ? [] : order.compactMap { talks[$0] }.map { found($0, .here) }
        let known = (here + justClosed.map { found($0, .asleep) }).filter { Resume.holds($0, Resume.words($0), wanted) }
        return known.isEmpty ? earlier : (earlier + known).sorted { $0.used > $1.used }
    }

    private func found(_ talk: Talk, _ stands: Resume.Stands) -> Resume.Found {
        let session = talk.session
        let said = talk.items.lazy.compactMap { if case .you(let text, _) = $0 { text.trimmed.split(separator: "\n").first.map(String.init) } else { nil } }.first ?? ""
        let title = session.title ?? (said.isEmpty ? session.name : said)
        return Resume.Found(id: session.id, title: title, said: said == title ? "" : said, folder: .init(name: session.name, path: session.folder), used: session.touched, stands: stands)
    }

    /// The one that comes when it is opened.
    func buddy(of one: Resume.Found) -> Buddy {
        talks[one.id]?.session.buddy ?? closed.last { $0.id == one.id }?.buddy ?? Buddy.next(for: one.folder.path, here: talks.values.map(\.session.buddy))
    }

    func carryOn(_ one: Resume.Found) {
        if order.contains(one.id) { return go(to: one.id) }
        if talks[one.id] != nil { return bringBack(one.id) }
        // Also when it was running elsewhere a moment ago: the engine looks again, and says so if it still is.
        wake(one.id, in: one.folder.path)
    }
}

struct ResumePage: View {
    let model: BoardModel

    private var resume: Resume { model.resume }

    var body: some View {
        let found = model.resumable, current = resume.current(in: found)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 20) {
                Text("Carry on where you left off").font(.heading(26)).tracking(-0.52).accessibilityAddTraits(.isHeader)
                Search(resume: resume)
            }
            .frame(maxWidth: 592, alignment: .leading)
            .padding(EdgeInsets(top: 72, leading: 24, bottom: 14, trailing: 24))
            .frame(maxWidth: .infinity)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(found) { Row(model: model, one: $0, on: $0.id == current?.id) }
                        // Until they are here there is nothing true to say about them.
                        if found.isEmpty, model.start.arrived { nothing }
                    }
                    .frame(maxWidth: 620)
                    .padding(EdgeInsets(top: 0, leading: 10, bottom: 24, trailing: 10))
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: current?.id, initial: true) { if let id = current?.id { reader.scrollTo(id) } }
            }
        }
        // The keyboard stays in the field, so what happens in the list has to be said.
        .onChange(of: resume.moves) { if let current { AccessibilityNotification.Announcement("\(current.title), \(current.folder.name), \(current.note(at: model.clock.now()))").post() } }
        .onChange(of: found.count) {
            guard !resume.query.trimmed.isEmpty else { return }
            AccessibilityNotification.Announcement(found.isEmpty ? "Nothing found" : "\(found.count) found").post()
        }
        .foregroundStyle(.ink)
    }

    private var nothing: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(resume.query.trimmed.isEmpty ? "No earlier conversations yet." : "Nothing found.").font(.system(size: 15))
            Text("Claude Code deletes conversations after 30 days, unless its settings say otherwise.").font(.small).foregroundStyle(.soft)
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 0, trailing: 14))
    }

    private struct Search: View {
        @Bindable var resume: Resume
        @FocusState private var focused: Bool

        var body: some View {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(.soft)
                TextField("Search earlier conversations", text: $resume.query, prompt: Text(verbatim: ""))
                    .modifier(Prompt(words: "Search what it was about, or the folder", empty: resume.query.isEmpty))
                    .textFieldStyle(.plain).font(.system(size: 15)).foregroundStyle(.ink)
                    .focused($focused)
                if !resume.query.isEmpty {
                    Button { resume.query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.soft) }
                        .buttonStyle(.plain).help("Clear (esc)").accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.ink(focused ? Ink.ring : Ink.line), lineWidth: focused ? 1.5 : 1).allowsHitTesting(false) }
            .onChange(of: resume.wantsKeys) { focused = true }
            .onAppear { focused = true }
        }
    }

    private struct Row: View {
        let model: BoardModel, one: Resume.Found, on: Bool

        var body: some View {
            Button { model.carryOn(one) } label: {
                HStack(spacing: 12) {
                    BuddyView(model.buddy(of: one), model.talks[one.id]?.act() ?? (one.isFree ? .sleep : .rest), size: 2, bust: true, still: true)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(one.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            Text(one.note(at: model.clock.now())).font(.small).foregroundStyle(.soft).fixedSize()
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(one.folder.name).foregroundStyle(.ink).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                            if !one.said.isEmpty { Text(one.said).foregroundStyle(.soft).lineLimit(1) }
                            Spacer(minLength: 0)
                        }
                        .font(.small)
                    }
                }
                .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 60)
            }
            .buttonStyle(Quiet(radius: 14, fill: on ? Ink.on : nil))
            .help(one.folder.path.tilde)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

extension Resume.Found {
    /// Where it is, or when it was used last.
    fileprivate func note(at now: Date) -> String {
        switch stands {
        case .here: "On the board"
        case .elsewhere(let app): "Open in \(app)"
        case .asleep: Date(engine: used).words(at: now, today: false)
        }
    }
}
