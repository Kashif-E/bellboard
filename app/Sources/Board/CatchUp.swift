import Buddies
import SwiftUI

/// While you were away: who needs an answer, what stopped, what is ready to read, and who is still at it.
struct CatchUp: View {
    let model: BoardModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text("While you were away").font(.heading(26)).tracking(-0.52).accessibilityAddTraits(.isHeader)
                let due = talks.filter { $0.ask != nil || model.held[$0.id] != nil }
                if !due.isEmpty {
                    VStack(spacing: 10) { ForEach(due) { DueCard(model: model, talk: $0) } }
                        .accessibilityElement(children: .contain).accessibilityLabel("Needs you")
                }
                let rest = talks.filter { $0.ask == nil && model.held[$0.id] == nil && $0.session.state != .asleep }
                let halted = rest.filter { [.stopped, .failed].contains($0.session.state) }, busy = rest.filter(\.working)
                group("Stopped", halted)
                group("Ready to read", rest.filter { !$0.working && ![.stopped, .failed].contains($0.session.state) && $0.session.unread })
                group("Still working", busy)
                if due.isEmpty, halted.isEmpty, busy.isEmpty, !rest.contains(where: \.session.unread) {
                    Text("Nothing new. Everyone is resting.").font(.system(size: 15)).foregroundStyle(.soft)
                }
            }
            .foregroundStyle(.ink)
            .frame(maxWidth: 592, alignment: .leading)
            .padding(EdgeInsets(top: 72, leading: 24, bottom: 48, trailing: 24))
            .frame(maxWidth: .infinity)
        }
    }

    private var talks: [Talk] { model.order.compactMap { model.talks[$0] } }

    @ViewBuilder private func group(_ title: String, _ talks: [Talk]) -> some View {
        if !talks.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.bold14).foregroundStyle(.soft).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                ForEach(talks) { talk in
                    let session = talk.session
                    Button { model.go(to: talk.id) } label: {
                        HStack(spacing: 12) {
                            BuddyView(session.buddy, talk.act(), size: 2, bust: true, still: true)
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(alignment: .firstTextBaseline, spacing: 9) {
                                    Text(session.name).font(.bold14)
                                    if session.state == .failed { Text(session.flag).font(.small).foregroundStyle(.bad) }
                                }
                                .frame(height: 21)
                                Text(sum(talk)).font(.system(size: 15)).lineSpacing(3.5).foregroundStyle(.soft)
                                    .lineLimit(3).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
                            .overlay(alignment: .bottom) { Rectangle().fill(Color.ink(Ink.line)).frame(height: 1) }
                        }
                        .padding(.horizontal, 10)
                    }
                    .buttonStyle(Quiet(radius: 14))
                    .padding(.horizontal, -10)
                }
            }
        }
    }

    private func sum(_ talk: Talk) -> String {
        if talk.working { return talk.status(at: model.clock.now()) }
        return talk.session.gist.isEmpty ? talk.session.short : talk.session.gist
    }
}

extension Session {
    /// "Stopped: 2 tests failed" where that it stopped is already plain.
    var flag: String { short.hasPrefix("Stopped: ") ? String(short.dropFirst(9)) : short }
}

/// A question, and its answers. Answered, it stays where it is and says what became of it.
private struct DueCard: View {
    let model: BoardModel, talk: Talk

