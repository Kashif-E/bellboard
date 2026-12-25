import AppKit
import SwiftUI
import Testing
@testable import Buddies

@MainActor @Suite(.serialized) struct ViewTests {
    /// To look at them: BELLBOARD_PICTURES=<folder> swift test --filter ViewTests
    @Test(arguments: [ColorScheme.light, .dark]) func everyoneInEveryAct(scheme: ColorScheme) throws {
        let names: [(Act, String)] = [
            (.rest, "Ready"), (.work, "Working"), (.wave, "Needs you"), (.cheer, "Finished"), (.sad, "Stopped"),
            (.listen, "Listening"), (.sleep, "Closed"),
        ]
        let board = Grid(alignment: .bottomLeading, horizontalSpacing: 31, verticalSpacing: 8) {
            ForEach(names, id: \.0) { act, name in
                GridRow {
                    Text(name).frame(width: 119, alignment: .leading)
                    ForEach(Buddy.allCases, id: \.self) { BuddyView($0, act, size: 4, closed: true) }
                }
            }
            GridRow {
                Text("Busts").frame(width: 119, alignment: .leading)
                ForEach(Array(zip(Buddy.allCases, Act.allCases + [.rest])), id: \.0) { BuddyView($0, $1, size: 4, bust: true) }
            }
        }
        .padding(44)
        .background(scheme == .dark ? Color(red: 0.12, green: 0.125, blue: 0.137) : Color(red: 0.98, green: 0.98, blue: 0.973))
        .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: board)
        renderer.scale = 2
        let picture = try #require(renderer.cgImage)
        #expect(picture.width > 2000)
        guard let folder = ProcessInfo.processInfo.environment["BELLBOARD_PICTURES"] else { return }
        let file = URL(filePath: folder).appending(path: "Buddies-\(scheme == .dark ? "dark" : "light").png")
        try #require(NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:])).write(to: file)
    }

    @Test(arguments: [CGFloat(1), 2, 2.5, 3, 6]) func thePictureIsCrispAtAnySize(size: CGFloat) throws {
        let renderer = ImageRenderer(content: BuddyView(.frog, .rest, size: size))
        renderer.scale = 2
        let picture = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        #expect(picture.pixelsWide == Int(48 * size) && picture.pixelsHigh == Int(56 * size))
        var solid = 0, blurred = 0
        for y in 0..<picture.pixelsHigh {
            for x in 0..<picture.pixelsWide {
                switch picture.colorAt(x: x, y: y)?.alphaComponent ?? 0 {
                case 1: solid += 1
                case 0: break
                default: blurred += 1
                }
            }
        }
        #expect(solid > 0 && blurred == 0)
    }
}
