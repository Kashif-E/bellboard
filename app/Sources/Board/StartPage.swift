import Buddies
import SwiftUI
import UniformTypeIdentifiers

/// A new session: where, and what first.
struct StartPage: View {
    let model: BoardModel
    @State private var choosing = false

    private var start: Start { model.start }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Text("Where should Claude work?").font(.heading(26)).tracking(-0.52).accessibilityAddTraits(.isHeader)
                    folders
                    if start.folders.contains(where: { !$0.earlier.isEmpty }) { earlier(start.place) }
                }
                .frame(maxWidth: 592, alignment: .leading)
                .padding(EdgeInsets(top: 72, leading: 24, bottom: 24, trailing: 24))
                .frame(maxWidth: .infinity)
            }
            task
        }
        .foregroundStyle(.ink)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                start.typing = true
                start.path = url.path(percentEncoded: false).tilde
                start.wantsTask += 1
            case .failure(let problem): log.error("choosing a folder failed: \(problem.localizedDescription, privacy: .private)")
            }
        }
    }

    // MARK: Where

    private var folders: some View {
        VStack(spacing: 2) {
            ForEach(start.offered) { folder in
                let on = !start.typing && folder.path == start.place?.path
                Button { start.pick(folder) } label: {
                    HStack(spacing: 13) {
                        Image(systemName: "folder").font(.system(size: 16)).frame(width: 20)
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(folder.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                            Text(start.note(folder, at: model.clock.now())).font(.small).foregroundStyle(.soft).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if on { Image(systemName: "checkmark").font(.system(size: 14, weight: .medium)) }
                    }
                    .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(Quiet(radius: 14, fill: on ? Ink.on : nil))
                .help(folder.path.tilde)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            // Until the folders are here there is nothing true to say about them.
            if start.typing { typing } else if start.arrived {
                Button { start.typePath() } label: {
                    HStack(spacing: 13) {
                        Image(systemName: "plus").font(.system(size: 17)).frame(width: 20)
                        Text(start.folders.isEmpty ? "Choose a folder" : "Another folder").font(.system(size: 15))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).frame(minHeight: 48)
                }
                .buttonStyle(Quiet(radius: 14))
            }
        }
        .padding(EdgeInsets(top: -7, leading: -14, bottom: 0, trailing: -14))
    }

    private var typing: some View {
        HStack(spacing: 13) {
            Image(systemName: "folder").font(.system(size: 16)).frame(width: 20)
            PathField(start: start) { start.wantsTask += 1 }
            Button("Choose…") { choosing = true }.buttonStyle(Pill(height: 32, inset: 14))
        }
        .padding(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 8)).frame(minHeight: 48)
        .background(Color.ink(Ink.on), in: .rect(cornerRadius: 14, style: .continuous))
    }

    private struct PathField: View {
        @Bindable var start: Start
        let done: () -> Void
        @FocusState private var focused: Bool

        var body: some View {
            TextField("Folder path", text: $start.path, prompt: Text(""))
                .textFieldStyle(.plain).font(.mono(14)).foregroundStyle(.ink).focused($focused).onSubmit(done)
                // The field draws a prompt of its own too pale to read.
                .background(alignment: .leading) { if start.path.isEmpty { Text("~/Projects/…").font(.mono(14)).foregroundStyle(.soft).accessibilityHidden(true) } }
                .onChange(of: start.wantsPath) { focused = true }
                .onAppear { focused = true }
        }
    }

    private func earlier(_ folder: Folder?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let folder, !folder.earlier.isEmpty {
                Text("Or carry on in \(folder.name)").font(.bold14).foregroundStyle(.soft).padding(.bottom, 7).accessibilityAddTraits(.isHeader)
                recent(folder)
            }
            Button { model.perform(.resume) } label: {
                HStack(spacing: 13) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 16)).frame(width: 20)
                    Text("All earlier conversations").font(.system(size: 15)).frame(maxWidth: .infinity, alignment: .leading)
                    Text("⌘O").font(.small).foregroundStyle(.soft)
                }
                .padding(.horizontal, 14).frame(minHeight: 48)
            }
            .buttonStyle(Quiet(radius: 14))
            .padding(.horizontal, -14)
        }
    }

    private func recent(_ folder: Folder) -> some View {
        ForEach(folder.earlier.prefix(Start.few)) { one in
            Button { model.carryOn(one, in: folder) } label: {
                HStack(spacing: 13) {
                    Text(one.title).font(.system(size: 15)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(one.elsewhere.map { "Open in \($0)" } ?? Date(engine: one.used).words(at: model.clock.now(), today: false)).font(.small).foregroundStyle(.soft).fixedSize()
                }
                .padding(.horizontal, 14).frame(minHeight: 48)
            }
            .buttonStyle(Quiet(radius: 14))
            .disabled(one.elsewhere != nil)
            .padding(.horizontal, -14)
            .help(one.elsewhere == nil ? "" : "It is open somewhere else. Close it there first.")
        }
    }

    // MARK: What

    private var task: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 10) {
                BuddyView(next, .rest, size: 3)
                Text(start.note).font(.small).foregroundStyle(.soft).padding(.bottom, 12)
                Spacer(minLength: 0)
                ModeMenu(mode: start.mode, usual: true) { model.choose($0) }.padding(.bottom, 4)
            }
            .padding(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 6))
            HStack(alignment: .bottom, spacing: 6) {
                Field(text: start.task, prompt: "What should Claude do?", wantsKeys: start.wantsTask, write: { start.task = $0 }, enter: { model.begin() })
                Button(start.task.trimmed.isEmpty ? "Open" : "Start") { model.begin() }.buttonStyle(Pill(strong: true, height: 44, inset: 20))
            }
            .padding(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 6))
            .glassy(RoundedRectangle(cornerRadius: 26, style: .circular))
        }
        .frame(maxWidth: 624)
        .padding(EdgeInsets(top: 0, leading: 16, bottom: 18, trailing: 16))
    }

    /// The one the engine will pick for this folder.
    private var next: Buddy { Buddy.next(for: start.chosen?.path ?? "", here: model.talks.values.map(\.session.buddy)) }
}

extension Buddy {
    /// Mirrors `choose` in engine/src/buddy.rs, so whoever waits here is the one who comes.
    static func next(for folder: String, here: [Buddy]) -> Buddy {
        let hash = folder.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x0100_0000_01b3 }
        let first = Int((hash >> 32) % 64)
        let near = (0..<8).map { allCases[(first + $0) % 8] }
        let count = { (buddy: Buddy) in here.count { $0 == buddy } }
        return near.min { count($0) < count($1) } ?? .cat
    }
}