    var body: some View {
        let session = talk.session, held = model.held[talk.id]
        if let ask = held?.ask ?? talk.ask {
            HStack(alignment: .top, spacing: 10) {
                BuddyView(session.buddy, talk.act(), size: 3, still: true, closed: true)
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 9) {
                            Text(session.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(held == nil ? Color.due : .soft).lineLimit(1).truncationMode(.middle)
                            if session.state == .failed, held == nil { Text(session.flag).font(.small).foregroundStyle(.bad).lineLimit(1) }
                        }
                        .frame(height: 19.5)
                        .padding(.trailing, 84)
                        Text(title(ask)).font(.system(size: 17, weight: .semibold)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.vertical, 1).accessibilityAddTraits(.isHeader)
                    }
                    content(ask)
                    if case .questions(_, let all) = ask { questions(all, held) } else { yesNo(ask, held) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(EdgeInsets(top: 16, leading: 8, bottom: 16, trailing: 18))
            .overlay(alignment: .topTrailing) {
                if held?.callOff != nil {
                    Button("Undo") { model.takeBack(talk.id) }.buttonStyle(Pill()).fontWeight(.semibold).padding(12).transition(.opacity)
                }
            }
            .modifier(Lifted(shape: RoundedRectangle(cornerRadius: 22, style: .continuous), fill: Ink.card))
            .animation(.easeOut(duration: 0.15), value: held?.callOff == nil)
            .accessibilityElement(children: .contain)
        }
    }

    private func title(_ ask: Ask) -> String {
        if case .permission(let p) = ask, let why = p.why, !why.isEmpty { return why }
        if case .questions(_, let all) = ask, all.indices.contains(talk.question) { return all[talk.question].title }
        return ask.title
    }

    @ViewBuilder private func content(_ ask: Ask) -> some View {
        switch ask {
        case .permission(let p):
            if !p.lines.isEmpty {
                DiffText(lines: p.lines).frame(height: min(CGFloat(p.lines.count) * DiffText.line + 16, 188)).background(.wash, in: .rect(cornerRadius: 10)).clipShape(.rect(cornerRadius: 10))
            } else if !p.detail.isEmpty { Code(text: p.detail) }
        case .plan(_, let text): Capped(240) { Prose(text: Markdown.lay(text, size: 14), folder: talk.session.folder) }
        case .trust(_, let folder): Code(text: folder.tilde)
        case .questions: EmptyView()
        }
    }

    private func yesNo(_ ask: Ask, _ held: BoardModel.Held?) -> some View {
        let isPlan = if case .plan = ask { true } else { false }
        return HStack(spacing: 8) {
            if let held { Text(held.words).font(.bold14) } else {
                Button(isPlan ? "Go ahead" : "Allow once") { model.answer(talk, .allow) }.buttonStyle(Pill(strong: true))
                Button(isPlan ? "Not yet" : "Don’t allow") { model.answer(talk, .deny(words: nil)) }.buttonStyle(Pill())
            }
            Spacer(minLength: 0)
            Button { model.go(to: talk.id) } label: { Text("See why").font(.body14).foregroundStyle(.soft).padding(.horizontal, 10).frame(minHeight: 36) }.buttonStyle(Quiet(radius: 12))
        }
        .frame(minHeight: 36)
    }

    @ViewBuilder private func questions(_ all: [Question], _ held: BoardModel.Held?) -> some View {
        if all.indices.contains(talk.question) {
            let one = all[talk.question]
            VStack(alignment: .leading, spacing: 8) {
                Options(talk: talk, question: one, live: held == nil, tall: 48, chosen: chosen(held)) { model.pick($0, in: talk) }
                    .padding(.leading, -10)
                if all.count > 1 || (one.several && held == nil) {
                    HStack(spacing: 10) {
                        if one.several, held == nil {
                            Button(talk.question + 1 < all.count ? "Next" : "Done") { model.next(in: talk) }.buttonStyle(Pill(strong: true))
                                .disabled(!one.options.contains { talk.isPicked($0.label) })
                        }
                        if all.count > 1 { Text("\(talk.question + 1) of \(all.count)").font(.small.monospacedDigit()).foregroundStyle(.soft) }
                    }
                }
            }
            .padding(EdgeInsets(top: -4, leading: 0, bottom: all.count > 1 || one.several ? 0 : -6, trailing: 0))
        }
    }

    private func chosen(_ held: BoardModel.Held?) -> [String] {
        guard case .choose(let answers) = held?.reply, answers.indices.contains(talk.question) else { return [] }
        return answers[talk.question]
    }
}
