import Foundation
import Testing
@testable import Buddies

/// Every pose here was drawn by design/cast.js itself.
private struct Designed: Decodable {
    struct Pose: Decodable, CustomTestStringConvertible {
        let kind: Buddy, act: String, tick: Int, bust: Bool, closed: Bool, rows: [String]
        var testDescription: String { "\(kind.rawValue) \(act) \(tick)\(bust ? " bust" : "")\(closed ? " closed" : "")" }
    }
    let looks: [String: [String]]
    let poses: [Pose]

    static func read() throws -> Designed {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Poses/poses.json")
        return try JSONDecoder().decode(Designed.self, from: Data(contentsOf: file))
    }
}

struct DrawingTests {
    @Test func everyPoseMatchesTheDesignCellForCell() throws {
        let poses = try Designed.read().poses
        #expect(poses.count == 840)
        for pose in poses {
            let act = try #require(Act(rawValue: pose.act))
            let pixels = Drawing.pixels(pose.kind, act, tick: pose.tick, bust: pose.bust, closed: pose.closed)
            let rows = (0..<(pose.bust ? 20 : 28)).map { y in String((0..<24).map { pixels[$0, y]?.rawValue ?? "." }) }
            #expect(rows == pose.rows, "\(pose.testDescription)")
        }
    }

    @Test func everyColourIsTheDesigns() throws {
        let looks = try Designed.read().looks
        #expect(looks.count == Buddy.allCases.count)
        for buddy in Buddy.allCases {
            let look = buddy.look
            let ours = [look.fur, look.shade, look.pale, look.outline, look.coat, look.fold]
            #expect(looks[buddy.rawValue] == ours.map { "#" + String($0, radix: 16) })
        }
    }

    @Test @MainActor func aPictureIsMadeOnceAndHoldsTheRightPixels() throws {
        let pose = Pose(buddy: .cat, act: .rest, tick: 1, bust: false, closed: false, dark: false)
        let picture = try #require(pose.picture)
        #expect(picture === pose.picture)
        #expect(picture.width == 24 && picture.height == 28)
        let data = try #require(picture.dataProvider?.data as Data?)
        // The top left is empty, and the outline of the ear begins at 3, 2.
        #expect(Array(data[0..<4]) == [0, 0, 0, 0])
        #expect(Array(data[(2 * 24 + 3) * 4..<(2 * 24 + 4) * 4]) == [0x55, 0x5c, 0x6d, 255])
    }
}

struct MotionTests {
    @Test func onlyWhatIsWorthALookMoves() {
        for act in [Act.wave, .cheer, .listen] {
            #expect(Motion(act, still: true) == .once)
            #expect(Motion(act, still: false) == .once)
        }
        #expect(Motion(.work, still: false) == .now)
        #expect(Motion(.work, still: true) == .never)
        for act in [Act.rest, .sad, .sleep] { #expect(Motion(act, still: false) == .never) }
    }

    @Test func aMoveIsAboutTwoSecondsAndEndsWhereItBegan() {
        let length = Motion.beat * Motion.beats
        #expect(length > .seconds(1.8) && length < .seconds(2.2))
        for buddy in Buddy.allCases {
            for act in [Act.wave, .cheer, .listen] {
                let (first, last) = (Drawing.pixels(buddy, act, tick: 1, bust: false, closed: false),
                                     Drawing.pixels(buddy, act, tick: 1 + Motion.beats, bust: false, closed: false))
                #expect(first == last)
            }
        }
    }

    @Test @MainActor func voiceOverHearsWhoAndWhat() {
        #expect(BuddyView.label(.fox, .wave) == "fox, waving, needs you")
        #expect(BuddyView.label(.ghost, .sad) == "ghost, stopped, something failed")
    }
}
