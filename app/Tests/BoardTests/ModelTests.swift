import Foundation
import Testing
@testable import Board

@MainActor
struct OwnScreenTests {
    /// Going there waits for a quiet moment. Coming back never does: Claude may be asking or busy over there.
    @Test(arguments: [Session.State.starting, .working, .asking, .ready, .stopped]) func thereIsAlwaysAWayBack(_ state: Session.State) {
        let rig = Rig([.plain("a")])
        rig.change("a") { ($0.terminal, $0.state) = (true, state) }
        rig.clear()
        #expect(rig.model.can(.terminal))
        rig.model.perform(.terminal)
        guard case .terminal(id: "a", on: false, dark: _, columns: _, lines: _)? = rig.sent.first else { Issue.record("not sent: \(rig.sent)"); return }
    }

    @Test func goingThereWaitsForAQuietMoment() {
        let rig = Rig([.plain("a", .working), .plain("b", ask: .run("r1"))])
        #expect(!rig.model.can(.terminal))
        rig.model.go(to: "b")
        #expect(!rig.model.can(.terminal))
    }
}

@MainActor
struct AnswerTests {
    @Test func anAnswerInAPaneGoesAtOnce() {
        let rig = Rig([.plain("a", ask: .run("r1"))])
        rig.clear()
        #expect(rig.model.waiting == 1)
        #expect(rig.model.press(.commandEnter, typing: true))
        #expect(rig.sent == [.answer(id: "a", ask: "r1", reply: .allow)])
        // It is not offered twice while the engine catches up.
        #expect(rig.model.waiting == 0)
        #expect(!rig.model.press(.commandEnter, typing: true))
        rig.change("a") { ($0.ask, $0.state) = (.run("r2"), .asking) }
        #expect(rig.model.waiting == 1)
    }

    @Test func escapeSaysNoAndTheBoxAsksWhatInstead() {
        let rig = Rig([.plain("a", ask: .run("r1"))])
        rig.clear()
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.sent == [.answer(id: "a", ask: "r1", reply: .deny(words: nil))])
        #expect(rig.talk("a").prompt == "Tell it what to do instead")
        #expect(rig.talk("a").status(at: .now) == "Not run. What should it do instead?")
        rig.change("a") { ($0.ask, $0.state) = (nil, .stopped) }
        #expect(rig.talk("a").prompt == "Tell it what to do instead")
        rig.change("a") { $0.state = .working }
        #expect(rig.talk("a").prompt == "Message a")
    }

    @Test func aHeldAnswerCanBeTakenBackForSixSeconds() {
        let rig = Rig([.plain("a"), .plain("b", ask: .run("r1"))])
        rig.model.perform(.catchUp)
        rig.clear()
        rig.model.answer(rig.talk("b"), .allow)
        rig.wait(5.9)
        #expect(rig.sent == [])
        #expect(rig.model.held["b"]?.words == "Allowed once")
        #expect(rig.model.waiting == 0)
        rig.model.takeBack("b")
        #expect(rig.model.waiting == 1)
        rig.wait(20)
        #expect(rig.sent == [])

        rig.model.answer(rig.talk("b"), .deny(words: nil))
        rig.wait(6)
        #expect(rig.sent == [.answer(id: "b", ask: "r1", reply: .deny(words: nil))])
        // The card stays put, but there is nothing left to undo.
        #expect(rig.model.held["b"] != nil)
        #expect(rig.model.held["b"]?.callOff == nil)
        rig.model.takeBack("b")
        #expect(rig.model.held["b"] != nil)
    }

    @Test func undoBringsAnEnlargedSessionBackEnlarged() {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.model.go(to: "a")
        rig.model.openBeside("b")
        rig.model.perform(.enlargePane)
        #expect(rig.model.visible == ["b"])
        rig.model.close("b")
        rig.model.undoSlip()
        #expect(rig.model.visible == ["b"] && rig.model.front == "b" && rig.model.panes.ids == ["a", "b"])
    }

    @Test func anAnswerTakenBackIsNoLongerPicked() {
        let choices = [Choice(label: "Yes", note: ""), Choice(label: "No", note: "")]
        for several in [false, true] {
            let rig = Rig([.plain("a"), .plain("b", ask: .questions(id: "q", [Question(title: "Sure?", options: choices, several: several)]))])
            let talk = rig.talk("b")
            rig.model.perform(.catchUp)
            rig.model.pick("Yes", in: talk)
            if several { rig.model.next(in: talk) }
            #expect(rig.model.held["b"] != nil && talk.isPicked("Yes"))
            rig.model.takeBack("b")
            // Several stay picked, because only "Done" was taken back.
            #expect(talk.isPicked("Yes") == several)
        }
    }

    @Test func leavingThePageSendsWhatWasHeld() {
        for leave in [{ $0.perform(.catchUp) }, { $0.go(to: "a") }, { $0.perform(.newSession) }, { $0.settle() }] as [(BoardModel) -> Void] {
            let rig = Rig([.plain("a"), .plain("b", ask: .run("r1"))])
            rig.model.perform(.catchUp)
            rig.model.answer(rig.talk("b"), .allow)
            rig.clear()
            leave(rig.model)
            #expect(rig.sent.contains(.answer(id: "b", ask: "r1", reply: .allow)))
            rig.wait(10)
            #expect(rig.sent.filter { if case .answer = $0 { true } else { false } }.count == 1)
        }
    }

    @Test func aHeldAnswerIsDroppedWhenTheQuestionIsWithdrawn() {
        let rig = Rig([.plain("a"), .plain("b", ask: .run("r1"))])
        rig.model.perform(.catchUp)
        rig.model.answer(rig.talk("b"), .allow)
        rig.clear()
        rig.change("b") { ($0.ask, $0.state) = (.run("r2"), .asking) }
        rig.wait(10)
        #expect(rig.sent == [])
        #expect(rig.model.held["b"] == nil)
        #expect(rig.model.waiting == 1)
    }

    @Test func aNewQuestionTakesTheAnsweredCardsPlace() {
        let rig = Rig([.plain("a"), .plain("b", ask: .run("r1"))])
        rig.model.perform(.catchUp)
        rig.model.answer(rig.talk("b"), .allow)
        rig.wait(6)
        rig.change("b") { ($0.ask, $0.state) = (nil, .working) }
        #expect(rig.model.held["b"] != nil)
        rig.change("b") { ($0.ask, $0.state) = (.run("r2"), .asking) }
        #expect(rig.model.held["b"] == nil)
        #expect(rig.model.waiting == 1)
    }

    @Test func severalQuestionsAreAnsweredOneAfterAnother() {
        let ask = Ask.pick("q", Question("Colour?", ["Red", "Blue"]), Question("Sizes?", ["S", "M", "L"], several: true), Question("When?", ["Now"]))
        let rig = Rig([.plain("a", ask: ask)])
        rig.clear()
        let talk = rig.talk("a")
        #expect(!rig.model.press(.digit(2), typing: true))
        #expect(rig.model.press(.digit(2), typing: false))
        #expect(talk.current?.title == "Sizes?")
        #expect(rig.model.press(.digit(3), typing: false))
        #expect(rig.model.press(.digit(1), typing: false))
        #expect(talk.isPicked("L") && talk.isPicked("S") && !talk.isPicked("M"))
        #expect(talk.current?.title == "Sizes?")
        #expect(rig.model.press(.commandEnter, typing: false))
        #expect(rig.sent == [])
        rig.model.write("After lunch", in: talk)
        rig.model.post(talk)
        #expect(rig.sent == [.answer(id: "a", ask: "q", reply: .choose(answers: [["Blue"], ["S", "L"], ["After lunch"]]))])
        #expect(talk.draft == "")
    }

    @Test func otherWordsAnswerASingleQuestion() {
        let rig = Rig([.plain("a", ask: .pick("q", Question("Colour?", ["Red", "Blue"])))])
        rig.clear()
        #expect(rig.talk("a").prompt == "Or say something else")
        rig.model.write("  Neither ", in: rig.talk("a"))
        rig.model.post(rig.talk("a"))
        #expect(rig.sent == [.answer(id: "a", ask: "q", reply: .said(words: "Neither"))])
    }

    @Test func wordsToAPermissionGoAsAMessage() {
        // The engine turns them into a no with those words, and the box says so.
        let rig = Rig([.plain("a", ask: .run("r1")), .plain("b", ask: .trust(id: "t", folder: "/work/b"))])
        #expect(rig.talk("a").prompt == "Or say no, and what to do instead")
        #expect(rig.talk("b").prompt == "Or say no, and what to do instead")
        rig.clear()
        rig.model.write("Use staging", in: rig.talk("a"))
        rig.model.post(rig.talk("a"))
        #expect(rig.sent == [.say(id: "a", text: "Use staging", files: [])])
    }
    /// Words begun before a request came were not meant as its answer.
    @Test func wordsAlreadyOnTheirWayAreNotTakenForANo() {
        let rig = Rig([.plain("a", .working)])
        let talk = rig.talk("a")
        rig.model.write("Also add a test", in: talk)
        rig.model.hear(.session(.plain("a", ask: .run("r1"))))
        rig.clear()
        rig.model.post(talk)
        #expect(rig.said.isEmpty && talk.draft == "Also add a test")
        #expect(talk.status(at: rig.now) == "Sending this says no")
        rig.wait(2.5)
        rig.model.post(talk)
        #expect(rig.said == [.say(id: "a", text: "Also add a test", files: [])])
        #expect(talk.status(at: rig.now) == "Waiting for you")
    }

    @Test func theLineAboveTheBoxSaysWhatSendingDoes() {
        let rig = Rig([
            .plain("a", ask: .run("r")), .plain("b", ask: .plan(id: "p", text: "1. Look")), .plain("c", ask: .pick("q", Question("Which?", ["One", "Two"]))),
        ])
        for (id, words) in [("a", "Sending this says no"), ("b", "Sending this asks for a change"), ("c", "Sending this is your answer")] {
            let talk = rig.talk(SessionID(id))
            #expect(talk.status(at: rig.now) == "Waiting for you")
            rig.model.write("Hm", in: talk)
            #expect(talk.status(at: rig.now) == words)
        }
    }
}

