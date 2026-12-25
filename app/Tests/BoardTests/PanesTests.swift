import CoreGraphics
import Foundation
import Testing
@testable import Board

struct PanesTests {
    private let stage = CGSize(width: 1000, height: 800)

    private func frames(_ panes: Panes) -> [SessionID: [Int]] {
        Dictionary(uniqueKeysWithValues: panes.measure(stage).panes.map { pane in
            (pane.id, [pane.frame.minX, pane.frame.minY, pane.frame.width, pane.frame.height].map { Int($0) })
        })
    }

    /// One on the left; two above three on the right.
    private var three: Panes {
        var panes = Panes(.pane("1"))
        panes.place("2", .right, of: "1")
        panes.place("3", .below, of: "2")
        return panes
    }

    @Test func splittingHalvesThePaneItLandsOn() {
        #expect(frames(three) == ["1": [0, 0, 500, 800], "2": [500, 0, 500, 400], "3": [500, 400, 500, 400]])
    }

    @Test func aThirdInTheSameDirectionJoinsTheRow() {
        var panes = Panes(.pane("1"))
        panes.place("2", .right, of: "1")
        panes.place("3", .left, of: "1")
        #expect(panes.ids == ["3", "1", "2"])
        #expect(panes.root == .row([.init(0.25, .pane("3")), .init(0.25, .pane("1")), .init(0.5, .pane("2"))]))
    }

    @Test func takingOneOutGivesItsRoomBack() {
        var panes = three
        panes.remove("2")
        #expect(frames(panes) == ["1": [0, 0, 500, 800], "3": [500, 0, 500, 800]])
        panes.remove("1")
        panes.remove("3")
        #expect(panes == Panes())
    }

    @Test func aRowLeftInsideARowBecomesPartOfIt() {
        var panes = Panes(.pane("1"))
        panes.place("2", .right, of: "1")
        panes.place("3", .below, of: "2")
        panes.place("4", .right, of: "3")
        panes.remove("2")
        #expect(panes.root == .row([.init(0.5, .pane("1")), .init(0.25, .pane("3")), .init(0.25, .pane("4"))]))
    }

    @Test func placingMovesASessionAndNeverShowsItTwice() {
        var panes = three
        panes.place("1", .below, of: "3")
        #expect(panes.ids == ["2", "3", "1"])
        panes.place("1", .left, of: "1")
        #expect(panes.ids == ["2", "3", "1"])
        panes.swap("2", for: "1")
        #expect(panes.ids == ["1", "3", "2"])
        panes.swap("3", for: "9")
        #expect(panes.ids == ["1", "9", "2"])
    }

    @Test func dividersMoveOnlyTheirTwoNeighboursAndStopShortOfClosingOne() {
        var panes = Panes.grid(["1", "2", "3"], in: CGSize(width: 3000, height: 400))
        panes.drag([], 0, to: 0.5)
        #expect(panes.measure(stage).panes.map { Int($0.frame.width) } == [500, 167, 333])
        panes.drag([], 0, to: 5)
        #expect(panes.measure(stage).panes[1].frame.width >= 119)
        panes.evenOut([])
        #expect(Int(panes.measure(stage).panes[0].frame.width) == 333)
        // A stale path from before a pane closed does nothing.
        let before = panes
        panes.drag([4, 2], 0, to: 0.5)
        panes.drag([], 2, to: 0.5)
        #expect(panes == before)
    }

    @Test func aDividerInsideIsFoundByItsPath() throws {
        var panes = three
        let line = try #require(panes.measure(stage).dividers.first { !$0.across })
        #expect(line.path == [1] && line.index == 0 && line.start == 0 && line.length == 800)
        #expect(line.line == CGRect(x: 500, y: 400, width: 500, height: 0))
        panes.drag(line.path, line.index, to: 0.25)
        #expect(frames(panes)["2"] == [500, 0, 500, 200])
        #expect(frames(panes)["1"] == [0, 0, 500, 800])
    }

    @Test(arguments: 1...9) func panesFillTheStageExactly(count: Int) {
        let size = CGSize(width: 971, height: 747)
        let panes = Panes.grid((0..<count).map(String.init), in: size).measure(size).panes
        #expect(panes.count == count)
        #expect(abs(panes.reduce(0) { $0 + $1.frame.width * $1.frame.height } - 971 * 747) < 1)
    }

    /// Never more than can be read, and every one of them can.
    @Test(arguments: [CGSize(width: 580, height: 480), CGSize(width: 1000, height: 820), CGSize(width: 1640, height: 1080), CGSize(width: 2280, height: 1440)])
    func asManyAsCanBeReadCanBeRead(size: CGSize) {
        let most = Panes.most(in: size)
        for count in 1...most {
            for pane in Panes.grid((0..<count).map(String.init), in: size).measure(size).panes {
                #expect(pane.frame.width >= Panes.readable.width - 1 && pane.frame.height >= Panes.readable.height - 1, "\(count) in \(size)")
            }
        }
    }

    private func rows(_ panes: Panes, _ size: CGSize) -> [Int] {
        Dictionary(grouping: panes.measure(size).panes) { Int($0.frame.minY) }.sorted { $0.key < $1.key }.map(\.value.count)
    }

