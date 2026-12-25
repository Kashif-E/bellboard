import Buddies
import Screen
import SwiftUI

/// One session: what was said, and a box to say more.
struct PaneView: View {
    let model: BoardModel, talk: Talk
    let width: CGFloat, height: CGFloat
    @State private var box: CGFloat = 56
    /// The part of it that is for writing.
    @State private var writing: CGFloat = 56
    @Environment(\.accessibilityReduceMotion) private var calm

    private var snug: Bool { !model.single || model.isReviewing }
    private var size: CGFloat { CGFloat((snug ? 15 : 17) + model.step) }
    private var perch: CGFloat { snug ? 2 : 3 }
    private var isFront: Bool { model.front == talk.id }
    private var listening: Bool { model.voice?.id == talk.id }
    /// The question needs the room the buddy stands in.
    private var tight: Bool { talk.ask != nil && !listening && 78 + perch * 28 + box + 18 > height }

    var body: some View {
        ZStack(alignment: .top) {
            if talk.session.terminal {
                ScreenView(frame: talk.frame, focused: isFront && talk.ask == nil, wantsKeys: talk.wantsKeys) { model.pass($0, to: talk.id) }
                    .padding(EdgeInsets(top: 78, leading: 24, bottom: 12, trailing: 12))
            } else {
                Conversation(talk: talk, size: size, larger: model.larger, foot: 18 + box + (tight ? 0 : perch * 28) + 16, read: canRead ? { model.read($0, of: talk.id) } : nil)
                    .id(talk.id)
            }
            if !talk.session.terminal || talk.ask != nil { dock.frame(maxHeight: .infinity, alignment: .bottom) }
            header
        }
        .background(Color.page)
        .contentShape(.rect)
        .dropDestination(for: URL.self) { urls, _ in
            model.attach(urls.filter(\.isFileURL).map { $0.path(percentEncoded: false) }, to: talk.id)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(talk.session.name)
    }

    private var canRead: Bool { model.single && isFront }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            HStack(spacing: 10) {
                Text(talk.session.name)
                    .font(.system(size: 15, weight: .semibold)).tracking(-0.15)
                    .foregroundStyle(isFront ? Color.ink : .soft)
                    .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    .accessibilityAddTraits(.isHeader)
                Text(under).font(.small).foregroundStyle(.soft).lineLimit(1).truncationMode(.tail)
                    .contentTransition(.opacity).animation(.easeOut(duration: 0.15), value: under)
                Spacer(minLength: 0)
            }
            .frame(height: 36)
            .contentShape(.rect)
            .modifier(Carried(model: model, id: talk.id, on: !model.single))
            cluster
        }
        .padding(EdgeInsets(top: 14, leading: snug || talk.session.terminal ? 24 : max(24, ((width - ConversationView.widest) / 2).rounded()), bottom: 0, trailing: 14))
        .frame(height: 78, alignment: .top)
        .background {
            LinearGradient(stops: [.init(color: .page, location: 0.66), .init(color: .ink(Ink.page.withAlphaComponent(0)), location: 1)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
    }

    private var under: String {
        if talk.session.terminal { return "Claude’s own screen" }
        if let above = talk.above { return "“\(above.replacingOccurrences(of: "\n", with: " "))”" }
        return talk.session.branch ?? (talk.session.copy ? "its own copy" : "")
    }

    private var cluster: some View {
        HStack(spacing: 2) {
            if model.roomy, model.single, !model.isReviewing {
                Sign(symbol: "rectangle.split.2x1", name: "Open another beside it", key: "⌘D", size: 15) { model.perform(.splitRight) }
                Sign(symbol: "sidebar.right", name: "Plan and changes", key: "⌥⌘P", size: 15, fill: model.showsDetails ? Ink.on : nil) { model.perform(.details) }
                    .accessibilityValue(model.showsDetails ? "Shown" : "Hidden")
            }
            more
            if !model.single { Sign(symbol: "xmark", name: "Take out of view", key: "⌥⌘W", size: 14) { model.closePane(talk.id) } }
            else if model.arrangement != model.panes, model.roomy { Sign(symbol: "arrow.down.right.and.arrow.up.left", name: "Back to its size", key: "⇧⌘↩", size: 14) { model.perform(.enlargePane) } }
        }
        .padding(.horizontal, 4)
        .glassy(Capsule(style: .circular))
    }

    private var more: some View {
        Menu {
            Button(talk.session.terminal ? "Show the Conversation" : "Show Claude’s Own Screen") { model.touch(talk.id); model.perform(.terminal) }
                .keyboardShortcut(key("t", [.command, .option])).disabled(!talk.session.terminal && (talk.working || talk.ask != nil))
            Divider()
            Button("Larger Text") { model.resize(1) }.keyboardShortcut(key("+"))
            Button("Smaller Text") { model.resize(-1) }.keyboardShortcut(key("-"))
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: talk.session.folder)]) }
            Button("Close Session") { model.close(talk.id) }.keyboardShortcut(key("w"))
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 15, weight: .medium)).foregroundStyle(.ink).frame(width: 36, height: 36)
        }
        .menuStyle(.button).buttonStyle(Quiet(radius: 18)).menuIndicator(.hidden)
        .help("More").accessibilityLabel("More")
    }

    /// Only one pane's menu may listen for keys.
    private func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = .command) -> KeyboardShortcut? {
        isFront ? KeyboardShortcut(key, modifiers: modifiers) : nil
    }

    // MARK: What stands at the foot

    private var dock: some View {
        // Reading further up, the buddy steps aside for the way back.
        let away = talk.away && !listening && talk.ask == nil
        return VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                if tight { EmptyView() } else if away { latest.transition(.opacity) } else { buddy.transition(calm ? .opacity : .opacity.combined(with: .offset(y: 8))) }
            }
            .animation(calm ? nil : .easeOut(duration: 0.18), value: away)
            VStack(spacing: 0) {
                if let ask = talk.ask, !listening {
                    AskCard(model: model, talk: talk, ask: ask, snug: snug, room: max(120, height - 78 - 18 - 1 - (talk.session.terminal ? 0 : writing)))
                    Rectangle().fill(Color.ink(Ink.line)).frame(height: 1)
                }
                if !talk.session.terminal { MessageBox(model: model, talk: talk).onGeometryChange(for: CGFloat.self, of: \.size.height) { writing = $0 } }
            }
            .overlay { if isFront, !model.single { RoundedRectangle(cornerRadius: 26, style: .circular).strokeBorder(Color.ink(Ink.ring), lineWidth: 1.5).allowsHitTesting(false) } }
            .glassy(RoundedRectangle(cornerRadius: 26, style: .circular))
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { box = $0 }
        }
        .background(alignment: .bottom) { if talk.away { ground(away) } }
        .frame(maxWidth: 624)
        .padding(EdgeInsets(top: 78, leading: 16, bottom: 18, trailing: 16))
    }

    /// Too narrow for the words beside the buddy and those of its buttons. What a session says for itself comes first.
    private func narrow(_ least: Int) -> Bool { width < CGFloat(least + 20 * model.step) }

    private var buddy: some View {
        HStack(alignment: .bottom, spacing: 10) {
            BuddyView(talk.session.buddy, talk.act(listening: listening), size: perch)
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                TimelineView(.everyMinute) { _ in
                    let words = listening ? model.voice?.words(working: talk.working) ?? "" : talk.status(at: model.clock.now())
                    Text(words)
                        .font(.small).foregroundStyle(talk.isBad && !listening ? Color.bad : .soft)
                        .lineLimit(narrow(400) ? 4 : 3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .help(talk.isBad ? words : "")
                }
                if listening, talk.working {
                    // Its shape is taller than its words, which stand on the same line as the others.
                    Button { model.stop(talk.id) } label: { Text("Stop Claude").font(.small).underline().foregroundStyle(.ink).padding(.horizontal, 8).frame(height: 32) }
                        .buttonStyle(Quiet()).padding(.vertical, -8)
                }
            }
            .padding(.bottom, 12)
            Spacer(minLength: 0)
            if !listening {
                HStack(spacing: 0) {
                    if !talk.session.work.isEmpty { WorkMenu(model: model, talk: talk, brief: narrow(400)) }
                    ModeMenu(mode: talk.session.mode, brief: narrow(talk.session.work.isEmpty ? 400 : 500)) { mode in mode.map { model.choose($0, for: talk) } }
                }
                .padding(.bottom, 4)
            }
        }
        .padding(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 6))
    }

    private var latest: some View {
        Button { talk.latest += 1 } label: {
            HStack(spacing: 7) {
                Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold))
                Text("Latest").font(.small)
            }
            .foregroundStyle(.ink)
            .padding(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 16)).frame(height: 36)
        }
        .buttonStyle(.plain)
        .glassy(Capsule(style: .circular), touch: true)
        .help("Go to the latest (⌘↓)")
        .padding(EdgeInsets(top: 44, leading: 0, bottom: 12, trailing: 0))
        .frame(maxWidth: .infinity)
    }

    /// Reading further up, the text ends above the box instead of running on behind it.
    private func ground(_ latest: Bool) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.ink(Ink.page.withAlphaComponent(0)), .page], startPoint: .top, endPoint: .bottom).frame(height: latest ? 64 : 32)
            Color.page.frame(height: 18 + box + (latest ? 28 : perch * 28))
        }
        .padding(EdgeInsets(top: 0, leading: -8, bottom: -18, trailing: -8))
        .allowsHitTesting(false)
    }
}

