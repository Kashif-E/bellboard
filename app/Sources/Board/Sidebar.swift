import Buddies
import SwiftUI

/// Every session, and the ways to start one, find one, and catch up. A strip of buddies when room is short.
struct Sidebar: View {
    let model: BoardModel
    @FocusState private var finding: Bool

    private var wide: Bool { model.wide }

    var body: some View {
        VStack(spacing: 8) {
            head
            if wide { search }
            rows
            if model.page != .catchUp, !model.elsewhere.isEmpty { due }
        }
        .padding(EdgeInsets(top: 4, leading: 8, bottom: 8, trailing: 8))
        .frame(width: wide ? 270 : 84)
        .glassy(RoundedRectangle(cornerRadius: 20, style: .continuous), tint: Ink.side)
        .padding(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 0))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sessions")
    }

    // MARK: Top

    /// The window's own three buttons stand at its left; `Doorkeeper` puts them there.
    private var head: some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            Color.clear.frame(height: wide ? 36 : 30).frame(maxWidth: .infinity).contentShape(.rect).gesture(WindowDragGesture())
            Sign(symbol: "square.grid.2x2", name: "Grid of all sessions", key: "⌘G", size: 15, weight: .medium, radius: 12, fill: model.showsAll ? Ink.on : nil) { model.perform(.grid) }
                .disabled(!model.can(.grid))
                .accessibilityAddTraits(model.showsAll ? .isSelected : [])
            Sign(symbol: "tray", name: "Catch up", key: "⌘E", size: 16, weight: .medium, radius: 12, fill: model.page == .catchUp ? Ink.on : nil) { model.perform(.catchUp) }
                .disabled(model.order.isEmpty)
            Sign(symbol: "plus", name: "New session", key: "⌘N", size: 17, radius: 12, fill: model.page == .start ? Ink.on : nil) { model.perform(.newSession) }
        }
        .padding(.trailing, wide ? 2 : 0)
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium)).foregroundStyle(.soft)
            TextField("Search", text: Binding(get: { model.query }, set: { model.query = $0 }), prompt: Text(verbatim: ""))
                .modifier(Prompt(words: "Search", empty: model.query.isEmpty))
                .textFieldStyle(.plain).font(.body14).foregroundStyle(.ink)
                .focused($finding)
                .accessibilityLabel("Search")
                .onSubmit {
                    guard let first = model.found.first else { return model.openResume(model.query.trimmed) }
                    model.query = ""
                    model.go(to: first.id)
                }
            if !model.query.isEmpty {
                Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.soft) }
                    .buttonStyle(.plain).help("Clear (esc)").accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.ink(finding ? Ink.ring : Ink.line), lineWidth: finding ? 1.5 : 1).allowsHitTesting(false) }
        .padding(EdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 4))
        .onChange(of: model.wantsFind) { finding = true }
        .onAppear { if model.finding { finding = true } }
        .onChange(of: finding) { if model.finding != finding { model.finding = finding } }
        .onChange(of: model.finding) { if !model.finding { finding = false } }
    }

    // MARK: Sessions

    private var rows: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.found) { SessionRow(model: model, talk: $0, wide: wide) }
                    if wide, model.found.isEmpty, model.ready {
                        Text(model.order.isEmpty ? "Your sessions will be listed here." : "Nothing found.")
                            .font(.small).foregroundStyle(.soft).padding(.top, 20).frame(maxWidth: .infinity)
                        if model.searching {
                            Button("Search earlier ones") { model.openResume(model.query.trimmed) }.buttonStyle(Pill(height: 32, inset: 14)).padding(.top, 8)
                        }
                    }
                }
                .overlay(alignment: .topLeading) { mark }
            }
            .scrollIndicators(.never)
            .clipShape(.rect(cornerRadius: 14))
            .onChange(of: model.front) { if let front = model.front { reader.scrollTo(front) } }
        }
        .frame(maxHeight: .infinity)
    }

    /// Where a carried session would land.
    @ViewBuilder private var mark: some View {
        if case .row(let before) = model.drag?.landing {
            GeometryReader { area in
                let top = area.frame(in: .named("board")).minY
                let line = before.flatMap { model.rowFrames[$0]?.minY } ?? model.order.last.flatMap { model.rowFrames[$0]?.maxY } ?? top
                Capsule().fill(Color.ink(Ink.ring)).frame(height: 2).padding(.horizontal, 8).offset(y: max(0, line - top - 2))
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: Whoever waits out of sight

    private var due: some View {
        let waiting = model.elsewhere
        let words = waiting.count == 1 ? "\(waiting.first.flatMap { model.talks[$0]?.session.name } ?? "One") needs you" : "\(waiting.count) need you"
        return Button { model.perform(.nextWaiting) } label: {
            HStack(spacing: 9) {
                Dot()
                if wide {
                    Text(words).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    Text("⌘J").font(.small)
                } else {
                    Text("\(waiting.count)").monospacedDigit()
                }
            }
            .font(.bold14).foregroundStyle(.due)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(Quiet(radius: 14, fill: Ink.dueFill))
        .help("Go to whoever is waiting (⌘J)")
        .accessibilityLabel("\(words). Go there")
    }
}

private struct SessionRow: View {
    let model: BoardModel, talk: Talk, wide: Bool

    var body: some View {
        let session = talk.session, ask = talk.ask
        let front = model.front == talk.id, shown = model.shows(talk.id)
        let failed = session.state == .failed
        let dot: (NSColor, String)? = ask != nil ? (Ink.dueDot, "Needs you") : session.unread && !model.reading.contains(talk.id) ? (failed ? Ink.bad : Ink.ink, "Not read yet") : nil
        Button { model.go(to: talk.id) } label: {
            HStack(spacing: 10) {
                BuddyView(session.buddy, talk.act(), size: 2, bust: true, still: true)
                    .overlay(alignment: .topTrailing) { if !wide, let dot { Dot(color: dot.0, name: dot.1).offset(x: 4, y: -4) } }
                if wide {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(session.name).font(.bold14).foregroundStyle(.ink).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                            if !talk.working, session.touched > 0 {
                                Text(Date(engine: session.touched).words(at: model.clock.now()))
                                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(shown ? Color.soft : .faint).fixedSize()
                            }
                        }
                        .frame(height: 21)
                        HStack(spacing: 8) {
                            Text(talk.ask == nil && session.ask != nil ? "Carrying on" : session.state == .ready ? session.going.told ?? session.short : session.short)
                                .font(.small).foregroundStyle(failed ? Color.bad : ask != nil ? .due : .soft)
                                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            if let dot { Dot(color: dot.0, name: dot.1) }
                        }
                        .frame(height: 19.5)
                    }
                }
            }
            .padding(EdgeInsets(top: 0, leading: wide ? 6 : 10, bottom: 0, trailing: wide ? 12 : 10))
            .frame(maxWidth: .infinity, minHeight: 62)
        }
        .buttonStyle(Quiet(radius: 14, fill: shown ? front ? Ink.on : Ink.half : nil))
        .opacity(model.drag?.id == talk.id ? 0.4 : 1)
        .modifier(Carried(model: model, id: talk.id))
        .help(wide ? "" : session.name)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(shown ? .isSelected : [])
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("board")) }) { model.rowFrames[talk.id] = $0 }
        .contextMenu {
            Button("Open") { model.go(to: talk.id) }
            if model.roomy, !shown { Button("Open Beside") { model.openBeside(talk.id) } }
            if shown, !model.single { Button("Take Out of View") { model.closePane(talk.id) } }
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: session.folder)]) }
            Button("Close Session") { model.close(talk.id) }
        }
    }
}

/// What stands in an empty field. The field's own prompt turns a paler grey than it was given once it stands on glass.
struct Prompt: ViewModifier {
    let words: String, empty: Bool
    /// Letters are being put together, such as an accent waiting for its vowel. The field shows them before it has them.
    @State private var composing = false

    func body(content: Content) -> some View {
        content
            .background(alignment: .leading) {
                if empty, !composing { Text(words).foregroundStyle(.soft).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { note in
                guard let editor = note.object as? NSTextView, editor.isFieldEditor else { return }
                composing = editor.hasMarkedText()
            }
    }
}
