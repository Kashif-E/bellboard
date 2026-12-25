import Foundation
import Testing
@testable import Board

/// Going on with an earlier conversation, as `claude --resume` and `claude --continue` do.
@MainActor
struct ResumeTests {
    private static let folders = [
        Folder(path: "/work/tide", name: "tide", used: 50, open: false, git: true, earlier: [
            .init(id: "4a0338c7-tide", title: "Round the times", said: "nobody needs seconds", used: 50),
            .init(id: "t2", title: "Add Falmouth", used: 20),
        ]),
        Folder(path: "/work/garden", name: "garden", used: 90, open: false, git: true, earlier: [
            .init(id: "g1", title: "Blue iris", used: 90, elsewhere: "Terminal"),
            .init(id: "g2", title: "What to plant in März", used: 40),
        ]),
    ]

    private func rig(_ sessions: [Session] = [.plain("a")]) -> Rig {
        let rig = Rig(sessions)
        rig.clear()
        return rig
    }

    /// With the page open and the conversations there.
    private func resuming() -> Rig {
        let rig = rig()
        rig.model.perform(.resume)
        rig.model.hear(.folders(Self.folders))
        return rig
    }

    private func woken(_ rig: Rig) -> [SessionID] { rig.sent.compactMap { if case .open(let id, _, true, false, nil, _) = $0 { id } else { nil } } }

    @Test func everyFolderIsOnOneListTheNewestFirst() {
        let rig = rig()
        rig.model.perform(.resume)
        #expect(rig.said == [.folders])
        #expect(rig.model.page == .resume)
        rig.model.hear(.folders(Self.folders))
        #expect(rig.model.resumable.map(\.id) == ["g1", "4a0338c7-tide", "g2", "t2"])
        #expect(rig.model.resumable.first?.stands == .elsewhere(app: "Terminal"))
    }

    @Test(arguments: [
        ("falmouth", ["t2"]), ("SECONDS", ["4a0338c7-tide"]), ("tide times", ["4a0338c7-tide"]), ("garden", ["g1", "g2"]), ("marz", ["g2"]),
        ("4a0338c7", ["4a0338c7-tide"]), ("work/ti", ["4a0338c7-tide", "t2"]), ("tide iris", []), ("  ", ["g1", "4a0338c7-tide", "g2", "t2"]),
    ]) func itIsFoundByAnythingAboutIt(_ words: String, _ found: [String]) {
        let rig = resuming()
        rig.model.resume.query = words
        #expect(rig.model.resumable.map(\.id) == found)
    }

    /// The name of the home folder is in every path, so it tells nothing apart.
    @Test func theHomeFolderItselfIsNotFound() {
        let rig = rig()
        rig.model.hear(.folders([Folder(path: NSHomeDirectory() + "/Projects/shop", name: "shop", used: 1, open: false, git: true, earlier: [.init(id: "s", title: "Totals", used: 1)])]))
        rig.model.resume.query = NSHomeDirectory().fileName
        #expect(rig.model.resumable.isEmpty)
        rig.model.resume.query = "projects"
        #expect(rig.model.resumable.map(\.id) == ["s"])
    }