extension BoardModel {
    /// Keys, mouse and size of Claude's own screen, on their way to it.
    func pass(_ act: ScreenAct, to id: SessionID) {
        switch act {
        case .type(let text, let paste): send(.type(id: id, text: text, paste: paste))
        case .key(let key, let shift, let control, let option, let command):
            send(.key(id: id, key: key, shift: shift, control: control, option: option, command: command))
        case .mouse(let act, let column, let line, let clicks, let shift, let option, let control):
            let act: MouseAct = switch act { case .press: .press; case .drag: .drag; case .release: .release; case .move: .move }
            send(.mouse(id: id, act: act, column: column, line: line, clicks: clicks, shift: shift, option: option, control: control))
        case .scroll(let lines, let column, let line): send(.scroll(id: id, lines: lines, column: column, line: line))
        case .resize(let columns, let lines): send(.resize(id: id, columns: columns, lines: lines))
        case .copy: send(.copy(id: id))
        case .open(let url):
            if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
        }
    }
}

/// Lets a session be picked up and carried to another place on the board.
struct Carried: ViewModifier {
    let model: BoardModel, id: SessionID
    var on = true

    func body(content: Content) -> some View {
        if on {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .named("board"))
                    .onChanged { model.carry(id, to: $0.location) }
                    .onEnded { _ in model.drop() })
        } else {
            content.gesture(WindowDragGesture())
        }
    }
}
