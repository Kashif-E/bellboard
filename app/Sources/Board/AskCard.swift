import SwiftUI

/// What a session wants to know, on top of its message box.
struct AskCard: View {
    let model: BoardModel, talk: Talk, ask: Ask
    /// Two panes or a review leave less room.
    let snug: Bool
    /// How tall it may be. What does not fit scrolls, and the answers stay in sight.
    let room: CGFloat

    private var larger: CGFloat { model.larger }

    var body: some View { card.frame(maxHeight: room).fixedSize(horizontal: false, vertical: true).environment(\.larger, larger) }

    @ViewBuilder private var card: some View {
        switch ask {
        case .permission(let p):
            YesNo(title: p.title, why: ask.why, yes: "Allow once", no: "Don’t allow", always: p.always, answer: answer) {
                if p.lines.isEmpty {
                    if !p.detail.isEmpty { Code(text: p.detail, size: 14) }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        if !p.detail.isEmpty { Text(p.detail.tilde).letters(12, .regular, .monospaced).foregroundStyle(.soft).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(.leading, 17) }
                        DiffText(lines: p.lines, foot: 0).frame(height: min(CGFloat(p.lines.count) * DiffText.line(larger), 215)).padding(.vertical, 8)
                            .background(.wash, in: .rect(cornerRadius: 10)).clipShape(.rect(cornerRadius: 10))
                    }
                    .padding(.top, -8)
                }
            }
        case .plan(_, let text):
            YesNo(title: ask.title, why: nil, yes: "Go ahead", no: "Not yet", always: nil, answer: answer) {
                Capped(300) { Prose(text: Markdown.lay(text, size: 14 + larger), folder: talk.session.folder) }
            }
        case .trust(_, let folder):
            YesNo(title: ask.title, why: ask.why, yes: "Allow", no: "Don’t allow", always: nil, answer: answer) {
                Code(text: folder.tilde, size: 13)
            }
        case .questions: Questions(model: model, talk: talk)
        }
    }

    private func answer(_ reply: Reply) { model.answer(talk, reply) }
}

/// The exact command, address or path, whole.
struct Code: View {
    let text: String
    var size: CGFloat = 13
    @Environment(\.larger) private var larger

    var body: some View {
        Capped(170) { Prose(text: Prose.plain(text, .mono(size + larger), line: ((size + larger) * 1.5).rounded())) }
            .padding(.horizontal, 14).padding(.vertical, size > 13 ? 11 : 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.wash, in: .rect(cornerRadius: 10))
    }
}

/// As tall as what is in it, up to a point. Past that it scrolls.
struct Capped<Content: View>: View {
    let most: CGFloat
    let content: Content

    init(_ most: CGFloat, @ViewBuilder content: () -> Content) { (self.most, self.content) = (most, content()) }

    var body: some View {
        Roomy { content }
            .frame(maxHeight: most)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Scrolls when there is less room than it needs.
private struct Roomy<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
    }
}

private struct Heading: View {
    let title: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Dot().alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            Text(title).letters(15, .semibold).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct YesNo<Content: View>: View {
    let title: String, why: String?, yes: String, no: String, always: String?
    let answer: (Reply) -> Void
    @ViewBuilder let content: Content
    @Environment(\.larger) private var larger

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Roomy {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Heading(title: title)
                        if let why { Text(why).letters(13).foregroundStyle(.soft).padding(.leading, 17).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                    }
                    content
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { choices; Spacer(minLength: 12); forever.padding(.horizontal, 8) }
                VStack(alignment: .leading, spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { choices }
                        HStack(spacing: 8) { choices(keys: false) }
                    }
                    forever
                }
            }
            .layoutPriority(1)
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 14, trailing: 18))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var choices: some View { choices(keys: true) }

    @ViewBuilder private func choices(keys: Bool) -> some View {
        Button { answer(.allow) } label: { Label2(words: yes, key: keys ? "⌘↩" : "") }.buttonStyle(Pill(strong: true, height: 40, inset: 17))
        Button { answer(.deny(words: nil)) } label: { Label2(words: no, key: keys ? "esc" : "") }.buttonStyle(Pill(height: 40, inset: 15))
    }

    @ViewBuilder private var forever: some View {
        if let always {
            Button { answer(.always) } label: {
                Text(Phrase.lay(always, size: 13 + larger)).letters(13).foregroundStyle(.soft).multilineTextAlignment(.leading).frame(minHeight: 40)
            }
            .buttonStyle(Quiet(radius: 12))
            .accessibilityLabel(Phrase.plain(always))
        }
    }
}

