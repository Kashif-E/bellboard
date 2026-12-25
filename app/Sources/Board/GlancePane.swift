import Buddies
import SwiftUI

/// A session in a pane too small to read in: who it is, and the last thing that matters. What stands here does not
/// count as read.
struct GlancePane: View {
    let model: BoardModel, talk: Talk
    let size: CGSize
    @State private var over = false

    private var isFront: Bool { model.front == talk.id }
    /// A question needs the box's room too, unless something is written already. That box is there in front or not, so
    /// the answers stay where they are when they are clicked.
    private var writes: Bool { !talk.session.terminal && Panes.hasBox(size) && (talk.ask == nil ? isFront : !talk.unsent.isEmpty) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            Group { if let ask = talk.ask { question(ask) } else { said } }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if writes { box }
        }
        .padding(EdgeInsets(top: 10, leading: 16, bottom: writes ? 10 : 14, trailing: 16))
        .frame(width: size.width, height: size.height)
        .background { if over { Color.ink(Ink.half) } }
        .background(Color.page)
        .overlay { if isFront { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.ink(Ink.ring), lineWidth: 1.5).padding(4).allowsHitTesting(false) } }
        .clipped()
        .contentShape(.rect)
        .onHover { over = $0 }
        .animation(.easeOut(duration: 0.12), value: over)
        .onTapGesture(count: 2) { model.enlarge(talk.id) }
        .help(isFront ? "Double-click to enlarge (⇧⌘↩)" : "Double-click to enlarge")
        .dropDestination(for: URL.self) { urls, _ in
            model.attach(urls.filter(\.isFileURL).map { $0.path(percentEncoded: false) }, to: talk.id)
        }
        .contextMenu {
            Button("Enlarge") { model.enlarge(talk.id) }
            Button("Take Out of View") { model.closePane(talk.id) }
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: talk.session.folder)]) }
            Button("Close Session") { model.close(talk.id) }
        }
        .environment(\.larger, model.larger)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(talk.session.name)
        .accessibilityAction(named: "Enlarge") { model.enlarge(talk.id) }
    }

    // MARK: Who

    private var header: some View {
        // The name matters more than the word for a dot.
        ViewThatFits(in: .horizontal) { header(state(true)); header(state(false)) }
            .frame(height: 28)
            .contentShape(.rect)
            .modifier(Carried(model: model, id: talk.id))
    }

    private func header(_ state: some View) -> some View {
        HStack(spacing: 8) {
            BuddyView(talk.session.buddy, talk.act(), size: 1, bust: true, still: true)
            Text(talk.session.name).font(.bold14).foregroundStyle(isFront ? Color.ink : .soft).lineLimit(1).truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            ZStack(alignment: .trailing) {
                state.opacity(over ? 0 : 1)
                if over {
                    HStack(spacing: 0) {
                        Sign(symbol: "arrow.up.left.and.arrow.down.right", name: "Enlarge", key: isFront ? "⇧⌘↩" : "", size: 12, frame: 28, radius: 9) { model.enlarge(talk.id) }
                        Sign(symbol: "xmark", name: "Take out of view", key: isFront ? "⌥⌘W" : "", size: 12, frame: 28, radius: 9) { model.closePane(talk.id) }
                    }
                    .padding(.trailing, -8)
                }
            }
            .layoutPriority(1)
        }
    }

    private func state(_ worded: Bool) -> some View {
        HStack(spacing: 7) {
            if worded || talk.ask == nil && !talk.session.unread {
                Text(talk.word).font(.small).foregroundStyle(talk.ask != nil ? Color.due : talk.session.state == .failed ? .bad : .soft)
            }
            if talk.ask != nil { Dot(name: worded ? nil : talk.word) } else if talk.session.unread { Dot(color: talk.session.state == .failed ? Ink.bad : Ink.ink, name: worded ? "Not read yet" : "\(talk.word), not read yet") }
        }
        .fixedSize()
    }

    // MARK: What

    /// As much as there is room for, ended at a word.
    private var said: some View {
        TimelineView(.everyMinute) { _ in said(at: model.clock.now()) }
    }

    private func said(at now: Date) -> some View {
        let (first, second) = talk.glance(at: now)
        return VStack(alignment: .leading, spacing: 4) {
            if !first.isEmpty { Text(first).foregroundStyle(talk.isBad ? Color.bad : talk.session.state == .asleep ? .soft : .ink).layoutPriority(1) }
            if !second.isEmpty { Text(second).foregroundStyle(.soft) }
        }
        .letters(14).lineSpacing(3)
    }

    @ViewBuilder private func question(_ ask: Ask) -> some View {
        if ask.isShort {
            ViewThatFits(in: .vertical) {
                whole(ask).onChange(of: ask, initial: true) { talk.whole = ask.id }
                cut(ask)
            }
        } else {
            cut(ask)
        }
    }

    private func title(_ words: String) -> some View { Text(words).letters(14, .semibold).foregroundStyle(.ink).lineSpacing(2).accessibilityAddTraits(.isHeader) }

    /// All of it, with its answers.
    private func whole(_ ask: Ask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            title(ask.title).fixedSize(horizontal: false, vertical: true)
            if let why = ask.why { Text(why).letters(13).foregroundStyle(.soft).fixedSize(horizontal: false, vertical: true) }
            if case .questions(_, let all) = ask, let one = all.first {
                Options(talk: talk, question: one, live: true, tall: 36) { model.pick($0, in: talk) }.padding(.horizontal, -10)
            } else {
                Text(ask.detail).letters(12, .regular, .monospaced).foregroundStyle(.ink).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                HStack(spacing: 8) {
                    Button(ask.yes) { model.answer(talk, .allow) }.buttonStyle(Pill(strong: true, height: 32, inset: 13)).help(isFront ? "\(ask.yes) (⌘↩)" : "")
                    Button("Don’t allow") { model.answer(talk, .deny(words: nil)) }.buttonStyle(Pill(height: 32, inset: 13)).help(isFront ? "Don’t allow (esc)" : "")
                }
            }
        }
    }

    /// Not all of it is here, so it is answered where it is.
    private func cut(_ ask: Ask) -> some View {
        ViewThatFits(in: .vertical) {
            cut(ask, ask.detail)
            cut(ask, ask.detail, lines: 3)
            cut(ask, ask.detail.replacing("\n", with: " · "), lines: 2)
            cut(ask, ask.detail.replacing("\n", with: " · "), lines: 1)
            cut(ask, "")
        }
        .onChange(of: ask, initial: true) { talk.whole = nil }
    }

    private func cut(_ ask: Ask, _ detail: String, lines: Int? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            title(ask.title).layoutPriority(1)
            if !detail.isEmpty { Text(detail).letters(ask.isCode ? 12 : 13, .regular, ask.isCode ? .monospaced : .default).foregroundStyle(.soft).lineSpacing(2).lineLimit(lines) }
            Spacer(minLength: 2)
            Button("Answer") { model.enlarge(talk.id) }.buttonStyle(Pill(strong: true, height: 32, inset: 13)).help("Enlarge to answer")
        }
    }

    private var box: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let ask = talk.ask, !talk.unsent.isEmpty { Text(ask.sending).font(.small).foregroundStyle(.soft).padding(.leading, 2) }
            MessageBox(model: model, talk: talk, small: true).glassy(RoundedRectangle(cornerRadius: 26, style: .circular))
        }
        .padding(.horizontal, -6)
    }
}