    /// Everyone at once, down to what still says something at a glance.
    @Test(arguments: [CGSize(width: 580, height: 480), CGSize(width: 1000, height: 820), CGSize(width: 1640, height: 1080), CGSize(width: 2280, height: 1440)])
    func asManyAsSaySomethingAtAGlanceDo(size: CGSize) {
        for count in 1...Panes.most(in: size, each: Panes.glance) {
            for pane in Panes.grid((0..<count).map(String.init), in: size).measure(size).panes {
                #expect(pane.frame.width >= Panes.glance.width - 1 && pane.frame.height >= Panes.glance.height - 1, "\(count) in \(size)")
            }
        }
    }

    @Test func aGridIsReadableForAsLongAsItCanBe() {
        let size = CGSize(width: 1000, height: 820)
        #expect(Panes.most(in: size, each: Panes.glance) == 20)
        for (count, wanted) in [(2, [1, 1]), (4, [2, 2]), (5, [3, 2]), (9, [3, 3, 3]), (20, [4, 4, 4, 4, 4])] {
            let panes = Panes.grid((0..<count).map(String.init), in: size)
            #expect(rows(panes, size) == wanted, "\(count)")
            #expect(panes.measure(size).panes.contains { Panes.isSmall($0.frame.size) } == (count > 6), "\(count)")
        }
    }

    /// No row is left with one pane as wide as three.
    @Test func rowsShareWhatDoesNotComeOutEven() {
        let size = CGSize(width: 1000, height: 820)
        #expect(rows(.grid((0..<7).map(String.init), in: size), size) == [3, 2, 2])
        #expect(rows(.grid((0..<13).map(String.init), in: size), size) == [3, 3, 3, 2, 2])
        #expect(Panes.grid((0..<7).map(String.init), in: size).ids == (0..<7).map(String.init))
    }

    @Test func oneToFourAtOnceEachHaveTheirOwnShape() {
        #expect(Panes.atOnce([]) == Panes())
        #expect(frames(.atOnce(["1"])) == ["1": [0, 0, 1000, 800]])
        #expect(frames(.atOnce(["1", "2"])) == ["1": [0, 0, 500, 800], "2": [500, 0, 500, 800]])
        #expect(frames(.atOnce(["1", "2", "3"])) == ["1": [0, 0, 500, 800], "2": [500, 0, 500, 400], "3": [500, 400, 500, 400]])
        #expect(frames(.atOnce(["1", "2", "3", "4"])) == ["1": [0, 0, 500, 400], "2": [500, 0, 500, 400], "3": [0, 400, 500, 400], "4": [500, 400, 500, 400]])
    }

    /// In a grid of many every pane is smaller than a divider would leave it, and it can still be moved.
    @Test func aDividerBetweenSmallPanesStillMoves() {
        var panes = Panes.grid((0..<9).map(String.init), in: stage)
        panes.drag([0], 0, to: 0, in: 1000)
        #expect(Int(panes.measure(stage).panes[0].frame.width) == 300)
        panes = .grid((0..<12).map(String.init), in: CGSize(width: 1000, height: 460))
        panes.drag([0], 0, to: 0, in: 1000)
        #expect(Int(panes.measure(stage).panes[0].frame.width) == 240)
    }

    @Test func aGridBeforeTheWindowHasASizeStillShowsEveryone() {
        #expect(Panes.grid(["1", "2", "3"], in: .zero).ids == ["1", "2", "3"])
        #expect(Panes.grid([], in: stage) == Panes())
    }

    @Test func movingFocusGoesToThePaneInLine() {
        #expect(three.neighbour(of: "3", .left) == "1")
        #expect(three.neighbour(of: "3", .above) == "2")
        #expect(three.neighbour(of: "1", .left) == nil)
        #expect(three.neighbour(of: "1", .right) != nil)
    }

    @Test func droppingNearAnEdgeSplitsAndInTheMiddleSwaps() {
        #expect(Panes.Zone(u: 0.5, v: 0.5) == .swap)
        #expect(Panes.Zone(u: 0.05, v: 0.4) == .beside(.left))
        #expect(Panes.Zone(u: 0.6, v: 0.95) == .beside(.below))
    }

    @Test func savingDropsPanesThatNoLongerHaveASession() throws {
        let saved = three.keeping { $0 != "2" }
        #expect(saved.ids == ["1", "3"])
        #expect(try JSON(saved).read(Panes.self) == saved)
        #expect(try JSON(Panes()).read(Panes.self) == Panes())
    }

    @Test func theSavedShapeIsTheOldOne() throws {
        let text = #"{"row":[[0.25,{"pane":"a"}],[0.75,{"column":[[0.5,{"pane":"b"}],[0.5,{"pane":"c"}]]}]]}"#
        let panes = try JSONDecoder().decode(Panes.self, from: Data(text.utf8))
        #expect(panes.ids == ["a", "b", "c"])
        #expect(String(decoding: try JSONEncoder().encode(panes), as: UTF8.self) == text)
    }

    @Test(arguments: [
        #"{"row":[]}"#, #"{"row":[[1,{"pane":"a"}]]}"#, #"{"row":[[-1,{"pane":"a"}],[2,{"pane":"b"}]]}"#,
        #"{"row":[[0.5,{"pane":"a"}],[0.5,{"pane":"a"}]]}"#, "{}", "[]",
    ]) func aDamagedSaveIsRefused(text: String) {
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Panes.self, from: Data(text.utf8)) }
    }
}
