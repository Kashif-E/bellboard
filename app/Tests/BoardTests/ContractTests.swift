import Foundation
import Testing
@testable import Board

/// Both halves of the app are held to the same files in contract/.
struct ContractTests {
    static func read(_ name: String) throws -> Data {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // The tests may run from a copy of the package, which carries its own link to the folder.
        return try Data(contentsOf: root.deletingLastPathComponent().appending(path: "contract/\(name)"))
    }

    @Test func everyEventIsUnderstood() throws {
        let events = try JSONDecoder().decode([Event].self, from: Self.read("events.json"))
        let samples = try JSONDecoder().decode([JSON].self, from: Self.read("events.json"))
        #expect(events.count == samples.count)
        guard case .hello([], let closed, .null) = events[0] else { Issue.record("no hello"); return }
        #expect(closed.map(\.name) == ["old-map"] && closed.first?.state == .asleep && closed.first?.title == "Draw the coast")
        guard case .session(let first) = events[1], case .permission(let ask) = first.ask else { Issue.record("no permission"); return }
        #expect(ask.detail == "npm run migrate -- --env staging")
        #expect(ask.always == "Always allow commands that start with `npm run migrate`")
        guard case .session(let second) = events[2] else { Issue.record("no second session"); return }
        #expect(first.background == nil && second.background == "Run every test")
        #expect(first.work.isEmpty && second.work.map(\.kind) == [.agent, .workflow, .command] && second.going.map(\.id) == ["w1"])
        #expect(second.work[1].phases.map(\.stage) == [.now, .ahead] && second.work[1].phases[0].jobs.map(\.state) == [.failed, .waiting])
        #expect(closed.first?.mode == nil && first.mode == .ask && second.mode == .edits)
        #expect(events[6] == .back(id: "a", text: "Yes, do it", files: ["/work/a b.png"]))
        #expect(events[7] == .busy)
        #expect(first.plan.map(\.state) == [.done, .now, .todo])
        guard case .items("a", 2, let items) = events[8] else { Issue.record("no items"); return }
        #expect(items.count == 5)
        #expect(items[1] == .say(text: "Done. **41** tests passed.", live: true))
        guard case .trouble(nil, let words) = events[13] else { Issue.record("no trouble"); return }
        #expect(words.hasPrefix("Claude Code was not found"))
    }

    @Test func everyCommandIsWrittenAsAgreed() throws {
        let a = "a", r = "r1", tide = "/work/tide-tables"
        let commands: [Command] = [
            .open(id: "4a0338c7-163d-4e4f-9aed-bad002a5899a", folder: tide, resume: false, copy: false, say: "Round the tide times", mode: .plan),
            .open(id: "4a0338c7-163d-4e4f-9aed-bad002a5899b", folder: tide, resume: true, copy: true, say: nil),
            .warm(id: a), .say(id: a, text: "Yes, do it", files: ["/work/a b.png"]),
            .answer(id: a, ask: r, reply: .allow), .answer(id: a, ask: r, reply: .always), .answer(id: a, ask: r, reply: .deny(words: nil)),
            .answer(id: a, ask: r, reply: .deny(words: "Use staging")), .answer(id: a, ask: r, reply: .choose(answers: [["Blue"], ["One", "Two"]])),
            .answer(id: a, ask: r, reply: .said(words: "Neither")), .stop(id: a), .stopJob(id: a, job: "w1"), .mode(id: a, mode: .auto), .seen(id: a), .close(id: a), .order(ids: ["b", a]), .folders,
            .changes(id: a), .terminal(id: a, on: true, dark: false, columns: 110, lines: 36), .resize(id: a, columns: 90, lines: 30),
            .type(id: a, text: "hé", paste: false), .key(id: a, key: "enter", shift: true, control: false, option: false, command: false),
            .mouse(id: a, act: .press, column: 3, line: 4, clicks: 2, shift: false, option: false, control: false),
            .scroll(id: a, lines: -3, column: 3, line: 4), .copy(id: a), .dark(on: true),
            .remember(ui: .object(["size": .number(17), "panes": .object(["pane": .string(a)])])),
        ]
        let agreed = try JSONDecoder().decode([JSON].self, from: Self.read("commands.json"))
        #expect(commands.count == agreed.count)
        for (command, wanted) in zip(commands, agreed) {
            // A missing `null` means the same as a written one.
            func bare(_ json: JSON) -> JSON {
                guard case .object(let all) = json else { return json }
                return .object(all.filter { $0.value != .null }.mapValues(bare))
            }
            #expect(bare(try JSON(command)) == bare(wanted))
        }
    }

    @Test func theModelTakesEverySample() async throws {
        let events = try JSONDecoder().decode([Event].self, from: Self.read("events.json"))
        await MainActor.run {
            let rig = Rig()
            for event in events { rig.model.hear(event) }
            #expect(rig.model.order == ["d", "c", "b"])
            #expect(rig.model.waiting == 3)
            #expect(rig.model.slip?.words.hasPrefix("Claude Code was not found") == true)
        }
    }
}
