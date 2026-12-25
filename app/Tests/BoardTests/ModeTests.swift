import AppKit
import Testing
@testable import Board

/// What Claude may do without asking.
@MainActor
struct ModeTests {
    private func rig(_ mode: Mode?, _ body: (inout Session) -> Void = { _ in }) -> Rig {
        var session = Session.plain("a")
        session.mode = mode
        body(&session)
        let rig = Rig([session, .plain("b")])
        rig.model.go(to: "a")
        rig.clear()
        return rig
    }

    @Test func theKeyGoesThroughTheModesAndRoundAgain() {
        let rig = rig(.ask)
        for mode in [Mode.edits, .plan, .auto, .ask] {
            rig.clear()
            #expect(rig.model.press(.backTab, typing: true))
            #expect(rig.said == [.mode(id: "a", mode: mode)])
            // What is shown is what the engine says, so a refusal cannot be missed.
            rig.change("a") { $0.mode = mode }
            #expect(rig.model.mode == mode)
        }
    }

    @Test func aModeThatIsNotOnOfferLeadsBackToAsking() {
        #expect(Mode.after(.unchecked) == .ask && Mode.after(.never) == .ask)
        #expect(Mode.after(nil) == .edits && Mode.after(.ask) == .edits)
    }

    @Test func theKeyIsOnlyForWhoeverWrites() {
        let rig = rig(.ask)
        #expect(!rig.model.press(.backTab, typing: false), "it goes back one control")
        rig.model.perform(.find)
        #expect(!rig.model.press(.backTab, typing: true))
        rig.model.perform(.resume)
        #expect(!rig.model.press(.backTab, typing: true) && !rig.model.hasMode)
        #expect(!rig.said.contains { if case .mode = $0 { true } else { false } })
    }

    @Test func claudesOwnScreenKeepsTheKeyAndTheMode() {
        let rig = rig(.auto) { $0.terminal = true }
        #expect(!rig.model.hasMode && !rig.model.press(.backTab, typing: true))
        rig.model.choose(.plan)
        #expect(rig.said.isEmpty)
    }

    @Test func choosingWhatItIsInSaysNothing() {
        let rig = rig(.plan)
        rig.model.choose(.plan)
        #expect(rig.said.isEmpty)
        rig.model.choose(.ask, for: rig.talk("b"))
        #expect(rig.said == [.mode(id: "b", mode: .ask)], "each pane has its own")
    }

    @Test func aRefusalIsOldOnceAnotherIsChosen() {
        let rig = rig(.ask)
        rig.model.hear(.trouble(id: "a", words: "Claude cannot change to that mode here."))
        rig.model.choose(.plan)
        #expect(rig.talk("a").trouble == nil && rig.said == [.mode(id: "a", mode: .plan)])
        #expect(!rig.model.canBeUsual)
        rig.model.choose(nil)
        #expect(rig.said.count == 1, "a session that has begun has a mode")
    }

    @Test func aNewSessionBeginsInTheChosenMode() throws {
        let rig = rig(.auto)
        rig.model.perform(.newSession)
        rig.model.hear(.folders([Folder(path: "/work/tide", name: "tide", used: 1, open: false, git: true, earlier: [])]))
        #expect(rig.model.mode == nil && rig.model.hasMode, "it does not take over the mode of the one before")
        #expect(rig.model.press(.backTab, typing: true) && rig.model.press(.backTab, typing: true))
        #expect(rig.model.mode == .plan)
        rig.model.start.task = "Look"
        rig.clear()
        rig.model.begin()
        guard case .open(_, "/work/tide", false, false, "Look", .plan)? = rig.said.first else { Issue.record("\(rig.said)"); return }

        // Until it has begun, what Claude's own settings say can be had back.
        #expect(rig.model.press(.backTab, typing: true) && rig.model.press(.backTab, typing: true) && rig.model.mode == .ask)
        #expect(rig.model.press(.backTab, typing: true) && rig.model.mode == nil)
        rig.model.choose(.auto)
        rig.model.choose(nil)
        #expect(rig.model.mode == nil)
        // A path was typed, and the keyboard is in the box for the task.
        rig.model.start.typePath()
        #expect(rig.model.press(.backTab, typing: true) && rig.model.mode == .edits)
        // The next new session starts afresh.
        rig.model.leaveStart()
        rig.model.perform(.newSession)
        #expect(rig.model.mode == nil)
    }
}