/// The engine's own words for what a button does, with the code in them in the font of code.
enum Phrase {
    /// One piece of code at most, and it may hold marks of its own.
    private static func parts(_ words: String) -> (before: Substring, code: Substring, after: Substring)? {
        guard let open = words.firstIndex(of: "`"), let close = words.lastIndex(of: "`"), open < close else { return nil }
        return (words[..<open], words[words.index(after: open)..<close], words[words.index(after: close)...])
    }

    static func plain(_ words: String) -> String { parts(words).map { $0.before + $0.code + $0.after }.map(String.init) ?? words }

    /// "--" stays with its name, through a sign nobody sees. Only for what cannot be copied.
    static func whole(_ code: String) -> String { code.replacing("-", with: "-\u{2060}") }

    static func lay(_ words: String, size: CGFloat) -> AttributedString {
        guard let (before, code, after) = parts(words) else { return AttributedString(words) }
        var own = AttributedString(whole(String(code)).replacing("/", with: "/\u{2060}"))
        own.font = .mono(size - 0.5)
        return AttributedString(before) + own + AttributedString(after)
    }
}

/// A word and the key that does the same.
private struct Label2: View {
    let words: String, key: String
    var body: some View {
        HStack(spacing: 9) {
            Text(words)
            if !key.isEmpty { Text(key).letters(12).opacity(0.72).accessibilityHidden(true) }
        }
    }
}

private struct Questions: View {
    let model: BoardModel, talk: Talk

    var body: some View {
        if let current = talk.current {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Heading(title: current.title)
                    Spacer(minLength: 0)
                    if talk.questions.count > 1 {
                        if talk.question > 0 { Button("Back") { talk.question -= 1 }.buttonStyle(Quiet(radius: 6)).letters(13).foregroundStyle(.soft) }
                        Text("\(talk.question + 1) of \(talk.questions.count)").letters(13).monospacedDigit().foregroundStyle(.soft).fixedSize()
                    }
                }
                .padding(EdgeInsets(top: 0, leading: 8, bottom: 6, trailing: 10))
                .layoutPriority(1)
                Roomy { Options(talk: talk, question: current, live: true, tall: 54) { model.pick($0, in: talk) } }
                    .frame(maxHeight: 330)
                if current.several {
                    HStack(spacing: 10) {
                        Button { model.next(in: talk) } label: { Label2(words: talk.question + 1 < talk.questions.count ? "Next" : "Done", key: "⌘↩") }
                            .buttonStyle(Pill(strong: true, height: 40, inset: 17))
                            .disabled(!current.options.contains { talk.isPicked($0.label) })
                        Text("Pick any that fit").letters(13).foregroundStyle(.soft)
                    }
                    .padding(EdgeInsets(top: 4, leading: 8, bottom: 6, trailing: 8))
                    .layoutPriority(1)
                }
            }
            .padding(EdgeInsets(top: 16, leading: 10, bottom: 8, trailing: 10))
            .id(talk.question)
        }
    }
}

/// The answers on offer, each with its key.
struct Options: View {
    let talk: Talk, question: Question
    /// They can still be picked.
    let live: Bool
    let tall: CGFloat
    /// What was picked, once it cannot be changed.
    var chosen: [String] = []
    let pick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: tall > 50 ? 4 : 0) {
            ForEach(Array(question.options.enumerated()), id: \.offset) { at, option in
                let mine = live ? talk.isPicked(option.label) : chosen.contains(option.label)
                Button { pick(option.label) } label: {
                    HStack(spacing: tall > 50 ? 13 : 12) {
                        Group {
                            if mine, question.several { Image(systemName: "checkmark").letters(12, .semibold) } else { Text("\(at + 1)").letters(13).monospacedDigit() }
                        }
                        .foregroundStyle(mine ? Color.page : .soft)
                        .frame(width: 26, height: 26)
                        .background(mine ? Color.ink : .wash, in: .rect(cornerRadius: 8))
                        .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: tall > 50 ? 3 : 2) {
                            Text(option.label).letters(14, .semibold).foregroundStyle(live || mine ? Color.ink : .soft)
                            if !option.note.isEmpty { Text(option.note).letters(13).foregroundStyle(.soft) }
                        }
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, tall > 50 ? 7 : 5)
                    .padding(.horizontal, 10)
                    .frame(minHeight: tall)
                }
                .buttonStyle(Quiet(radius: tall > 50 ? 14 : 12))
                .disabled(!live)
                .opacity(1)
                .accessibilityAddTraits(mine ? .isSelected : [])
            }
        }
    }
}
