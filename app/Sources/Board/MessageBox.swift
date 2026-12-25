import SwiftUI
import UniformTypeIdentifiers

/// Where someone writes to a session, or talks to it.
struct MessageBox: View {
    let model: BoardModel, talk: Talk
    /// It stands in a small pane, so it keeps to what is written.
    var small = false
    @State private var choosing = false

    var body: some View {
        if !small, let voice = model.voice, voice.id == talk.id { hearing(voice) } else { writing }
    }

    private var writing: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !small, !talk.files.isEmpty {
                Chips(paths: talk.files) { model.detach($0, from: talk) }
                    .padding(EdgeInsets(top: 12, leading: 14, bottom: 0, trailing: 14))
            }
            HStack(alignment: .bottom, spacing: 6) {
                if !small { Sign(symbol: "plus", name: "Add files", size: 17, frame: 44, radius: 22) { choosing = true } }
                Field(
                    text: talk.draft, prompt: small ? talk.ask == nil ? "Message" : "Something else" : talk.prompt, owner: talk.id, wantsKeys: talk.wantsKeys,
                    keys: model.front != talk.id ? .elsewhere : talk.questions.isEmpty ? .here : .nowhere, came: { model.touch(talk.id) },
                    write: { model.write($0, in: talk) }, enter: { model.post(talk) }, files: { model.attach($0, to: talk.id) },
                    most: small ? 2 * Field.line : Field.most)
                    .padding(.leading, small ? 12 : 0)
                if small, !talk.files.isEmpty { Text(talk.files.count == 1 ? "1 file" : "\(talk.files.count) files").font(.small).foregroundStyle(.soft).fixedSize().frame(height: 44) }
                if talk.working { Sign(symbol: "stop.fill", name: "Stop Claude", key: "esc", size: 12, frame: 44, radius: 22) { model.stop(talk.id) } }
                if talk.draft.trimmed.isEmpty, talk.files.isEmpty {
                    Main(symbol: "mic", name: "Talk", key: "⌘R") { model.talk(to: talk) }
                } else {
                    Main(symbol: "arrow.up", name: "Send", key: "Return") { model.post(talk) }
                }
            }
            .padding(6)
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): model.attach(urls.map { $0.path(percentEncoded: false) }, to: talk.id)
            case .failure(let problem): log.error("choosing files failed: \(problem.localizedDescription, privacy: .private)")
            }
        }
    }

    private func hearing(_ voice: Voice) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                let guess = voice.guess.isEmpty ? "" : (voice.settled.isEmpty ? "" : " ") + voice.guess
                Text("\(Text(voice.settled))\(Text(guess).foregroundStyle(.soft))").foregroundStyle(.ink)
            }
            .font(.system(size: 17)).lineSpacing(4)
            .frame(maxWidth: .infinity, minHeight: 25, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(EdgeInsets(top: 18, leading: 20, bottom: 6, trailing: 20))
            HStack(spacing: 6) {
                Button("Cancel") { model.cancelVoice() }
                    .buttonStyle(Quiet(radius: 22)).font(.body14).foregroundStyle(.soft).padding(.leading, 16).padding(.trailing, 8).frame(height: 44)
                Bars(levels: voice.levels).frame(maxWidth: .infinity).frame(height: 44).padding(.horizontal, 8)
                    .help("Heard on this Mac only. The sound is never saved.")
                Button("Edit first") { model.endVoice(.edit) }.buttonStyle(Pill(height: 44, inset: 18)).help("Put the words in the box first (⌘R)")
                Main(symbol: "arrow.up", name: "Send what you said", key: "Return") { model.endVoice(.send) }
            }
            .padding(6)
            .disabled(voice.stage == .finishing)
        }
    }

    /// The one round button most people want.
    private struct Main: View {
        let symbol: String, name: String, key: String, act: () -> Void
        @State private var over = false

        var body: some View {
            Button(action: act) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                    .contentTransition(.symbolEffect(.replace.downUp.byLayer))
                    .foregroundStyle(.page).frame(width: 44, height: 44)
                    .background(Color.ink.opacity(over ? 0.88 : 1), in: .circle).contentShape(.circle)
            }
            .buttonStyle(.plain).onHover { over = $0 }
            .help("\(name) (\(key))").accessibilityLabel(name)
        }
    }
}

/// The last moments of sound.
private struct Bars: View {
    let levels: [Double]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule().fill(Color.soft).frame(width: 3, height: 5 + 21 * level)
            }
        }
        .animation(.linear(duration: 0.08), value: levels)
        .accessibilityHidden(true)
    }
}