@MainActor
struct WritingTests {
    @Test func draftsStayWithTheirSession() {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.model.write("half a thought", in: rig.talk("a"))
        rig.model.attach(["/x/one.png", "/x/one.png"], to: "a")
        rig.model.go(to: "b")
        #expect(rig.talk("b").draft == "")
        rig.model.go(to: "a")
        #expect(rig.talk("a").draft == "half a thought")
        #expect(rig.talk("a").files == ["/x/one.png"])
        rig.clear()
        rig.model.post(rig.talk("a"))
        #expect(rig.said == [.say(id: "a", text: "half a thought", files: ["/x/one.png"])])
        #expect(rig.talk("a").files == [])
        rig.model.post(rig.talk("a"))
        #expect(rig.said.count == 1)
    }

    @Test func theFirstLetterWakesASleepingSession() {
        let rig = Rig([.plain("a", .asleep), .plain("b")])
        rig.clear()
        rig.model.write("h", in: rig.talk("a"))
        rig.model.write("he", in: rig.talk("a"))
        rig.model.write("h", in: rig.talk("b"))
        #expect(rig.sent == [.warm(id: "a")])
    }

    @Test func escapeStopsOnlyWhenNothingElseIsOpen() {
        let rig = Rig([.plain("a", .working)])
        rig.model.read("/x", of: "a")
        rig.clear()
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.model.review == nil)
        #expect(rig.sent == [])
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.sent == [.stop(id: "a")])
        rig.change("a") { $0.state = .ready }
        #expect(!rig.model.press(.escape, typing: true))
    }

    @Test func talkingEndsInTheBoxOrGoes() async throws {
        let rig = Rig([.plain("harbour-site", .working)])
        let talk = rig.talk("harbour-site")
        rig.model.write("Also", in: talk)
        rig.clear()
        rig.model.perform(.talk)
        #expect(talk.act(listening: rig.model.voice != nil) == .listen)
        rig.model.hear(Ear.Heard.listening)
        rig.model.hear(.level(0.5))
        rig.model.hear(.words(settled: "play a", guess: "chime"))
        #expect(rig.model.voice?.levels.last == 0.5)
        #expect(rig.model.voice?.words(working: true) == "Listening while Claude works")
        rig.model.endVoice(.edit)
        rig.model.hear(.done("play a chime"))
        #expect(rig.model.voice == nil)
        #expect(talk.draft == "Also play a chime")
        #expect(rig.sent == [])

        rig.model.perform(.talk)
        #expect(rig.model.press(.enter, typing: false))
        rig.model.hear(.done("twice"))
        #expect(rig.sent == [.say(id: "harbour-site", text: "Also play a chime twice", files: [])])

        rig.model.perform(.talk)
        #expect(rig.model.press(.escape, typing: false))
        #expect(rig.model.voice == nil)
        #expect(rig.sent.count == 1)
        for _ in 0..<50 where await rig.ear.calls.count < 5 { try await Task.sleep(for: .milliseconds(10)) } // tautology-ok: waits at most half a second for the ear's own actor, and the checks below fail if it never came
        let calls = await rig.ear.calls
        #expect(calls.contains("start harbour-site,main"))
        #expect(calls.contains("cancel"))
    }
}

@MainActor
struct ListeningTests {
    private func rig(_ sessions: [Session] = [.plain("a"), .plain("b")]) -> Rig {
        let rig = Rig(sessions)
        rig.model.perform(.talk)
        rig.model.hear(.words(settled: "play a", guess: "chime"))
        rig.clear()
        return rig
    }

    /// Return and Escape belong to the pane in front, so nobody may go on listening behind it.
    @Test func leavingEndsItAndTheWordsWaitInTheirBox() {
        let ways: [(String, (Rig) -> Void)] = [
            ("another session", { $0.model.go(to: "b") }),
            ("the new session page", { $0.model.perform(.newSession) }),
            ("catching up", { $0.model.perform(.catchUp) }),
            ("dropped beside", { $0.model.place("b", .right, of: "a") }),
            ("traded", { $0.model.swap("a", for: "b") }),
            ("Claude’s own screen", { $0.change("a") { $0.terminal = true } }),
        ]
        for (name, leave) in ways {
            let rig = rig()
            leave(rig)
            #expect(rig.model.voice?.stage == .finishing, "\(name)")
            #expect(!rig.model.press(.enter, typing: true), "\(name)")
            rig.model.hear(.done("play a chime"))
            #expect(rig.model.voice == nil, "\(name)")
            #expect(rig.talk("a").draft == "play a chime", "\(name)")
            #expect(!rig.sent.contains { if case .say = $0 { true } else { false } }, "\(name)")
        }
    }

    @Test func clickingIntoAnotherPaneEndsItToo() {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.model.place("b", .right, of: "a")
        rig.model.go(to: "a")
        rig.model.perform(.talk)
        rig.model.touch("b")
        #expect(rig.model.voice?.stage == .finishing)
        #expect(!rig.model.press(.enter, typing: true))
        // Escape is for what is in front, and what was said is not lost by it.
        #expect(!rig.model.press(.escape, typing: true))
        let asked = rig.talk("a").wantsKeys
        rig.model.hear(.done("play a chime"))
        #expect(rig.talk("a").draft == "play a chime")
        #expect(rig.talk("a").wantsKeys == asked, "the keyboard stays where the person went")
    }

    @Test func whatWasOnItsWayStillGoes() {
        let rig = rig()
        #expect(rig.model.press(.enter, typing: false))
        rig.model.go(to: "b")
        rig.model.hear(.done("play a chime"))
        #expect(rig.said == [.say(id: "a", text: "play a chime", files: [])])
    }

    @Test func theNextOneIsHeardAsSoonAsTheLastIsWrittenDown() {
        let rig = rig()
        rig.model.go(to: "b")
        rig.model.perform(.talk)
        #expect(rig.model.voice?.id == "a")
        rig.model.hear(.done("play a chime"))
        #expect(rig.model.voice?.id == "b")
        #expect(rig.talk("a").draft == "play a chime")
    }

    @Test func searchingComesBeforeTalking() {
        let rig = rig()
        rig.model.perform(.find)
        #expect(!rig.model.press(.enter, typing: true))
        #expect(rig.model.press(.escape, typing: true))
        #expect(!rig.model.finding)
        #expect(rig.model.voice?.stage == .starting)
    }

    @Test func quittingKeepsWhatWasHeard() {
        let rig = rig()
        rig.model.settle()
        #expect(rig.talk("a").draft == "play a chime")
        #expect(rig.model.voice == nil)
    }
}

