import SwiftUI

/// What is running, the plan and the changed files, beside a conversation.
struct Details: View {
    let model: BoardModel, talk: Talk

    private var larger: CGFloat { model.larger }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !talk.session.work.isEmpty {
                    Text(!talk.session.going.isEmpty ? "Running" : talk.session.work.allSatisfy { $0.state == .done } ? "Finished" : "No longer running").letters(14, .semibold).accessibilityAddTraits(.isHeader)
                    WorkList(model: model, talk: talk).padding(.bottom, 18)
                }
                Text("Plan").letters(14, .semibold).accessibilityAddTraits(.isHeader)
                if talk.session.plan.isEmpty { Text("Claude hasn’t made a plan here. Small jobs don’t need one.").foregroundStyle(.soft).lineSpacing(4) }
                ForEach(Array(talk.session.plan.enumerated()), id: \.offset) { _, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: symbol(step.state)).letters(14).frame(width: 18 + larger).accessibilityLabel(name(step.state))
                        Text(step.text).fontWeight(step.state == .now ? .semibold : .regular).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(step.state == .now ? Color.ink : .soft)
                    .accessibilityElement(children: .combine)
                }
                Text("Changed files").letters(14, .semibold).padding(.top, 18).accessibilityAddTraits(.isHeader)
                if talk.session.files.isEmpty { Text("Nothing changed yet.").foregroundStyle(.soft) }
                VStack(spacing: 4) {
                    ForEach(talk.session.files, id: \.path) { file in
                        Button { model.read(file.path, of: talk.id) } label: {
                            HStack(spacing: 8) {
                                Text(file.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                                Text(tally(file.added, file.removed)).letters(13).monospacedDigit().foregroundStyle(.soft).fixedSize()
                                Image(systemName: "chevron.right").letters(10, .semibold)
                            }
                            .padding(.horizontal, 10).frame(height: StepView.tall(larger))
                        }
                        .buttonStyle(Quiet())
                        .help("Read the changes to \(file.path.tilde)")
                    }
                }
                .padding(EdgeInsets(top: -4, leading: -10, bottom: 0, trailing: -10))
            }
            .letters(14).foregroundStyle(.ink)
            .padding(EdgeInsets(top: 21, leading: 22, bottom: 21, trailing: 22))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .leading) { Rectangle().fill(Color.ink(Ink.line)).frame(width: 1) }
        .environment(\.larger, larger)
        .accessibilityElement(children: .contain).accessibilityLabel("Plan, changes and what is running")
    }

    private func symbol(_ state: PlanStep.State) -> String {
        switch state { case .todo: "circle"; case .now: "circle.inset.filled"; case .done: "checkmark.circle" }
    }

    private func name(_ state: PlanStep.State) -> String {
        switch state { case .todo: "To do"; case .now: "Now"; case .done: "Done" }
    }
}

/// What changed, one file at a time, with Claude's own reason above it.
struct ReviewPane: View {
    let model: BoardModel, review: BoardModel.Review
    /// A conversation stands beside it.
    let beside: Bool

    private var larger: CGFloat { model.larger }
    private var files: [Change] { review.files ?? [] }
    private var file: Change? { files.indices.contains(review.at) ? files[review.at] : nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(file?.name ?? "Changes").letters(15, .semibold).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                    Text(file.map { tally($0.added, $0.removed) } ?? "").letters(13).monospacedDigit().foregroundStyle(.soft).fixedSize()
                }
                .help(file?.path.tilde ?? "")
                Spacer(minLength: 0)
                if files.count > 1 {
                    Sign(symbol: "chevron.left", name: "Previous file", key: "[", size: 14) { model.turnFile(-1) }
                    Text("\(review.at + 1) of \(files.count)").letters(13).monospacedDigit().foregroundStyle(.soft).fixedSize()
                    Sign(symbol: "chevron.right", name: "Next file", key: "]", size: 14) { model.turnFile(1) }
                }
                Sign(symbol: "xmark", name: "Close", key: "esc", size: 14) { model.closeReview() }
            }
            .padding(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
            .frame(height: 64)
            if let file {
                if !file.why.isEmpty {
                    Prose(text: Prose.plain(file.why, .systemFont(ofSize: 15 + larger), line: ((15 + larger) * 1.53).rounded())).padding(EdgeInsets(top: 4, leading: 20, bottom: 14, trailing: 20))
                }
                if file.lines.isEmpty {
                    Text("There is nothing to show line by line for this file.").foregroundStyle(.soft).padding(20).frame(maxHeight: .infinity, alignment: .top)
                } else {
                    DiffText(lines: file.lines).id(file.path).frame(maxHeight: .infinity)
                }
                Rectangle().fill(Color.ink(Ink.line)).frame(height: 1)
                HStack(spacing: 8) {
                    Button(review.at + 1 < files.count ? "Looks right, next file" : "Looks right, done") { model.looksRight() }.buttonStyle(Pill(strong: true))
                    Button("Ask for a change") { model.askForChange() }.buttonStyle(Pill())
                    Spacer(minLength: 0)
                }
                .padding(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
            } else {
                Text(review.files == nil ? "" : "Nothing has changed.").foregroundStyle(.soft).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .letters(14).foregroundStyle(.ink)
        .background(Color.ink(Ink.card))
        .overlay(alignment: .leading) { if beside { Rectangle().fill(Color.ink(Ink.line)).frame(width: 1) } }
        .environment(\.larger, larger)
        .accessibilityElement(children: .contain).accessibilityLabel("Changes to read")
    }
}

extension BoardModel {
    /// What Larger Text adds to the small text beside a conversation.
    var larger: CGFloat { CGFloat(step) / 2 }
}
