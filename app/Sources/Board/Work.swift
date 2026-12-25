import Buddies
import SwiftUI

extension Session {
    /// What has not ended yet.
    var going: [Job] { work.filter { $0.state == .running } }
}

extension [Job] {
    /// "2 agents", "1 workflow", or "3 running" when they are not of one kind.
    var counted: String {
        let kinds = Set(map(\.kind))
        guard let kind = kinds.first, kinds.count == 1 else { return "\(count) running" }
        let word = switch kind { case .agent: "agent"; case .workflow: "workflow"; case .command: "command" }
        return count == 1 ? "1 \(word)" : "\(count) \(word)s"
    }

    /// What stands beside the buddy once nothing runs any more. The worst of it comes first.
    var ended: (words: String, symbol: String) {
        let failed = count { $0.state == .failed }, stopped = count { $0.state == .stopped }
        if failed > 0 { return ("\(failed) failed", "xmark") }
        if stopped > 0 { return ("\(stopped) stopped", "stop") }
        return ("\(count) finished", "checkmark")
    }

    /// "2 agents running", or nil when nothing is.
    var told: String? { isEmpty ? nil : Set(map(\.kind)).count > 1 ? counted : "\(counted) running" }
}

extension Job {
    /// How long it has taken, or took.
    func time(at now: Date) -> String {
        guard since > 0 else { return "" }
        guard until != nil || state == .running else { return "" }
        let end = until.map { Date(engine: $0) } ?? now
        let seconds = Int(Swift.max(0, end.timeIntervalSince(Date(engine: since))))
        return seconds < 60 ? "\(seconds) s" : seconds < 3600 ? "\(seconds / 60) min" : "\(seconds / 3600) h \(seconds % 3600 / 60) min"
    }

    /// What stands under its name. How it ended is said when it has nothing to say for itself.
    var under: String {
        // Its parts stand below and say how far it is.
        if kind == .workflow, state == .running, phases.contains(where: { !$0.title.isEmpty }) { return "Workflow" }
        if !line.isEmpty { return line }
        return switch state {
        case .waiting: "Waiting for its turn"
        case .running: kind == .command ? "Running" : "Starting"
        case .done: "Done"
        case .failed: "Failed"
        case .stopped: "Stopped"
        }
    }

    /// Every agent has a buddy of its own, which stays the same while it is there and is never the session's.
    func buddy(beside own: Buddy) -> Buddy {
        let others = Buddy.allCases.filter { $0 != own }
        return others[id.utf8.reduce(5) { ($0 &* 31 &+ Int($1)) & 0xffff } % others.count]
    }

    fileprivate var act: Act {
        switch state { case .waiting: .sleep; case .running: .work; case .done, .stopped: .rest; case .failed: .sad }
    }
}

extension Job.Phase {
    enum Stage { case ahead, now, over }
    var stage: Stage { jobs.isEmpty ? .ahead : jobs.contains { [.running, .waiting].contains($0.state) } ? .now : .over }

    /// "1 of 3 done", "3 agents", "1 of 3 failed"
    var note: String {
        let failed = jobs.count { $0.state == .failed }, stopped = jobs.count { $0.state == .stopped }
        return switch stage {
        case .ahead: ""
        case .now: "\(jobs.count { ![.running, .waiting].contains($0.state) }) of \(jobs.count) done"
        case .over: failed > 0 ? "\(failed) of \(jobs.count) failed" : stopped > 0 ? "\(stopped) of \(jobs.count) stopped" : jobs.counted
        }
    }
}

extension BoardModel {
    /// Ends one agent, workflow or command. Claude and the others go on.
    func stop(_ job: Job, of talk: Talk) {
        guard job.state == .running, talk.stopping.insert(job.id).inserted else { return }
        talk.trouble = nil
        send(.stopJob(id: talk.id, job: job.id))
    }
}

/// How many are at work, beside the session's buddy. It opens the list of them.
struct WorkMenu: View {
    let model: BoardModel, talk: Talk
    /// Only the number, where words would push out others.
    var brief = false
    @State private var open = false

    var body: some View {
        let work = talk.session.work, going = talk.session.going
        let ended = work.ended, failed = work.contains { $0.state == .failed }
        let words = going.isEmpty ? ended.words : going.counted
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Group {
                    if going.isEmpty { Image(systemName: ended.symbol) } else {
                        Image(systemName: "circle.dotted").symbolEffect(.rotate.byLayer, options: .repeat(.continuous))
                    }
                }
                .font(.system(size: 12, weight: .medium))
                Text(brief ? String(words.prefix { $0 != " " }) : words).font(.small).monospacedDigit().contentTransition(.numericText()).animation(.easeOut(duration: 0.15), value: words)
            }
            .foregroundStyle(going.isEmpty ? failed ? Color.bad : .soft : .ink)
            .padding(.horizontal, 10).frame(height: 32)
        }
        .buttonStyle(Quiet(radius: 16, fill: open ? Ink.on : nil)).fixedSize()
        .help(going.told.map { "\($0). Show them" } ?? "\(words). Show them")
        .accessibilityLabel(going.told ?? words)
        .popover(isPresented: $open, arrowEdge: .top) { WorkCard(model: model, talk: talk) }
    }
}