@MainActor
struct StartingTests {
    private func rig() -> Rig {
        let rig = Rig([.plain("a")])
        rig.model.perform(.newSession)
        rig.model.hear(.folders([Folder(path: "/w/new", name: "new", used: 1, open: false, git: true, earlier: [])]))
        rig.model.start.task = "A long first task"
        return rig
    }

    private func opened(_ rig: Rig) -> [SessionID] { rig.sent.compactMap { if case .open(let id, _, _, _, _, _) = $0 { id } else { nil } } }

    @Test func aRefusedFolderLeavesTheTaskAlone() {
        let rig = rig()
        rig.model.begin()
        rig.model.hear(.trouble(id: nil, words: "That folder is not there any more. Choose another one."))
        #expect(rig.model.page == .start)
        #expect(rig.model.start.task == "A long first task")
        rig.model.begin()
        #expect(opened(rig).count == 2)
    }

    @Test func theTaskIsClearedOnceItsSessionIsHere() throws {
        let rig = rig()
        rig.model.begin()
        // Twice in a hurry is still one session.
        rig.model.begin()
        #expect(opened(rig).count == 1)
        rig.model.hear(.session(.plain(try #require(opened(rig).first), .starting)))
        #expect(rig.model.page == .sessions)
        #expect(rig.model.start.task.isEmpty)
    }

    @Test func aPathFromHomeOffersWhatMatches() {
        let rig = rig()
        rig.model.hear(.folders([Folder(path: NSHomeDirectory() + "/Projects/Shop", name: "Shop", used: 1, open: false, git: true, earlier: [])]))
        rig.model.start.typePath()
        rig.model.start.path = "~/pro"
        #expect(rig.model.start.offered.map(\.name) == ["Shop"])
    }
}

/// Claude's own screen, closing and quitting end what goes on in the background, so someone is asked first.
@MainActor
struct BackgroundTests {
    private func rig() -> Rig {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.change("a") { $0.background = "Run every test" }
        rig.clear()
        return rig
    }

    @Test func closingAsksFirst() throws {
        let rig = rig()
        rig.model.perform(.closeSession)
        let doubt = try #require(rig.model.doubt)
        #expect(doubt.title == "Close a?")
        #expect(doubt.words == "This stops “Run every test”, which is still running.")
        rig.model.leaveIt()
        #expect(rig.model.doubt == nil && rig.model.order == ["a", "b"])
        rig.wait(10)
        #expect(rig.said == [])

        rig.model.close("a")
        rig.model.goAhead(try #require(rig.model.doubt))
        #expect(rig.model.doubt == nil && rig.model.order == ["b"])
        // It can still be taken back.
        rig.model.undoSlip()
        #expect(rig.model.order == ["a", "b"])
    }

    @Test func claudesOwnScreenAsksFirst() throws {
        let rig = rig()
        rig.model.perform(.terminal)
        #expect(rig.said == [])
        #expect(rig.model.doubt?.words == "This stops “Run every test”, which is still running.")
        rig.model.goAhead(try #require(rig.model.doubt))
        guard case .terminal(id: "a", on: true, dark: _, columns: _, lines: _)? = rig.said.first else { Issue.record("not sent: \(rig.sent)"); return }
        // The way back ends nothing.
        rig.change("a") { $0.terminal = true }
        rig.clear()
        rig.model.perform(.terminal)
        #expect(rig.model.doubt == nil && rig.said.count == 1)
    }

    @Test func nobodyIsAskedWhenNothingRuns() {
        let rig = Rig([.plain("a", .working), .plain("b")])
        rig.model.close("a")
        #expect(rig.model.doubt == nil && rig.model.order == ["b"])
    }

    @Test func quittingNamesWhatItStops() {
        let rig = rig()
        #expect(rig.model.leaving?.title == "a is still working")
        #expect(rig.model.leaving?.words == "This stops “Run every test”, which is still running. The conversation is kept, and you can carry on next time.")
        rig.change("b") { ($0.state, $0.background) = (.working, "Watch the log") }
        #expect(rig.model.leaving?.title == "2 sessions are still working")
        #expect(rig.model.leaving?.words
            == "This stops “Run every test” and “Watch the log”, which are still running. Claude stops where it is. The conversations are kept, and you can carry on next time.")
        rig.change("a") { $0.background = nil }
        rig.change("b") { ($0.state, $0.background) = (.ready, nil) }
        #expect(rig.model.leaving == nil)
    }

    @Test func itsBuddySaysSo() {
        #expect(rig().talk("a").status(at: .now) == "Ready when you are", "the list beside it says what still runs")
    }
}

/// What was written and never reached Claude.
@MainActor
struct UnsentTests {
    @Test func aMessageThatNeverLeftIsBackInFrontOfTheDraft() {
        let rig = Rig([.plain("a", .asleep), .plain("b")])
        rig.model.write("And the clock", in: rig.talk("a"))
        rig.model.attach(["/w/clock.png"], to: "a")
        rig.model.go(to: "b")
        rig.clear()
        rig.model.hear(.back(id: "a", text: "Fix the list", files: ["/w/list.png", "/w/clock.png"]))
        #expect(rig.talk("a").draft == "Fix the list\n\nAnd the clock")
        #expect(rig.talk("a").files == ["/w/list.png", "/w/clock.png"])
        #expect(rig.said == [], "nothing is sent or started for it")
        #expect(rig.kept != nil, "it is kept at once")
        rig.model.hear(.back(id: "b", text: "Only this", files: []))
        #expect(rig.talk("b").draft == "Only this")
    }

    @Test func aMessageForAClosedSessionWaitsForIt() {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.model.close("a")
        rig.wait(6)
        rig.model.hear(.closed(id: "a"))
        rig.model.hear(.back(id: "a", text: "Yes, do it", files: []))
        rig.model.perform(.reopen)
        rig.model.hear(.session(.plain("a", .asleep)))
        #expect(rig.talk("a").draft == "Yes, do it")
    }

    @Test func aClosedSessionComesBackWithItsDraft() throws {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.model.write("half a thought", in: rig.talk("a"))
        rig.model.attach(["/w/one.png"], to: "a")
        rig.model.close("a")
        rig.wait(6)
        rig.model.hear(.closed(id: "a"))
        rig.model.settle()
        // Next time, too.
        for again in [rig, Rig([.plain("b")], closed: [.plain("a", .asleep)], ui: try #require(rig.kept))] {
            again.model.perform(.reopen)
            again.model.hear(.session(.plain("a", .asleep)))
            #expect(again.talk("a").draft == "half a thought")
            #expect(again.talk("a").files == ["/w/one.png"])
        }
    }

    @Test func filesAndTheFirstTaskAreThereNextTime() throws {
        let rig = Rig([.plain("a")])
        rig.model.attach(["/w/one.png", "/w/two.png"], to: "a")
        rig.model.detach("/w/one.png", from: rig.talk("a"))
        rig.model.perform(.newSession)
        rig.model.start.task = "A long first task"
        rig.model.settle()
        let again = Rig([.plain("a")], ui: try #require(rig.kept))
        #expect(again.talk("a").files == ["/w/two.png"])
        #expect(again.model.start.task == "A long first task")
        // What was sent does not come back.
        again.model.post(again.talk("a"))
        #expect(Rig([.plain("a")], ui: try #require(again.kept)).talk("a").files == [])
    }

    @Test func whatWasClosedLastTimeCanBeReopened() {
        let rig = Rig([.plain("a")], closed: [.plain("newest", .asleep), .plain("older", .asleep)])
        rig.clear()
        rig.model.perform(.reopen)
        #expect(rig.sent == [.open(id: "newest", folder: "/work/newest", resume: true, copy: false, say: nil)])
        // Refused: it stays on the list.
        rig.model.hear(.trouble(id: nil, words: "That folder is not there any more. Choose another one."))
        rig.clear()
        rig.model.perform(.reopen)
        #expect(rig.sent == [.open(id: "newest", folder: "/work/newest", resume: true, copy: false, say: nil)])
        rig.model.hear(.session(.plain("newest", .asleep)))
        #expect(rig.model.front == "newest")
        rig.clear()
        rig.model.perform(.reopen)
        #expect(rig.sent == [.open(id: "older", folder: "/work/older", resume: true, copy: false, say: nil)])
        #expect(!rig.model.can(.reopen))
    }
}

@MainActor
struct FindingTests {
    @Test func goingSomewhereEndsTheSearch() {
        for width in [720.0, 1280] {
            let rig = Rig([.plain("tide"), .plain("shop"), .plain("maps")])
            rig.model.width = width
            rig.model.perform(.find)
            rig.model.query = "tide"
            #expect(rig.model.found.map(\.id) == ["tide"])
            rig.model.go(to: "tide")
            #expect(rig.model.found.count == 3 && rig.model.query.isEmpty)
        }
    }

    /// Nothing may be left out of the strip, where no search field says why.
    @Test func theStripShowsEveryone() {
        let rig = Rig([.plain("tide"), .plain("shop"), .plain("maps")])
        rig.model.width = 720
        rig.model.perform(.find)
        rig.model.query = "tide"
        // A click into the conversation takes the keyboard out of the search field.
        rig.model.finding = false
        #expect(rig.model.found.count == 3)
        rig.model.width = 1280
        rig.model.query = "tide"
        rig.model.read(nil, of: "tide")
        #expect(!rig.model.wide && rig.model.found.count == 3)
    }
}

@MainActor
struct ReadingTests {
    @Test func opensAtTheFirstNewItemAndKeepsItsPlace() {
        let rig = Rig([.plain("a"), .plain("b", unread: true, seen: 5)])
        rig.model.hear(.items(id: "b", from: 0, items: says(8)))
        rig.clear()
        rig.model.go(to: "b")
        #expect(rig.talk("b").place == .item(5, below: 96))
        #expect(rig.talk("b").mark == 5)
        #expect(rig.sent.filter { $0 == .seen(id: "b") }.count == 1)
        rig.change("b") { ($0.unread, $0.seen) = (false, 8) }
        // The line stays while it is being read.
        #expect(rig.talk("b").mark == 5)
        rig.talk("b").place = .item(3, below: -20)
        rig.model.go(to: "a")
        #expect(rig.talk("b").mark == nil)
        rig.model.go(to: "b")
        #expect(rig.talk("b").place == .item(3, below: -20))
        #expect(rig.talk("b").mark == nil)
    }

    @Test func aConversationThatArrivesLateStillOpensAtItsNews() {
        let rig = Rig([.plain("a", seen: 2)])
        rig.model.hear(.items(id: "a", from: 0, items: says(4)))
        #expect(rig.talk("a").place == .item(2, below: 96))
    }

    @Test func nothingCountsAsSeenBeforeItHasArrived() {
        let rig = Rig([.plain("a", unread: true, seen: 2)])
        #expect(!rig.sent.contains(.seen(id: "a")))
        rig.model.hear(.items(id: "a", from: 0, items: says(4)))
        #expect(rig.sent.filter { $0 == .seen(id: "a") }.count == 1)
        #expect(rig.talk("a").place == .item(2, below: 96))
    }

    @Test func aNeverReadReplyOpensAtItsTopAndAnOldOneAtItsEnd() {
        let rig = Rig([.plain("a", unread: true), .plain("b")])
        rig.model.hear(.items(id: "a", from: 0, items: says(4)))
        rig.model.hear(.items(id: "b", from: 0, items: says(4)))
        // The whole of the room above it: the page is not scrolled at all.
        #expect(rig.talk("a").place == .item(0, below: Talk.top))
        #expect(rig.talk("a").mark == nil)
        rig.model.go(to: "b")
        #expect(rig.talk("b").place == .end)
    }

    @Test func onlyItemsThatChangedGetANewStamp() {
        let rig = Rig([.plain("a")])
        rig.model.hear(.items(id: "a", from: 0, items: says(4)))
        let old = rig.talk("a").stamps
        rig.model.hear(.items(id: "a", from: 3, items: says(3)))
        #expect(rig.talk("a").items.count == 6)
        #expect(Array(rig.talk("a").stamps.prefix(3)) == Array(old.prefix(3)))
        #expect(rig.talk("a").stamps[3] != old[3])
        rig.talk("a").place = .item(5, below: 0)
        rig.model.hear(.items(id: "a", from: 1, items: []))
        #expect(rig.talk("a").items.count == 1)
        #expect(rig.talk("a").place == .end)
    }

    @Test func newsIsForWhatNobodySaw() {
        let rig = Rig([.plain("a", .working), .plain("b", .working), .plain("c", .working)])
        rig.change("b") { ($0.ask, $0.state) = (.run("r1"), .asking) }
        rig.change("b") { $0.touched = 5 }
        #expect(rig.news == [News(id: "b", name: "b", words: "Run this command?\nnpm test", needsYou: true)])
        rig.change("c") { ($0.state, $0.unread, $0.gist) = (.ready, true, "Found it.") }
        #expect(rig.news.last == News(id: "c", name: "c", words: "Found it.", needsYou: false))
        // In front of someone, so not news.
        rig.change("a") { ($0.state, $0.unread) = (.ready, true) }
        #expect(rig.news.count == 2)
        rig.change("a") { ($0.state, $0.unread) = (.working, false) }
        rig.model.looking = false
        rig.clear()
        rig.change("a") { ($0.state, $0.unread, $0.line) = (.failed, true, "Last command failed") }
        #expect(rig.news == [News(id: "a", name: "a", words: "Last command failed", needsYou: false)])
        #expect(rig.sent == [])
        rig.model.looking = true
        #expect(rig.sent == [.seen(id: "a")])
    }

    @Test func comingBackMarksWhatIsNew() {
        let rig = Rig([.plain("a", .working, seen: 2)])
        rig.model.hear(.items(id: "a", from: 0, items: says(2)))
        rig.model.looking = false
        rig.model.hear(.items(id: "a", from: 2, items: says(2)))
        let place = rig.talk("a").place
        #expect(rig.talk("a").mark == nil)
        rig.model.looking = true
        #expect(rig.talk("a").mark == 2)
        #expect(rig.talk("a").place == place)
    }

    @Test func changesOpenAtTheFileThatWasAskedFor() {
        let rig = Rig([.plain("a")])
        rig.clear()
        rig.model.read("/w/b", of: "a")
        #expect(rig.sent == [.changes(id: "a")])
        #expect(!rig.model.wide)
        let file = { Change(path: "/w/\($0)", name: $0, added: 1, removed: 0, why: "", lines: []) } as (String) -> Change
        rig.model.hear(.changes(id: "a", files: [file("a"), file("b"), file("c")]))
        #expect(rig.model.review?.at == 1)
        #expect(rig.model.press(.bracketRight, typing: false))
        #expect(!rig.model.press(.bracketRight, typing: true))
        #expect(rig.model.review?.at == 2)
        rig.model.looksRight()
        #expect(rig.model.review == nil)
    }
}

@MainActor
struct BoardTests {
    @Test func escapeClosesTheChangesBeforeItRefusesAnything() {
        let rig = Rig([.plain("a", ask: .run("r"))])
        rig.model.hear(.items(id: "a", from: 0, items: says(1)))
        rig.model.read(nil, of: "a")
        rig.clear()
        #expect(rig.model.press(.escape, typing: false))
        #expect(!rig.model.isReviewing && rig.sent.isEmpty)
        #expect(rig.model.press(.escape, typing: false))
        #expect(rig.sent == [.answer(id: "a", ask: "r", reply: .deny(words: nil))])
    }

    @Test func openingWithNoFolderAsksForOne() {
        let rig = Rig()
        rig.model.hear(.folders([]))
        rig.model.begin()
        #expect(rig.model.start.typing)
        #expect(!rig.sent.contains { if case .open = $0 { true } else { false } })
    }

    @Test func goingSomewhereTakesTheFrontPane() {
        let rig = Rig([.plain("a"), .plain("b"), .plain("c")])
        #expect(rig.model.visible == ["a"])
        rig.model.go(to: "b")
        #expect(rig.model.visible == ["b"])
        rig.model.perform(.splitRight)
        #expect(rig.model.visible == ["b", "c"])
        #expect(rig.model.front == "c")
        rig.model.go(to: "a")
        #expect(rig.model.visible == ["b", "a"])
        rig.model.go(to: "b")
        #expect(rig.model.visible == ["b", "a"])
        #expect(rig.model.front == "b")
        #expect(rig.model.shows("a") && !rig.model.shows("c"))
        rig.model.perform(.paneRight)
        #expect(rig.model.front == "a")
        #expect(!rig.model.can(.paneRight) && rig.model.can(.paneLeft))
        rig.model.perform(.enlargePane)
        #expect(rig.model.visible == ["a"])
        rig.model.perform(.enlargePane)
        rig.model.perform(.closePane)
        #expect(rig.model.visible == ["b"])
        #expect(!rig.model.can(.closePane))
    }

    @Test func splittingPrefersWhoeverWaits() {
        let rig = Rig([.plain("a"), .plain("b"), .plain("c", ask: .run("r"))])
        rig.model.perform(.splitBelow)
        #expect(rig.model.visible == ["a", "c"])
        rig.model.perform(.splitRight)
        rig.model.perform(.splitRight)
        // Everyone is on show, so a new one is offered, and lands beside.
        #expect(rig.model.page == .start)
        rig.model.hear(.folders([Folder(path: "/w/new", name: "new", used: 1, open: false, git: true, earlier: [])]))
        rig.clear()
        rig.model.begin()
        guard case .open(let id, "/w/new", false, false, nil, _) = rig.sent.first else { Issue.record("nothing opened"); return }
        rig.model.hear(.session(.plain(id, .starting)))
        #expect(rig.model.page == .sessions)
        #expect(rig.model.visible.count == 4)
        #expect(rig.model.front == id)
        #expect(rig.model.order.first == id)
    }

    @Test func theWaitingAreVisitedInTurn() {
        let rig = Rig([.plain("a"), .plain("b", ask: .run("1")), .plain("c"), .plain("d", ask: .run("2"))])
        #expect(rig.model.elsewhere == ["b", "d"])
        for wanted in ["b", "d", "b"] {
            rig.model.perform(.nextWaiting)
            #expect(rig.model.front == wanted)
        }
        rig.model.perform(.nextSession)
        #expect(rig.model.front == "c")
    }

    @Test func layingEverythingOutGoesBack() {
        let rig = Rig([.plain("a"), .plain("b"), .plain("c", .asleep)])
        rig.model.perform(.layOutAll)
        #expect(Set(rig.model.visible) == ["a", "b"])
        rig.model.perform(.layOutAll)
        #expect(rig.model.visible == ["a"])
    }

    /// Every pane laid out counts as seen, so it has to be one that can be read.
    @Test func layingOutShowsWhoeverMattersMostAndSaysWhoIsMissing() throws {
        let sessions: [Session] = [
            .plain("rests"), .plain("sleeps", .asleep), .plain("works", .working), .plain("new", unread: true, seen: 1), .plain("works too", .working),
            .plain("asks", ask: .run("r")), .plain("sleeps too", .asleep, unread: true), .plain("halted", .stopped),
        ]
        let rig = Rig(sessions)
        rig.model.perform(.layOutAll)
        #expect(rig.model.visible == ["asks", "new", "works", "works too"])
        #expect(rig.model.slip?.words == "2 running sessions are not shown. There is no room to read them.")
        for pane in rig.model.panes.measure(rig.model.stage.size).panes {
            #expect(pane.frame.width >= Panes.least.width && pane.frame.height >= 300, "\(pane)")
        }
        rig.model.perform(.layOutAll)
        #expect(rig.model.visible == ["rests"])
    }

    @Test func sleepingSessionsAreNotLaidOut() {
        let rig = Rig([.plain("a"), .plain("b", .asleep), .plain("c", .asleep)])
        #expect(!rig.model.can(.layOutAll))
        rig.model.perform(.layOutAll)
        #expect(rig.model.visible == ["a"])
    }

    /// The panel is there whenever its button is on, at every width where the button is offered.
    @Test(arguments: [860.0, 920, 967, 968, 1280]) func thePlanFindsRoom(width: Double) {
        let rig = Rig([.plain("a")])
        rig.model.width = width
        #expect(rig.model.can(.details))
        rig.model.perform(.details)
        #expect(width - (rig.model.wide ? 280 : 94) >= 688)
    }

    @Test func closingCanBeUndoneForSixSeconds() {
        let rig = Rig([.plain("a"), .plain("b"), .plain("c")])
        rig.model.go(to: "b")
        rig.clear()
        rig.model.perform(.closeSession)
        #expect(rig.model.order == ["a", "c"])
        #expect(rig.model.front == "c")
        #expect(rig.model.slip?.words == "Closed b")
        rig.wait(5)
        #expect(!rig.sent.contains(.close(id: "b")))
        rig.model.undoSlip()
        #expect(rig.model.order == ["a", "b", "c"])
        #expect(rig.model.front == "b" && rig.model.visible == ["b"])
        rig.wait(20)
        #expect(!rig.sent.contains(.close(id: "b")))

        rig.model.perform(.closeSession)
        rig.model.perform(.reopen)
        #expect(rig.model.order == ["a", "b", "c"])
        #expect(rig.model.slip == nil)

        rig.model.perform(.closeSession)
        rig.wait(6)
        #expect(rig.sent.contains(.close(id: "b")))
        #expect(rig.model.slip == nil)
        rig.model.hear(.closed(id: "b"))
        rig.clear()
        rig.model.perform(.reopen)
        #expect(rig.sent == [.open(id: "b", folder: "/work/b", resume: true, copy: false, say: nil)])
        #expect(!rig.model.can(.reopen))
        rig.model.hear(.session(.plain("b", .asleep)))
        #expect(rig.model.front == "b")
    }

    @Test func closingTheLastOneOffersAnother() {
        let rig = Rig([.plain("a")])
        rig.model.perform(.closeSession)
        #expect(rig.model.page == .start)
        #expect(rig.model.visible == [])
        rig.model.undoSlip()
        #expect(rig.model.page == .sessions)
        #expect(rig.model.visible == ["a"])
        #expect(Rig().model.page == .start)
        #expect(Rig().sent == [.folders])
    }

    @Test func aNarrowWindowShowsOneSession() {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.model.perform(.splitRight)
        rig.model.width = 720
        #expect(rig.model.visible == ["b"])
        #expect(!rig.model.wide && !rig.model.can(.splitRight) && !rig.model.can(.details))
        rig.model.width = 1000
        #expect(rig.model.visible == ["a", "b"])
    }

    @Test func theWindowComesBackAsItWas() throws {
        let rig = Rig([.plain("a"), .plain("b"), .plain("c")])
        rig.model.perform(.splitRight)
        rig.model.perform(.larger)
        guard case .remember(let ui)? = rig.sent.last(where: { if case .remember = $0 { true } else { false } }) else { Issue.record("nothing kept"); return }
        let again = Rig([.plain("a"), .plain("b"), .plain("c")], ui: ui)
        #expect(again.model.visible == ["a", "b"])
        #expect(again.model.front == "b")
        #expect(again.model.step == 1)
        // A session that is gone gives its room back, and notes from another version are no trouble.
        #expect(Rig([.plain("a")], ui: ui).model.visible == ["a"])
        #expect(Rig([.plain("a")], ui: .object(["size": .number(17)])).model.visible == ["a"])
    }

    @Test func whatWasNotSentYetIsThereNextTime() throws {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.model.write("half a tho", in: rig.talk("a"))
        rig.model.write("half a thought", in: rig.talk("a"))
        rig.clear()
        func kept() -> [JSON] { rig.sent.compactMap { if case .remember(let ui) = $0 { ui } else { nil } } }
        rig.wait(3)
        #expect(kept().count == 1, "once, after a pause")
        let again = Rig([.plain("a"), .plain("b")], ui: try #require(kept().last))
        #expect(again.talk("a").draft == "half a thought")
        #expect(again.talk("b").draft.isEmpty)
        // Quitting does not wait for the pause.
        rig.model.write("half a thought more", in: rig.talk("a"))
        rig.model.settle()
        #expect(Rig([.plain("a")], ui: try #require(kept().last)).talk("a").draft == "half a thought more")
        // What was sent does not come back.
        rig.model.post(rig.talk("a"))
        #expect(Rig([.plain("a")], ui: try #require(kept().last)).talk("a").draft.isEmpty)
        // Notes from before there were drafts still give back the panes.
        #expect(throws: Never.self) { try JSON.object(["panes": .object(["pane": .string("a")]), "step": .number(1), "details": .bool(false)]).read(BoardModel.Kept.self) }
    }

    /// A divider is dragged in points, wherever its row or column starts.
    @Test func aDividerFollowsThePointer() throws {
        let rig = Rig([.plain("a"), .plain("b"), .plain("c")])
        rig.model.go(to: "a")
        rig.model.place("b", .right, of: "a")
        rig.model.place("c", .below, of: "b")
        let size = rig.model.stage.size
        func frame(_ id: SessionID) -> CGRect { rig.model.panes.measure(size).panes.first { $0.id == id }?.frame ?? .zero }
        func divider(_ across: Bool) throws -> Panes.Divider { try #require(rig.model.panes.measure(size).dividers.first { $0.across == across }) }
        rig.model.drag(try divider(true), to: 400)
        #expect(abs(frame("a").width - 400) < 1)
        rig.model.drag(try divider(false), to: 500)
        #expect(abs(frame("b").height - 500) < 1)
        // As far as it goes, what is left can still be read and written in.
        rig.model.drag(try divider(true), to: 5000)
        #expect(abs(frame("b").width - Panes.least.width) < 1)
        rig.model.drag(try divider(false), to: -5000)
        #expect(abs(frame("b").height - Panes.least.height) < 1)
    }

    @Test func dragging() {
        let rig = Rig([.plain("a"), .plain("b"), .plain("c")])
        for (at, id) in ["a", "b", "c"].enumerated() { rig.model.rowFrames[id] = CGRect(x: 18, y: 100 + 64 * at, width: 250, height: 62) }
        rig.model.carry("b", to: CGPoint(x: 1270, y: 400))
        #expect(rig.model.drag?.landing == .pane("a", .beside(.right)))
        rig.model.drop()
        #expect(rig.model.visible == ["a", "b"])
        rig.model.carry("b", to: CGPoint(x: 500, y: 400))
        #expect(rig.model.drag?.landing == .pane("a", .swap))
        rig.model.drop()
        #expect(rig.model.visible == ["b", "a"])
        rig.clear()
        rig.model.carry("c", to: CGPoint(x: 100, y: 101))
        #expect(rig.model.drag?.landing == .row(before: "a"))
        rig.model.drop()
        #expect(rig.sent == [.order(ids: ["c", "a", "b"])])
        rig.model.carry("c", to: CGPoint(x: 100, y: 101))
        #expect(rig.model.press(.escape, typing: true))
        // The pointer is still moving, and the button still down.
        rig.model.carry("c", to: CGPoint(x: 100, y: 101))
        #expect(rig.model.drag == nil)
        rig.model.drop()
        #expect(rig.sent.count == 1)
        rig.model.carry("c", to: CGPoint(x: 1270, y: 400))
        #expect(rig.model.drag != nil)
    }

    @Test func troubleIsToldWhereItBelongs() {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.model.hear(.trouble(id: "a", words: "It is working. Stop it first."))
        #expect(rig.talk("a").status(at: .now) == "It is working. Stop it first.")
        #expect(rig.model.slip == nil)
        rig.model.hear(.trouble(id: "b", words: "Claude would not start."))
        #expect(rig.model.slip?.words == "b: Claude would not start.")
        rig.wait(60)
        #expect(rig.model.slip != nil)
    }

    @Test func aBusyFolderGetsACopyOnlyWhenOneCanBeMade() {
        let rig = Rig([.plain("a")])
        let folder = { Folder(path: "/w/\($0)", name: $0, used: 0, open: $1, git: $2, earlier: []) } as (String, Bool, Bool) -> Folder
        rig.model.perform(.newSession)
        rig.model.hear(.folders([folder("x", true, true), folder("y", true, false)]))
        #expect(rig.model.start.note == "Ready in a copy of x")
        #expect(rig.model.start.chosen?.copies == true)
        rig.model.start.pick(folder("y", true, false))
        #expect(rig.model.start.chosen?.copies == false)
        rig.model.start.typePath()
        #expect(rig.model.start.note == "Which folder?")
        rig.model.start.path = "~/Projects/new-one/"
        #expect(rig.model.start.chosen?.name == "new-one")
        #expect(rig.model.start.chosen?.path == NSHomeDirectory() + "/Projects/new-one")
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.model.page == .start)
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.model.page == .sessions)
    }
}

/// Everyone at once, and one to four.
@MainActor
struct GridTests {
    private func small(_ rig: Rig) -> [SessionID] { rig.model.visible.filter(rig.model.isGlance) }
    private func many(_ count: Int, _ state: Session.State = .ready) -> [Session] { (0..<count).map { .plain("s\($0)", state) } }

    @Test func everyoneIsThereInTheSidebarsOrderAndOnceMoreGoesBack() {
        let rig = Rig([.plain("a"), .plain("b", .asleep), .plain("c", ask: .run("r")), .plain("d", .working)])
        rig.model.place("c", .right, of: "a")
        #expect(!rig.model.showsAll)
        rig.model.perform(.grid)
        #expect(rig.model.visible == ["a", "b", "c", "d"] && rig.model.front == "c" && rig.model.showsAll)
        #expect(rig.model.slip == nil)
        rig.model.perform(.grid)
        #expect(rig.model.visible == ["a", "c"] && rig.model.front == "c" && !rig.model.showsAll)
    }

    @Test func goingBackMayBringTheFrontOneBackToo() {
        let rig = Rig([.plain("a"), .plain("b"), .plain("c")])
        rig.model.place("b", .right, of: "a")
        rig.model.perform(.grid)
        rig.model.go(to: "c")
        rig.model.perform(.grid)
        #expect(rig.model.visible == ["a", "b"] && rig.model.front == "b")
    }

    /// Going from one to the other switches, and back is still where someone was before the first of them.
    @Test func theRunningAndEveryoneTakeTurns() {
        let rig = Rig([.plain("a"), .plain("b", .asleep), .plain("c")])
        rig.model.perform(.layOutAll)
        rig.model.perform(.grid)
        #expect(rig.model.visible == ["a", "b", "c"] && rig.model.showsAll)
        rig.model.perform(.layOutAll)
        #expect(rig.model.visible == ["a", "c"] && !rig.model.showsAll)
        rig.model.perform(.layOutAll)
        #expect(rig.model.visible == ["a"])
        rig.model.perform(.layOutAll)
        rig.model.perform(.grid)
        rig.model.perform(.grid)
        #expect(rig.model.visible == ["a"])
    }

    @Test func itOpensFromTheOtherPagesAndWhileOnePaneIsLarge() {
        let rig = Rig(many(3))
        for page in [BoardAction.catchUp, .newSession, .enlargePane] {
            rig.model.perform(.grid)
            #expect(rig.model.showsAll)
            rig.model.perform(page)
            #expect(!rig.model.showsAll, "\(page)")
            // It is not on show, so this is the way to it and not back.
            rig.model.perform(.grid)
            #expect(rig.model.showsAll && rig.model.visible.count == 3, "\(page)")
            rig.model.perform(.grid)
            #expect(rig.model.visible == ["s0"], "\(page)")
        }
    }

    @Test func itNeedsTwoSessionsAndRoom() {
        #expect(!Rig([.plain("a")]).model.can(.grid) && !Rig().model.can(.grid))
        let rig = Rig(many(2, .asleep))
        #expect(rig.model.can(.grid) && !rig.model.can(.layOutAll))
        rig.model.width = 720
        #expect(!rig.model.can(.grid))
        rig.model.width = 1280
        rig.model.perform(.grid)
        // Nobody is awake, so there is nothing to change over to.
        #expect(!rig.model.can(.layOutAll))
        rig.model.perform(.closeSession)
        #expect(!rig.model.can(.grid), "one is no grid")
    }

    @Test func thoseAsleepLongestAreLeftOutWhenThereIsNoRoom() {
        var sessions = many(23)
        for (at, touched) in [(0, 1.0), (4, 40), (9, 20), (11, 10), (15, 30)] { (sessions[at].state, sessions[at].touched) = (.asleep, touched) }
        let rig = Rig(sessions)
        rig.model.perform(.grid)
        // The first is in front, asleep or not.
        #expect(rig.model.visible == sessions.map(\.id).filter { !["s9", "s11", "s15"].contains($0) })
        #expect(rig.model.slip?.words == "3 sessions are not shown. There is no room for more.")
        let less = Rig(Array(sessions.prefix(21)))
        less.model.perform(.grid)
        #expect(less.model.visible.count == 20 && !less.model.shows("s11"))
        #expect(less.model.slip?.words == "1 session is not shown. There is no room for more.")
        let none = Rig(many(20))
        none.model.perform(.grid)
        #expect(none.model.visible.count == 20 && none.model.slip == nil)
    }

    /// What is only glanced at stays unread, until its pane can be read in.
    @Test func aGlanceIsNotReading() {
        var sessions = many(12)
        (sessions[3].unread, sessions[3].seen) = (true, 1)
        let rig = Rig(sessions)
        for one in sessions { rig.model.hear(.items(id: one.id, from: 0, items: says(4))) }
        rig.clear()
        rig.model.perform(.grid)
        #expect(small(rig).count == 12)
        #expect(!rig.sent.contains(.seen(id: "s3")) && !rig.model.reading.contains("s3"))
        #expect(rig.talk("s3").pleased && rig.talk("s3").mark == nil)
        // It finishes in front of someone who can only glance at it.
        rig.change("s5") { ($0.state, $0.unread, $0.gist) = (.ready, true, "Found it.") }
        #expect(rig.news.map(\.id) == ["s5"])
        #expect(!rig.sent.contains(.seen(id: "s5")))

        rig.model.go(to: "s3")
        #expect(!rig.sent.contains(.seen(id: "s3")))
        rig.model.perform(.enlargePane)
        #expect(rig.sent.filter { $0 == .seen(id: "s3") }.count == 1)
        #expect(rig.talk("s3").mark == 1 && rig.talk("s3").place == .item(1, below: 96))
        rig.model.perform(.enlargePane)
        #expect(small(rig).count == 12 && rig.talk("s3").mark == nil)
        #expect(!rig.sent.contains(.seen(id: "s5")))
    }

    @Test func aPaneThatGrowsIsRead() {
        let rig = Rig(many(9).map { var one = $0; one.unread = true; return one })
        for at in 0..<9 { rig.model.hear(.items(id: "s\(at)", from: 0, items: says(2))) }
        rig.model.perform(.grid)
        rig.clear()
        #expect(small(rig).count == 9)
        rig.model.stage.size.height = 1200
        #expect(small(rig).isEmpty)
        #expect(rig.sent.count { if case .seen = $0 { true } else { false } } == 8, "the one in front was read before")
        rig.model.stage.size.height = 820
        rig.clear()
        rig.model.evenOut(.init(path: [], index: 0, across: false, line: .zero, start: 0, length: 820))
        #expect(small(rig).count == 9)
    }

    @Test func aSmallPaneIsEnlargedAndTheGridComesBack() {
        let rig = Rig(many(9))
        rig.model.perform(.grid)
        rig.model.enlarge("s4")
        #expect(rig.model.visible == ["s4"] && rig.model.front == "s4" && !rig.model.isGlance("s4"))
        rig.model.perform(.enlargePane)
        #expect(rig.model.visible.count == 9 && rig.model.showsAll && rig.model.front == "s4")
    }

    @Test func whatNeedsRoomEnlargesFirst() {
        for (name, act) in [
            ("files", { $0.attach(["/w/a.png"], to: "s4") }),
            ("talking", { $0.go(to: "s4"); $0.perform(.talk) }),
        ] as [(String, (BoardModel) -> Void)] {
            let rig = Rig(many(9))
            rig.model.perform(.grid)
            act(rig.model)
            #expect(rig.model.visible == ["s4"], "\(name)")
        }
        // Back in the grid nobody can see who is heard, so the words go in the box.
        let rig = Rig(many(9))
        rig.model.perform(.grid)
        rig.model.perform(.talk)
        rig.model.hear(.words(settled: "play a", guess: "chime"))
        rig.model.perform(.enlargePane)
        #expect(rig.model.voice?.stage == .finishing)
        rig.model.hear(.done("play a chime"))
        #expect(rig.talk("s0").draft == "play a chime" && rig.said.allSatisfy { if case .say = $0 { false } else { true } })
    }

    /// One key may not allow what is not all there to read.
    @Test func aQuestionThatIsCutOffIsOpenedAndNotAnswered() {
        for (ask, key) in [(Ask.run("r"), Press.commandEnter), (.pick("r", Question("Which?", ["One", "Two"])), .digit(1)), (.pick("r", Question("Which?", ["One", "Two"])), .commandEnter)] {
            let rig = Rig(many(8) + [.plain("x", ask: ask)])
            rig.model.perform(.grid)
            rig.model.go(to: "x")
            rig.clear()
            #expect(rig.model.press(key, typing: false))
            #expect(rig.said == [] && rig.model.visible == ["x"])
            #expect(rig.model.press(key == .commandEnter && !ask.isYesNo ? .digit(1) : key, typing: false))
            #expect(rig.said.count == 1)
        }
        let rig = Rig(many(8) + [.plain("x", ask: .run("r"))])
        rig.model.perform(.grid)
        rig.model.go(to: "x")
        rig.talk("x").whole = "r"
        rig.clear()
        #expect(rig.model.press(.commandEnter, typing: false))
        #expect(rig.said == [.answer(id: "x", ask: "r", reply: .allow)] && rig.model.showsAll)
        // The next one has not been seen whole.
        rig.change("x") { ($0.ask, $0.state) = (.run("r2"), .asking) }
        #expect(rig.model.press(.commandEnter, typing: false))
        #expect(rig.said.count == 1 && rig.model.visible == ["x"])
    }

    /// Nor may Escape refuse it, or stop someone whose pane has no room for the button that says so.
    @Test func escapeOnlyDoesWhatASmallPaneShows() {
        for ask in [Ask.run("r"), .plan(id: "r", text: "1. Look")] {
            let rig = Rig(many(19) + [.plain("x", ask: ask)])
            rig.model.perform(.grid)
            rig.model.go(to: "x")
            rig.clear()
            #expect(rig.model.press(.escape, typing: false))
            #expect(rig.said == [] && rig.model.visible == ["x"])
            #expect(rig.model.press(.escape, typing: false))
            #expect(rig.said == [.answer(id: "x", ask: "r", reply: .deny(words: nil))])
        }
        let whole = Rig(many(19) + [.plain("x", ask: .run("r"))])
        whole.model.perform(.grid)
        whole.model.go(to: "x")
        whole.talk("x").whole = "r"
        whole.clear()
        #expect(whole.model.press(.escape, typing: false))
        #expect(whole.said == [.answer(id: "x", ask: "r", reply: .deny(words: nil))] && whole.model.showsAll)
        for (count, stops) in [(20, false), (9, true)] {
            let rig = Rig(many(count, .working))
            rig.model.perform(.grid)
            rig.clear()
            #expect(rig.model.press(.escape, typing: true) == stops)
            #expect(rig.said == (stops ? [.stop(id: "s0")] : []) && rig.model.showsAll)
        }
    }

    /// Everyone is laid out for the window as it is, also when it changes.
    @Test func theGridFollowsTheWindow() {
        let rig = Rig(many(25))
        func resize(_ width: Double, _ height: Double) {
            rig.model.width = width
            rig.model.stage = CGRect(x: 280, y: 0, width: width - 280, height: height)
        }
        func least() -> CGSize {
            let panes = rig.model.panes.measure(rig.model.stage.size).panes
            return CGSize(width: panes.map(\.frame.width).min() ?? 0, height: panes.map(\.frame.height).min() ?? 0)
        }
        func fits() -> Bool { least().width >= Panes.glance.width && least().height >= Panes.glance.height }
        rig.model.go(to: "s24")
        rig.model.perform(.grid)
        #expect(rig.model.visible.count == 20 && fits())
        resize(1920, 1080)
        #expect(rig.model.visible.count == 25 && fits(), "there is room for everyone now")
        resize(1000, 640)
        #expect(rig.model.visible.count == 12 && rig.model.visible.contains("s24") && fits(), "\(least())")
        #expect(rig.model.slip?.words == "13 sessions are not shown. There is no room for more.")
        // Too narrow for several, and back.
        resize(800, 640)
        resize(1920, 1080)
        #expect(rig.model.visible.count == 25 && fits() && rig.model.front == "s24")
        rig.model.perform(.grid)
        #expect(rig.model.visible == ["s24"])
    }

    @Test func aGridMovedByHandStaysWhileItFits() throws {
        let rig = Rig(many(9))
        rig.model.perform(.grid)
        rig.model.closePane("s8")
        let line = try #require(rig.model.panes.measure(rig.model.stage.size).dividers.first { $0.path.isEmpty })
        rig.model.drag(line, to: 300)
        rig.model.dropDivider()
        let moved = rig.model.panes
        rig.model.stage.size.height = 900
        #expect(rig.model.panes == moved)
        rig.model.stage.size.height = 480
        #expect(rig.model.panes != moved && rig.model.visible == many(8).map(\.id), "what was taken out stays out")
        #expect(rig.model.panes.measure(rig.model.stage.size).panes.allSatisfy { $0.frame.height >= 150 })
    }

    /// Back in, not in someone's place.
    @Test func whoeverWasTakenOutJoinsAgain() throws {
        let rig = Rig(many(9))
        rig.model.perform(.grid)
        rig.model.closePane("s2")
        rig.model.go(to: "s5")
        rig.model.go(to: "s2")
        #expect(rig.model.visible == many(9).map(\.id) && rig.model.front == "s2")
        rig.model.close("s7")
        let line = try #require(rig.model.panes.measure(rig.model.stage.size).dividers.first { $0.path.isEmpty })
        rig.model.drag(line, to: 300)
        rig.model.dropDivider()
        rig.model.undoSlip()
        #expect(rig.model.visible == many(9).map(\.id))
        // With no room for one more, it takes the place of the one in front.
        let full = Rig(many(21))
        full.model.perform(.grid)
        let out = try #require(full.model.order.first { !full.model.visible.contains($0) })
        full.model.go(to: out)
        #expect(full.model.visible.count == 20 && full.model.visible.contains(out) && !full.model.visible.contains("s0"))
    }

    @Test func noPaneIsCutIntoSlivers() {
        let rig = Rig(many(25))
        rig.model.perform(.grid)
        #expect(!rig.model.can(.splitRight) && !rig.model.can(.splitBelow))
        rig.model.openBeside("s24")
        #expect(rig.model.visible.count == 20 && rig.model.visible.first == "s24")
        #expect(rig.model.panes.measure(rig.model.stage.size).panes.allSatisfy { $0.frame.width >= 240 })
        let few = Rig(many(9))
        for _ in 0..<3 { few.model.perform(.splitRight) }
        #expect(few.model.visible.count == 3)
        #expect(!few.model.can(.splitRight) && few.model.can(.splitBelow))
    }

    @Test func theGridCanBeRearrangedAndStillGoesBack() throws {
        let rig = Rig(many(9))
        rig.model.go(to: "s2")
        rig.model.perform(.grid)
        rig.model.go(to: "s0")
        rig.model.perform(.paneRight)
        #expect(rig.model.front == "s1")
        rig.model.perform(.paneDown)
        #expect(rig.model.front == "s4")
        // Dropped on the middle of the first.
        rig.model.carry("s4", to: CGPoint(x: 280 + 160, y: 130))
        #expect(rig.model.drag?.landing == .pane("s0", .swap))
        rig.model.drop()
        #expect(rig.model.visible.first == "s4" && rig.model.visible.count == 9 && rig.model.showsAll)
        rig.model.perform(.closePane)
        #expect(rig.model.visible.count == 8 && rig.model.showsAll)
        let line = try #require(rig.model.panes.measure(rig.model.stage.size).dividers.first { $0.path.isEmpty })
        rig.model.drag(line, to: 400)
        rig.model.dropDivider()
        #expect(rig.model.reading.count == 2, "the first row can be read now")
        rig.model.close("s7")
        #expect(rig.model.visible.count == 7 && rig.model.showsAll)
        rig.model.undoSlip()
        #expect(rig.model.visible.count == 8)
        rig.model.perform(.grid)
        #expect(rig.model.visible == ["s2"])
    }

    /// Half of a small pane would say nothing at all.
    @Test func aSmallPaneIsNotSplit() {
        let rig = Rig(many(20))
        rig.model.perform(.grid)
        rig.model.carry("s9", to: CGPoint(x: 282, y: 60))
        #expect(rig.model.drag?.landing == .pane("s0", .swap))
    }

    @Test func aNewSessionJoinsTheGrid() throws {
        let rig = Rig(many(4))
        rig.model.perform(.grid)
        rig.model.closePane("s2")
        rig.model.hear(.session(.plain("other")))
        #expect(rig.model.visible == ["other", "s0", "s1", "s3"], "what was taken out stays out")
        rig.model.startNew(beside: (.right, "s1"))
        rig.model.hear(.folders([Folder(path: "/w/new", name: "new", used: 1, open: false, git: true, earlier: [])]))
        rig.clear()
        rig.model.begin()
        guard case .open(let id, _, _, _, _, _)? = rig.sent.first else { Issue.record("nothing opened"); return }
        rig.model.hear(.session(.plain(id, .starting)))
        #expect(rig.model.visible == [id, "other", "s0", "s1", "s3"] && rig.model.front == id)
        rig.model.perform(.grid)
        #expect(rig.model.visible == ["s0"])
        // With the grid off nothing moves for it.
        rig.model.hear(.session(.plain("later")))
        #expect(rig.model.visible == ["s0"])
    }

    /// The one that was there before is closed, so the way back leads to the next in line.
    @Test func closingTheOneFromBeforeLeavesTheGridOn() {
        let rig = Rig(many(9))
        rig.model.perform(.grid)
        rig.model.close("s0")
        #expect(rig.model.showsAll && rig.model.visible.count == 8)
        rig.model.undoSlip()
        rig.model.perform(.grid)
        #expect(rig.model.visible == ["s0"])
        rig.model.perform(.grid)
        rig.model.close("s0")
        rig.model.perform(.grid)
        #expect(rig.model.visible == ["s1"])
    }

    @Test func nextTimeTheWindowIsAsItWasBeforeTheGrid() throws {
        let rig = Rig(many(9))
        rig.model.perform(.splitRight)
        rig.model.perform(.grid)
        rig.model.perform(.larger)
        #expect(Rig(many(9), ui: try #require(rig.kept)).model.visible == ["s0", "s1"])
    }

    @Test func aFewAtOnceStartWithTheOneInFront() {
        let sessions: [Session] = [
            .plain("rests"), .plain("works", .working), .plain("sleeps", .asleep), .plain("new", unread: true), .plain("asks", ask: .run("r")), .plain("front"),
        ]
        func rig() -> Rig {
            let rig = Rig(sessions)
            rig.model.go(to: "front")
            return rig
        }
        let four = rig()
        four.model.perform(.four)
        #expect(four.model.visible == ["front", "asks", "new", "works"] && four.model.front == "front")
        four.model.go(to: "new")
        four.model.perform(.three)
        #expect(four.model.visible == ["new", "front", "asks"])
        four.model.perform(.three)
        #expect(four.model.visible == ["new", "front", "asks"], "not a toggle")
        four.model.perform(.two)
        #expect(four.model.visible == ["new", "front"])
        four.model.perform(.one)
        #expect(four.model.visible == ["new"] && !four.model.can(.one))

        let grid = rig()
        grid.model.perform(.grid)
        grid.model.perform(.enlargePane)
        grid.model.perform(.two)
        #expect(grid.model.visible == ["front", "rests"] && !grid.model.showsAll)
        // The grid from here is new, so back is here.
        grid.model.perform(.grid)
        grid.model.perform(.grid)
        #expect(grid.model.visible == ["front", "rests"])
        grid.model.perform(.catchUp)
        #expect(grid.model.can(.one))
        grid.model.perform(.one)
        #expect(grid.model.page == .sessions && grid.model.visible == ["front"])
    }

    @Test func aFewAtOnceNeedSessionsAndRoom() {
        let few: [BoardAction] = [.one, .two, .three, .four]
        #expect(few.map(Rig([.plain("a")]).model.can) == [false, false, false, false])
        #expect(few.map(Rig(many(3)).model.can) == [false, true, true, false])
        let rig = Rig(many(4))
        #expect(few.map(rig.model.can) == [false, true, true, true])
        rig.model.stage.size.height = 370
        #expect(few.map(rig.model.can) == [false, true, false, false])
        rig.model.stage.size.height = 820
        rig.model.width = 879
        #expect(few.map(rig.model.can) == [false, false, false, false])
        rig.model.width = 880
        #expect(few.map(rig.model.can) == [false, true, true, true])
    }
}

struct WordsTests {
    @Test func timesReadLikeAPersonWouldSayThem() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 10, minute: 5)))
        #expect((now - 60).words(at: now) == (now - 60).formatted(date: .omitted, time: .shortened))
        #expect((now - 86_400).words(at: now) == "Yesterday")
        #expect((now - 3 * 86_400).words(at: now) == (now - 3 * 86_400).formatted(.dateTime.weekday(.wide)))
        #expect((now - 8 * 86_400).words(at: now, today: false) == "Last week")
        #expect((now - 30).soFar(at: now) == nil)
        #expect((now - 130).soFar(at: now) == "2 min so far")
        #expect((now - 3_900).soFar(at: now) == "1 h 5 min so far")
        #expect(Date(engine: 0).soFar(at: now) == nil)
        #expect(tally(8, 8) == "+8 −8" && tally(3, 0) == "+3" && tally(0, 0) == "")
    }
}
