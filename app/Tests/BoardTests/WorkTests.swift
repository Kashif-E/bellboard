import AppKit
import SwiftUI
import Testing
@testable import Board

/// Agents, workflows and what else goes on beside a turn.
@MainActor
struct WorkTests {
    private func job(_ id: String, _ kind: Job.Kind = .agent, _ state: Job.State = .running, line: String = "", since: Double = 0, until: Double? = nil, _ phases: [Job.Phase] = []) -> Job {
        Job(id: id, kind: kind, name: "Look at \(id)", state: state, line: line, since: since, until: until, phases: phases)
    }

    private func rig(_ work: [Job], _ state: Session.State = .ready) -> Rig {
        var session = Session.plain("a", state)
        session.work = work
        let rig = Rig([session, .plain("b")])
        rig.model.go(to: "a")
        rig.clear()
        return rig
    }

    @Test func theyAreCountedInWords() {
        #expect([job("1")].told == "1 agent running" && [job("1"), job("2")].told == "2 agents running")
        #expect([job("1", .workflow)].counted == "1 workflow" && [job("1", .command), job("2", .command)].counted == "2 commands")
        #expect([job("1"), job("2", .workflow)].counted == "2 running" && [job("1"), job("2", .workflow)].told == "2 running")
        #expect([Job]().told == nil)
    }

    @Test func onlyWhatRunsIsCounted() {
        let rig = rig([job("1", .agent, .done), job("2"), job("3", .agent, .failed)])
        #expect(rig.talk("a").session.going.map(\.id) == ["2"])
    }

    @Test func aWorkflowWithPartsLeavesTheCountToThem() {
        let parts = [Job.Phase(title: "Read", jobs: [job("1")])], loose = [Job.Phase(title: "", jobs: [job("1")])]
        #expect(job("w", .workflow, line: "Read, 0 of 1 done", parts).under == "Workflow")
        #expect(job("w", .workflow, line: "0 of 1 done", loose).under == "0 of 1 done")
        #expect(job("w", .workflow, .done, line: "1 agent", parts).under == "1 agent" && job("a", .agent, .stopped).under == "Stopped")
    }

    /// Claude's turn is over, and what it started is not.
    @Test func aBuddyCheersOnlyWhenAllIsDone() {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.model.go(to: "b")
        rig.change("a") { ($0.state, $0.unread, $0.work) = (.ready, true, [job("1")]) }
        #expect(rig.talk("a").pleased && rig.talk("a").act() == .rest)
        rig.change("a") { $0.work = [job("1", .agent, .done)] }
        #expect(rig.talk("a").act() == .cheer)
    }

    @Test func timeIsTold() {
        let start = 1_798_185_510_000.0, now = { (seconds: Double) in Date(engine: start + seconds * 1000) }
        let going = job("1", since: start)
        #expect(going.time(at: now(8.9)) == "8 s" && going.time(at: now(61)) == "1 min" && going.time(at: now(3900)) == "1 h 5 min")
        #expect(going.time(at: now(-3)) == "0 s", "the engine's clock may be a moment ahead")
        #expect(job("1", since: start, until: start + 14000).time(at: now(9000)) == "14 s", "what is over does not go on counting")
        #expect(job("1", .agent, .stopped, since: start).time(at: now(600)) == "", "nor what was cut off, whenever that was")
        #expect(job("1", .agent, .waiting).time(at: now(0)) == "", "and what has not begun has no time")
    }

    @Test func aPartOfAWorkflowSaysWhereItStands() {
        let part = { (states: [Job.State]) in Job.Phase(title: "Read", jobs: states.enumerated().map { job("\($0.offset)", .agent, $0.element) }) }
        #expect(part([]).stage == .ahead && part([]).note == "")
        #expect(part([.done, .waiting]).stage == .now && part([.done, .failed, .running]).note == "2 of 3 done")
        #expect(part([.done, .done]).stage == .over && part([.done, .done]).note == "2 agents")
        #expect(part([.done, .failed]).note == "1 of 2 failed")
        #expect(part([.done, .stopped, .stopped]).stage == .over && part([.done, .stopped, .stopped]).note == "2 of 3 stopped")
    }

    @Test func whatWasStoppedDidNotFinish() {
        #expect([job("1", .agent, .done), job("2", .command, .done)].ended == ("2 finished", "checkmark"))
        #expect([job("1", .agent, .done), job("2", .agent, .stopped)].ended == ("1 stopped", "stop"))
        #expect([job("1", .agent, .failed), job("2", .agent, .stopped)].ended == ("1 failed", "xmark"))
    }

    @Test func oneIsStoppedOnce() {
        let rig = rig([job("1"), job("2")]), talk = rig.talk("a")
        rig.model.stop(job("1"), of: talk)
        rig.model.stop(job("1"), of: talk)
        #expect(rig.said == [.stopJob(id: "a", job: "1")])
        rig.change("a") { $0.work[0].state = .stopped }
        #expect(talk.stopping.isEmpty)
        // An agent that is written to again wakes up under the same name.
        rig.change("a") { $0.work[0].state = .running }
        rig.clear()
        rig.model.stop(job("1"), of: talk)
        #expect(rig.said == [.stopJob(id: "a", job: "1")])
        rig.model.stop(job("3", .agent, .done), of: talk)
        #expect(rig.said.count == 1)
    }

    @Test func oneThatCannotBeStoppedCanBeTriedAgain() {
        let rig = rig([job("1")]), talk = rig.talk("a")
        rig.model.stop(job("1"), of: talk)
        rig.model.hear(.trouble(id: "a", words: "Claude could not stop that."))
        #expect(talk.stopping.isEmpty && talk.trouble != nil)
        rig.model.stop(job("1"), of: talk)
        #expect(talk.trouble == nil && talk.stopping == ["1"])
    }

    @Test func eachHasItsOwnBuddy() {
        let agents = (1...7).map { job("\($0)") }
        for own in [Session.plain("a").buddy, .fox] {
            let buddies = agents.map { $0.buddy(beside: own) }
            #expect(!buddies.contains(own) && Set(buddies).count == 7, "neighbours in a workflow are told apart")
            #expect(buddies == agents.map { $0.buddy(beside: own) })
        }
    }

    @Test func theListFitsItsSheet() async throws {
        for dark in [false, true] {
            for step in [0, 4] {
                let model = Sample.model(.agents)
                for _ in 0..<step { model.resize(1) }
                let talk = try #require(model.talks["recipe-box"])
                let sheet = NSHostingView(rootView: WorkCard(model: model, talk: talk).background(Color.page).environment(\.colorScheme, dark ? .dark : .light))
                let size = sheet.fittingSize
                #expect(size.width == WorkCard.width && size.height > 200 && size.height <= WorkCard.most, "\(size)")
            }
        }
    }
}