/// The list on a sheet of its own.
struct WorkCard: View {
    let model: BoardModel, talk: Talk
    static let width: CGFloat = 360, most: CGFloat = 440

    var body: some View {
        ScrollView {
            WorkList(model: model, talk: talk).padding(EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 20))
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: Self.width).frame(maxHeight: Self.most)
        .fixedSize(horizontal: false, vertical: true)
        .letters(14).foregroundStyle(.ink)
        .environment(\.larger, model.larger)
    }
}

/// Everyone and everything that works for one session.
struct WorkList: View {
    let model: BoardModel, talk: Talk
    /// Parts of a workflow someone opened or closed. The others are open while they run.
    @State private var turned: [String: Bool] = [:]

    var body: some View {
        // Seconds are only counted while there is something to count.
        TimelineView(.periodic(from: .now, by: talk.session.going.isEmpty ? 3600 : 1)) { _ in
            let now = model.clock.now()
            VStack(alignment: .leading, spacing: 14) {
                ForEach(talk.session.work) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        JobRow(job: job, own: talk.session.buddy, now: now, stopping: talk.stopping.contains(job.id)) { model.stop(job, of: talk) }
                        if !job.phases.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(job.phases.enumerated()), id: \.offset) { at, phase in part(phase, "\(job.id) \(at)", now, over: job.state != .running) }
                            }
                            .padding(.leading, 34)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func part(_ phase: Job.Phase, _ id: String, _ now: Date, over: Bool) -> some View {
        let open = turned[id] ?? (phase.stage == .now)
        VStack(alignment: .leading, spacing: 8) {
            if !phase.title.isEmpty {
                Button { turned[id] = !open } label: {
                    HStack(spacing: 8) {
                        Image(systemName: symbol(phase, over)).letters(12).frame(width: 16).accessibilityHidden(true)
                        Text(phase.title).fontWeight(phase.stage == .now ? .semibold : .regular).lineLimit(1).truncationMode(.tail)
                        Text(phase.stage == .ahead && over ? "Not run" : phase.note).letters(13).monospacedDigit().foregroundStyle(.soft).lineLimit(1).layoutPriority(1)
                        if phase.stage != .ahead { Image(systemName: "chevron.right").letters(9, .semibold).foregroundStyle(.soft).rotationEffect(.degrees(open ? 90 : 0)) }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(phase.stage == .now ? Color.ink : .soft)
                    .padding(.horizontal, 6).frame(height: 28)
                }
                .buttonStyle(Quiet(radius: 8)).padding(.leading, -6)
                .allowsHitTesting(phase.stage != .ahead)
                .accessibilityValue(phase.stage == .ahead ? over ? "" : "Still to come" : open ? "Open" : "Closed")
            }
            if open || phase.title.isEmpty {
                ForEach(phase.jobs) { JobRow(job: $0, own: talk.session.buddy, now: now) }
            }
        }
    }

    private func symbol(_ phase: Job.Phase, _ over: Bool) -> String {
        switch phase.stage {
        case .ahead: over ? "minus.circle" : "circle"
        case .now: "circle.inset.filled"
        case .over: phase.jobs.contains { $0.state == .failed } ? "xmark.circle" : phase.jobs.contains { $0.state == .stopped } ? "minus.circle" : "checkmark.circle"
        }
    }
}

/// Who it is, what it does, and for how long.
private struct JobRow: View {
    let job: Job, own: Buddy, now: Date
    var stopping = false
    var stop: (() -> Void)?

    var body: some View {
        let time = job.time(at: now), failed = job.state == .failed, stops = stop != nil && job.state == .running && !stopping
        HStack(alignment: .top, spacing: 10) {
            face.frame(width: 24, height: 20).padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(job.name).lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    if job.state == .done { Image(systemName: "checkmark").letters(10, .semibold).foregroundStyle(.soft).accessibilityLabel("Done") }
                }
                .padding(.trailing, stops ? 26 : 0)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(stopping && job.state == .running ? "Stopping" : job.under).foregroundStyle(failed ? Color.bad : .soft).lineLimit(failed ? 3 : job.state == .done ? 2 : 1).truncationMode(.tail)
                        .help(job.line).frame(maxWidth: .infinity, alignment: .leading)
                    if !time.isEmpty { Text(time).monospacedDigit().foregroundStyle(.soft).fixedSize() }
                }
                .letters(13)
            }
            .opacity(job.state == .waiting ? 0.7 : 1)
            .accessibilityElement(children: .combine)
            .overlay(alignment: .topTrailing) {
                if let stop, stops { Sign(symbol: "stop.fill", name: "Stop “\(job.name)”", size: 10, frame: 24, radius: 12, act: stop).offset(x: 7, y: -4) }
            }
        }
    }

    @ViewBuilder private var face: some View {
        switch job.kind {
        case .agent: BuddyView(job.buddy(beside: own), job.act, size: 1, bust: true, still: true).accessibilityHidden(true)
        case .workflow: Image(systemName: "point.3.connected.trianglepath.dotted").letters(14).accessibilityLabel("Workflow")
        case .command: Image(systemName: "terminal").letters(14).accessibilityLabel("Command")
        }
    }
}
