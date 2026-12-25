import AVFoundation
import Foundation
import Testing
@testable import Board

/// Spoken by the Mac's own voice into a file. The microphone is never opened here.
@Suite(.serialized) struct EarTests {
    private func spoken(_ words: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "ear-\(UUID().uuidString).aiff")
        let say = try Process.run(URL(filePath: "/usr/bin/say"), arguments: ["-v", "Samantha", "-o", file.path(), words])
        say.waitUntilExit()
        try #require(say.terminationStatus == 0)
        return file
    }

    private func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0 == " " } }

    @Test(.timeLimit(.minutes(1))) func aSpokenFileBecomesWords() async throws {
        let file = try spoken("Please run every test again, and tell me which one failed.")
        defer { try? FileManager.default.removeItem(at: file) }
        var heard: [Ear.Heard] = []
        for await news in await Ear().startFile(file, names: ["Bellboard"]) { heard.append(news) }

        let first = try #require(heard.firstIndex(of: .listening))
        #expect(heard[..<first].allSatisfy { if case .downloading = $0 { true } else { false } })
        let levels = heard.compactMap { if case .level(let level) = $0 { level } else { nil } }
        #expect(levels.count > 20 && levels.allSatisfy { (0...1).contains($0) })
        #expect((levels.max() ?? 0) > 0.4 && (levels.min() ?? 1) < 0.1)
        // Words appear while it is still being said.
        let words = heard.firstIndex { if case .words = $0 { true } else { false } }
        let last = heard.lastIndex { if case .level = $0 { true } else { false } }
        #expect(try #require(words) < #require(last))
        guard case .done(let text)? = heard.last else { Issue.record("it ended with \(String(describing: heard.last))"); return }
        #expect(plain(text).contains("run every test again") && plain(text).contains("which one failed"), "\(text)")
        #expect(heard.count { if case .done = $0 { true } else { false } } == 1)
    }

    @Test(.timeLimit(.minutes(1))) func finishingEarlyKeepsWhatWasSaidSoFar() async throws {
        let file = try spoken("The first sentence is short. Then comes a much longer one about elephants walking slowly through the harbour in the rain.")
        defer { try? FileManager.default.removeItem(at: file) }
        let ear = Ear(), clock = ContinuousClock()
        var last: Ear.Heard?, asked: ContinuousClock.Instant?, levels = 0
        for await news in await ear.startFile(file) {
            if case .words = news, asked == nil { asked = clock.now; await ear.finish() }
            if case .level = news, asked != nil { levels += 1 }
            last = news
        }
        guard case .done(let text)? = last else { Issue.record("it ended with \(String(describing: last))"); return }
        #expect(!text.isEmpty && !plain(text).contains("rain"), "\(text)")
        #expect(clock.now - (try #require(asked)) < .seconds(5))
        // What was already on its way, and no more.
        #expect(levels < 60)
    }

    @Test(.timeLimit(.minutes(1))) func givingUpSaysNothingMore() async throws {
        let file = try spoken("This will never be finished, because nobody wants it.")
        defer { try? FileManager.default.removeItem(at: file) }
        let ear = Ear()
        var heard: [Ear.Heard] = []
        for await news in await ear.startFile(file) {
            heard.append(news)
            if news == .listening { await ear.cancel() }
        }
        #expect(!heard.contains { if case .done = $0 { true } else if case .failed = $0 { true } else { false } })
        // And it can be used again.
        var last: Ear.Heard?
        for await news in await ear.startFile(file) { last = news }
        guard case .done(let text)? = last else { Issue.record("it ended with \(String(describing: last))"); return }
        #expect(plain(text).contains("nobody wants it"), "\(text)")
    }

    @Test(.timeLimit(.minutes(1))) func finishingBeforeItHasOpenedHearsNothing() async throws {
        let file = try spoken("Too late.")
        defer { try? FileManager.default.removeItem(at: file) }
        let ear = Ear()
        let stream = await ear.startFile(file)
        await ear.finish()
        var heard: [Ear.Heard] = []
        for await news in stream { heard.append(news) }
        #expect(heard.last == .done("") && !heard.contains(.listening))
    }

    @Test(.timeLimit(.minutes(1))) func startingAgainGivesUpTheOneBefore() async throws {
        let file = try spoken("Only the second time counts.")
        defer { try? FileManager.default.removeItem(at: file) }
        let ear = Ear()
        let first = await ear.startFile(file), second = await ear.startFile(file)
        var ends = 0
        for await news in first { if case .done = news { ends += 1 } }
        #expect(ends == 0)
        var last: Ear.Heard?
        for await news in second { last = news }
        guard case .done(let text)? = last else { Issue.record("it ended with \(String(describing: last))"); return }
        #expect(plain(text).contains("second time"), "\(text)")
    }

    @Test(.timeLimit(.minutes(1))) func aFileThatIsNotSoundFailsInPlainWords() async {
        var last: Ear.Heard?
        for await news in await Ear().startFile(URL(filePath: "/nowhere/at-all.aiff")) { last = news }
        #expect(last == .failed(.unreadable))
        #expect(Ear.Failure.unreadable.words == "This sound cannot be read.")
        #expect(Ear.Failure.notAllowed.words.contains("System Settings"))
    }
}