    @Test func arrowsMoveAndReturnGoesOn() {
        let rig = resuming()
        // The newest is open in Terminal, so the one after it is meant until someone moves.
        #expect(rig.model.resume.current(in: rig.model.resumable)?.id == "4a0338c7-tide")
        for _ in 0..<3 { #expect(rig.model.press(.up, typing: true)) }
        #expect(rig.model.resume.current(in: rig.model.resumable)?.id == "g1")
        #expect(rig.model.press(.down, typing: true))
        #expect(rig.model.press(.enter, typing: true))
        #expect(rig.sent.last == .open(id: "4a0338c7-tide", folder: "/work/tide", resume: true, copy: false, say: nil))
        #expect(rig.model.page == .resume)
        rig.model.hear(.session(.plain("4a0338c7-tide", .asleep)))
        #expect(rig.model.page == .sessions)
        #expect(rig.model.front == "4a0338c7-tide")
        // Its keys mean nothing there.
        #expect(!rig.model.press(.down, typing: true))
        #expect(!rig.model.press(.enter, typing: true))
    }

    @Test func theChosenOneStaysChosenWhenTheListGrows() {
        let rig = resuming()
        _ = rig.model.press(.up, typing: true)
        _ = rig.model.press(.down, typing: true)
        var more = Self.folders
        more[0].earlier.insert(.init(id: "new", title: "Newest", used: 99), at: 0)
        rig.model.hear(.folders(more))
        #expect(rig.model.resumable.first?.id == "new")
        #expect(rig.model.resume.current(in: rig.model.resumable)?.id == "4a0338c7-tide")
        // Other words, another list: back to its first.
        rig.model.resume.query = "times newest"
        rig.model.resume.query = "newest"
        rig.model.resume.query = ""
        #expect(rig.model.resume.current(in: rig.model.resumable)?.id == "new")
    }

    @Test func oneOnTheBoardIsGoneToAndOnlyListedWhenLookedFor() {
        let rig = rig([.plain("a"), .plain("t2")])
        rig.model.perform(.resume)
        rig.model.hear(.folders(Self.folders))
        #expect(!rig.model.resumable.contains { $0.id == "t2" })
        rig.model.resume.query = "t2"
        #expect(rig.model.resumable.map(\.stands) == [.here])
        #expect(rig.model.press(.enter, typing: true))
        #expect(rig.model.page == .sessions)
        #expect(rig.model.front == "t2")
        #expect(woken(rig).isEmpty)
    }

    @Test func aRefusalLeavesThePageOpen() {
        let rig = resuming()
        _ = rig.model.press(.up, typing: true)
        _ = rig.model.press(.enter, typing: true)
        #expect(woken(rig) == ["g1"])
        rig.model.hear(.trouble(id: nil, words: "This conversation is open in Terminal. Close it there first, then open it here."))
        #expect(rig.model.page == .resume)
        #expect(rig.model.slip?.words.contains("Terminal") == true)
    }

    @Test func escapeClearsTheWordsAndThenGoesBack() {
        let rig = resuming()
        rig.model.resume.query = "tide"
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.model.resume.query.isEmpty && rig.model.page == .resume)
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.model.page == .sessions)
        rig.model.perform(.newSession)
        rig.model.start.task = "A first task"
        rig.model.perform(.resume)
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.model.page == .start)
        #expect(rig.model.start.task == "A first task")
    }

    @Test func withNothingOnTheBoardEscapeGoesToANewSession() {
        let rig = rig([])
        rig.model.perform(.resume)
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.model.page == .start)
    }

    @Test func continueTakesTheLatestThatIsFree() {
        let rig = rig()
        rig.model.perform(.carryOn)
        rig.model.perform(.carryOn)
        #expect(rig.said == [.folders])
        // What was known before may be old.
        rig.model.hear(.folders([Self.folders[1]], fresh: false))
        #expect(woken(rig).isEmpty)
        rig.model.hear(.folders(Self.folders))
        #expect(woken(rig) == ["4a0338c7-tide"])
        rig.model.perform(.carryOn)
        #expect(rig.said.count == 2)
        rig.model.hear(.session(.plain("4a0338c7-tide", .asleep)))
        #expect(rig.model.front == "4a0338c7-tide")
        rig.model.perform(.carryOn)
        rig.model.hear(.folders(Self.folders))
        #expect(woken(rig) == ["4a0338c7-tide", "g2"])
        // Lists that come later, for other reasons, open nothing.
        rig.model.hear(.folders(Self.folders))
        #expect(woken(rig).count == 2)
    }

    @Test func continueOnTheNewSessionPageStaysInItsFolder() {
        let rig = rig()
        rig.model.perform(.newSession)
        rig.model.hear(.folders(Self.folders))
        rig.model.start.pick(Self.folders[1])
        rig.model.perform(.carryOn)
        rig.model.hear(.folders(Self.folders))
        #expect(woken(rig) == ["g2"])
    }

    /// Six seconds long it is neither on the board nor among the earlier ones.
    @Test func oneClosedAMomentAgoIsBroughtBack() {
        let closing = { (sessions: [Session]) -> Rig in
            // Used after all of the others.
            let rig = Rig(sessions.map { one in
                var one = one
                one.touched = 95
                return one
            })
            rig.model.perform(.closeSession)
            rig.clear()
            return rig
        }
        var rig = closing([.plain("a"), .plain("b")])
        rig.model.perform(.carryOn)
        rig.model.hear(.folders(Self.folders))
        #expect(rig.model.order == ["a", "b"] && rig.model.front == "a" && rig.model.slip == nil)
        #expect(woken(rig).isEmpty)
        // Also when it was the only one, and the page it left is still open.
        rig = closing([.plain("a")])
        rig.model.perform(.resume)
        rig.model.hear(.folders(Self.folders))
        #expect(rig.model.resumable.first?.id == "a" && rig.model.resumable.first?.stands == .asleep)
        #expect(rig.model.press(.enter, typing: true))
        #expect(rig.model.page == .sessions && rig.model.front == "a")
        rig.wait(20)
        #expect(!rig.sent.contains(.close(id: "a")))
    }

    @Test func whatIsLitUpStaysLitUnderSomeonesEyes() {
        let rig = resuming()
        var more = Self.folders
        more[0].earlier.insert(.init(id: "new", title: "Newest", used: 99), at: 0)
        rig.model.hear(.folders(more))
        #expect(rig.model.resume.current(in: rig.model.resumable)?.id == "4a0338c7-tide")
    }

    @Test func oneOnTheBoardIsFoundByItsFirstWords() {
        let rig = rig()
        rig.model.hear(.items(id: "a", from: 0, items: [.you(text: "nobody needs seconds\nreally", files: []), .say(text: "Done.", live: false)]))
        rig.model.perform(.resume)
        rig.model.resume.query = "seconds"
        #expect(rig.model.resumable.map(\.id) == ["a"])
        #expect(rig.model.resumable.first?.title == "nobody needs seconds")
    }

    @Test func theSidebarForgetsWhatWasPassedOn() {
        let rig = resuming()
        rig.model.find()
        rig.model.query = "falmouth"
        rig.model.openResume(rig.model.query)
        #expect(rig.model.resume.query == "falmouth")
        #expect(rig.model.query.isEmpty && !rig.model.finding)
    }

    @Test func leavingTheSidebarSearchGivesThePageItsKeyboard() {
        let rig = resuming()
        rig.model.find()
        let before = rig.model.resume.wantsKeys
        #expect(!rig.model.press(.down, typing: true))
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.model.page == .resume && rig.model.resume.wantsKeys == before + 1)
    }

    @Test func closingTheLastSessionLeavesTheSearchAlone() {
        let rig = resuming()
        rig.model.resume.query = "tide"
        rig.model.close("a")
        #expect(rig.model.order.isEmpty)
        #expect(rig.model.page == .resume && rig.model.resume.query == "tide")
        rig.model.resume.query = ""
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.model.page == .start)
    }

    @Test func aFolderPickedFromFurtherDownStaysInSight() {
        let rig = rig()
        let many = (0..<9).map { Folder(path: "/work/f\($0)", name: "f\($0)", used: Double(100 - $0), open: false, git: true, earlier: []) }
        rig.model.perform(.newSession)
        rig.model.hear(.folders(many))
        rig.model.start.pick(many[7])
        rig.model.perform(.resume)
        rig.model.hear(.folders(many))
        #expect(rig.model.press(.escape, typing: true))
        #expect(rig.model.start.offered.first?.name == "f7" && rig.model.start.offered.count == 5)
    }

    @Test func goingSomewhereElseCallsContinueOff() {
        for away in [BoardAction.catchUp, .newSession, .resume] {
            let rig = rig()
            rig.model.perform(.carryOn)
            rig.model.perform(away)
            rig.model.hear(.folders(Self.folders))
            #expect(woken(rig).isEmpty, "\(away)")
        }
        let rig = rig()
        rig.model.perform(.newSession)
        rig.model.hear(.folders(Self.folders))
        rig.model.perform(.carryOn)
        rig.model.begin()
        rig.model.hear(.folders(Self.folders))
        #expect(woken(rig).isEmpty)
    }

    @Test func continueInAFolderSaysWhyOrGoesThere() {
        var folders = Self.folders
        folders[1].earlier.removeLast()
        let rig = rig([.plain("a")])
        rig.model.perform(.newSession)
        rig.model.hear(.folders(folders))
        rig.model.start.pick(folders[1])
        rig.model.perform(.carryOn)
        rig.model.hear(.folders(folders))
        #expect(rig.model.slip?.words == "The conversation in garden is open in Terminal. Close it there first.")
        // The only one there is on the board.
        let place = rig.model.talks["a"]?.session.folder ?? ""
        folders.append(Folder(path: place, name: "a", used: 1, open: true, git: true, earlier: []))
        rig.model.hear(.folders(folders))
        rig.model.start.pick(folders[2])
        rig.model.perform(.carryOn)
        rig.model.hear(.folders(folders))
        #expect(rig.model.page == .sessions && rig.model.front == "a")
        // Half a path is no folder yet.
        rig.model.perform(.newSession)
        rig.model.start.typePath()
        rig.model.start.path = "tide"
        rig.clear()
        rig.model.perform(.carryOn)
        #expect(rig.sent.isEmpty)
    }

    @Test func continueSaysWhenThereIsNothing() {
        let rig = rig()
        rig.model.perform(.carryOn)
        rig.model.hear(.folders([]))
        #expect(rig.model.slip?.words == "There is no earlier conversation to continue.")
        rig.model.perform(.newSession)
        rig.model.start.typePath()
        rig.model.start.path = "/work/brand-new"
        rig.model.perform(.carryOn)
        rig.model.hear(.folders(Self.folders))
        #expect(woken(rig).isEmpty)
        #expect(rig.model.slip?.words == "There is no earlier conversation in brand-new to continue.")
    }

    @Test(arguments: [("/resume", ""), ("/resume tide times", "tide times"), (" /continue ", "")]) func writtenInAMessageBoxItOpensThePage(_ words: String, _ query: String) throws {
        let rig = rig()
        let talk = try #require(rig.model.talks["a"])
        rig.model.write(words, in: talk)
        rig.model.post(talk)
        #expect(rig.model.page == .resume)
        #expect(rig.model.resume.query == query)
        #expect(talk.draft.isEmpty)
        #expect(!rig.sent.contains { if case .say = $0 { true } else { false } })
        let start = self.rig()
        start.model.perform(.newSession)
        start.model.hear(.folders(Self.folders))
        start.model.start.task = words
        start.model.begin()
        #expect(start.model.page == .resume && start.model.resume.query == query)
    }

    @Test func aSlashWakesNobody() throws {
        let rig = rig([.plain("a", .asleep)])
        let talk = try #require(rig.model.talks["a"])
        rig.model.write("/", in: talk)
        #expect(rig.said.isEmpty)
        rig.model.write("", in: talk)
        rig.model.write("H", in: talk)
        #expect(rig.said == [.warm(id: "a")])
    }

    @Test func otherWordsAreStillAMessage() throws {
        let rig = rig()
        let talk = try #require(rig.model.talks["a"])
        for words in ["/resumes", "resume the work", "/compact", "Use /resume here"] {
            rig.model.write(words, in: talk)
            rig.model.post(talk)
            #expect(rig.sent.last { if case .say = $0 { true } else { false } } == .say(id: "a", text: words, files: []))
        }
        #expect(rig.model.page == .sessions)
    }

    @Test func aSearchThatFindsNobodyGoesOnAmongTheEarlierOnes() {
        let rig = rig()
        rig.model.find()
        rig.model.query = "falmouth"
        #expect(rig.model.found.isEmpty)
        rig.model.openResume(rig.model.query)
        rig.model.hear(.folders(Self.folders))
        #expect(rig.model.query.isEmpty && !rig.model.finding)
        #expect(rig.model.resumable.map(\.id) == ["t2"])
    }

    @Test func oneClosedWhileThePageIsOpenIsAskedFor() {
        let rig = resuming()
        rig.clear()
        rig.model.hear(.session(.plain("b")))
        rig.model.perform(.resume)
        rig.clear()
        rig.model.hear(.closed(id: "b"))
        #expect(rig.said.contains(.folders))
    }

    @Test func foldersWithOneNameAreToldApart() {
        let rig = rig()
        rig.model.hear(.folders([
            Folder(path: "/work/api", name: "api", used: 2, open: false, git: true, earlier: [.init(id: "x", title: "One", used: 2)]),
            Folder(path: "/old/api", name: "api", used: 1, open: false, git: true, earlier: [.init(id: "y", title: "Two", used: 1)]),
        ]))
        #expect(rig.model.resumable.map(\.folder.name) == ["/work/api", "/old/api"])
    }

    /// Every letter searches all of them, so it has to be done long before the next one.
    @Test func fiveHundredAreSearchedWithinAFrame() {
        let rig = rig()
        let many = (0..<500).map { Folder.Earlier(id: "c\($0)", title: "Conversation about subject \($0)", said: "a longer first message that says what was wanted, number \($0)", used: Double($0)) }
        rig.model.hear(.folders([Folder(path: "/work/much", name: "much", used: 1, open: false, git: true, earlier: many)]))
        rig.model.resume.query = "subject 49"
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let found = rig.model.resumable
        let took = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
        // 49, 149, 249, 349, 449 and 490 to 499.
        #expect(found.count == 15)
        #expect(took < 16, "searching took \(took) ms")
    }
}
