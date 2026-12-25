import SwiftUI

/// One piece of a conversation. A row draws only what it is given, so that the list knows when to measure it again.
struct ItemView: View, @MainActor Equatable {
    let item: Item
    let index: Int
    let stamp: Int
    let width: CGFloat
    let size: CGFloat
    /// What Larger Text adds to the small text.
    let larger: CGFloat
    /// It is the first new one.
    let isNew: Bool
    /// The steps that show more.
    let open: Set<String>
    let talk: Talk
    /// Opens the changes at a file. Nil where there is no room for them.
    let read: ((String?) -> Void)?

    static func == (a: Self, b: Self) -> Bool {
        a.index == b.index && a.stamp == b.stamp && a.width == b.width && a.size == b.size && a.larger == b.larger && a.isNew == b.isNew && a.open == b.open && a.talk === b.talk && (a.read == nil) == (b.read == nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if isNew { Across("New since you left") }
            switch item {
            case .you(let text, let files): You(text: text, files: files, width: width, size: size)
            case .say: Prose(text: talk.laid(index, size: size), folder: talk.session.folder)
            case .steps(let steps):
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(steps) { StepView(step: $0, open: open.contains($0.id), talk: talk, read: read) }
                }
                .padding(.horizontal, -10).padding(.vertical, -6)
            case .note(let text): Across(text)
            case .problem(let text):
                Prose(text: Prose.plain(text, .systemFont(ofSize: 14 + larger), line: ((14 + larger) * 1.5).rounded(), color: Ink.bad))
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(Color.ink(Ink.badFill), in: .rect(cornerRadius: 10))
            }
        }
        .environment(\.larger, larger)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Words in the middle of a line across the page.
struct Across: View {
    let words: String
    init(_ words: String) { self.words = words }

    var body: some View {
        HStack(spacing: 12) {
            line
            Text(words).letters(13).foregroundStyle(.soft).multilineTextAlignment(.center).layoutPriority(1)
            line
        }
        .accessibilityElement(children: .combine)
    }

    private var line: some View { Rectangle().fill(Color.ink(Ink.line)).frame(height: 1).frame(minWidth: 24) }
}

/// What the person said.
private struct You: View {
    let text: String, files: [String], width: CGFloat, size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !text.isEmpty { Prose(text: Prose.plain(text, .systemFont(ofSize: size), line: (size * 1.55).rounded()), hugs: true) }
            if !files.isEmpty { Chips(paths: files) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color.ink(Ink.me), in: .rect(cornerRadius: 18, style: .continuous))
        .frame(maxWidth: (width * 0.84).rounded() + 32, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("You")
    }
}

/// Files, by name. With `remove`, each has a way out.
struct Chips: View {
    let paths: [String]
    var remove: ((String) -> Void)?

    var body: some View {
        Flow(spacing: 6) {
            ForEach(paths, id: \.self) { path in
                HStack(spacing: 6) {
                    Image(systemName: Self.symbol(path)).letters(12).foregroundStyle(.soft)
                    Text(path.fileName).letters(13).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220, alignment: .leading).fixedSize()
                    if let remove {
                        Button { remove(path) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(.soft).frame(width: 20, height: 20)
                        }
                        .buttonStyle(Quiet(radius: 10)).help("Remove").accessibilityLabel("Remove \(path.fileName)")
                    }
                }
                .padding(.leading, 10).padding(.trailing, remove == nil ? 10 : 4)
                .frame(height: 28)
                .background(.wash, in: Capsule(style: .circular))
                .help(path.tilde)
            }
        }
    }

    private static func symbol(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff": "photo"
        case "": "folder"
        default: "doc"
        }
    }
}

/// Side by side, going on to the next line when there is no more room.
struct Flow: SwiftUI.Layout {
    var spacing: CGFloat = 8
    var line: CGFloat?

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [(range: Range<Int>, size: CGSize)] {
        var rows: [(range: Range<Int>, size: CGSize)] = []
        for (at, view) in subviews.enumerated() {
            let own = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if let last = rows.last, last.size.width + spacing + own.width <= width {
                rows[rows.count - 1] = (last.range.lowerBound..<at + 1, CGSize(width: last.size.width + spacing + own.width, height: max(last.size.height, own.height)))
            } else {
                rows.append((at..<at + 1, own))
            }
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(proposal.width ?? .infinity, subviews)
        let gaps = (line ?? spacing) * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: rows.map(\.size.width).max() ?? 0, height: rows.reduce(gaps) { $0 + $1.size.height })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            var x = bounds.minX
            for at in row.range {
                let own = subviews[at].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[at].place(at: CGPoint(x: x, y: y + (row.size.height - own.height) / 2), proposal: ProposedViewSize(own))
                x += own.width + spacing
            }
            y += row.size.height + (line ?? spacing)
        }
    }
}

/// Something Claude did. It opens to show more.
struct StepView: View {
    let step: Step, open: Bool, talk: Talk, read: ((String?) -> Void)?
    @Environment(\.larger) private var larger

    static func tall(_ larger: CGFloat) -> CGFloat { 36 + 2 * larger }

    private var opensChanges: Bool { step.icon == .edit && !step.paths.isEmpty && read != nil && !step.failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if opensChanges { read?(step.paths.first) } else if !step.lines.isEmpty { talk.steps[step.id] = !open }
            } label: {
                HStack(spacing: 10) {
                    icon.frame(width: 16 + larger)
                    Text(step.label).lineLimit(1).truncationMode(.tail)
                    if !step.note.isEmpty { Text(step.note).letters(13).monospacedDigit().lineLimit(1).layoutPriority(1) }
                    if opensChanges || !step.lines.isEmpty {
                        Image(systemName: "chevron.right").letters(10, .semibold).rotationEffect(.degrees(open && !opensChanges ? 90 : 0))
                    }
                    Spacer(minLength: 0)
                }
                .letters(14)
                .foregroundStyle(step.failed ? Color.bad : .soft)
                .padding(.horizontal, 10)
                .frame(height: Self.tall(larger))
            }
            .buttonStyle(Quiet())
            // Not disabled: a step with nothing to open is still there to be read.
            .allowsHitTesting(opensChanges || !step.lines.isEmpty)
            .help(opensChanges ? "Read the changes" : "")
            .accessibilityValue(opensChanges ? "" : open ? "Open" : "Closed")
            if open, !opensChanges {
                Prose(text: Prose.plain(step.lines.joined(separator: "\n"), .mono(13 + larger), line: (49 * (13 + larger) / 13).rounded() / 2))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.wash, in: .rect(cornerRadius: 10))
                    .padding(EdgeInsets(top: 4, leading: 36, bottom: 8, trailing: 10))
            }
        }
    }

    @ViewBuilder private var icon: some View {
        if step.running {
            Image(systemName: "circle.dotted").letters(14)
                .symbolEffect(.rotate.byLayer, options: .repeat(.continuous)).accessibilityLabel("Running")
        } else {
            // At one size the pencil is smaller and thinner than the page and the tick.
            Image(systemName: step.failed ? "xmark" : Self.symbol(step.icon)).letters(step.failed ? 12 : step.icon == .edit ? 17 : 14).accessibilityLabel(step.failed ? "Failed" : "")
        }
    }

    static func symbol(_ icon: Step.Icon) -> String {
        switch icon {
        case .read: "doc.text"
        case .edit: "pencil"
        case .run: "checkmark"
        case .web: "globe"
        case .helper: "person.2"
        case .tool: "wrench.and.screwdriver"
        case .halted: "minus"
        }
    }
}