extension Talk {
    /// How it is, in a word.
    fileprivate var word: String {
        if ask != nil { return "Needs you" }
        return switch session.state {
        case .asleep: "Asleep"
        case .starting: "Starting"
        case .working: "Working"
        case .asking: "Carrying on"
        case .ready: "Ready"
        case .stopped: "Stopped"
        case .failed: "Failed"
        }
    }

    /// What it does while it works, otherwise what it said last. What went wrong comes before that.
    fileprivate func glance(at now: Date) -> (String, String) {
        if let trouble { return (trouble, "") }
        if session.terminal { return ("On Claude’s own screen", "") }
        if let refused { return (refused, "") }
        return switch session.state {
        case .working: (status(at: now), session.going.told ?? "")
        case .failed: (session.flag.prefix(1).uppercased() + session.flag.dropFirst(), gist)
        case .ready: (gist.isEmpty ? "Ready when you are" : gist, session.background.map { "“\($0)” is still running" } ?? "")
        case .asleep, .starting, .asking, .stopped: (gist, "")
        }
    }
}

extension Ask {
    /// It may stand in a small pane if there is room: nothing to read through first, and one answer is enough.
    fileprivate var isShort: Bool {
        switch self {
        case .permission(let p): p.lines.isEmpty
        case .plan: false
        case .questions(_, let all): all.count == 1 && all.first?.several == false
        case .trust: true
        }
    }

    fileprivate var isCode: Bool { switch self { case .permission, .trust: true; case .plan, .questions: false } }
    fileprivate var yes: String { if case .trust = self { "Allow" } else { "Allow once" } }

    /// What it is about, under its title.
    fileprivate var detail: String {
        switch self {
        case .permission(let p): Phrase.whole(p.detail.tilde)
        case .plan(_, let text): Markdown.lay(text, size: 13).string.replacing(/\t+/, with: " ")
        case .questions(_, let all): all.first?.options.map(\.label).joined(separator: "\n") ?? ""
        case .trust(_, let folder): folder.tilde
        }
    }
}
