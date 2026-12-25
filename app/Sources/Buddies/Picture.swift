import CoreGraphics
import Foundation
import OSLog

/// One pose as a picture, made once and shared by everyone in that pose.
struct Pose: Hashable {
    let buddy: Buddy, act: Act, tick: Int, bust: Bool, closed: Bool, dark: Bool
    /// The screen's own pixels for each of ours, so nothing has to be stretched and edges stay hard.
    var zoom = 1

    static let rows = 28, bustRows = 20
    var height: Int { bust ? Self.bustRows : Self.rows }

    @MainActor private static var made: [Pose: CGImage] = [:]

    @MainActor var picture: CGImage? {
        if let picture = Self.made[self] { return picture }
        guard let picture = draw() else {
            Logger(subsystem: "app.bellboard", category: "buddies").error("making a picture failed")
            return nil
        }
        // Far more than are ever on show at once.
        if Self.made.count >= 150 { Self.made.removeAll() }
        Self.made[self] = picture
        return picture
    }

    private func draw() -> CGImage? {
        let pixels = Drawing.pixels(buddy, act, tick: tick, bust: bust, closed: closed)
        let width = Pixels.width * zoom
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * zoom * 4)
        for y in 0..<height {
            var line: [UInt8] = []
            for x in 0..<Pixels.width {
                let color = pixels[x, y]?.color(of: buddy, dark: dark)
                let pixel: [UInt8] = color.map { [UInt8($0 >> 16 & 255), UInt8($0 >> 8 & 255), UInt8($0 & 255), 255] } ?? [0, 0, 0, 0]
                for _ in 0..<zoom { line += pixel }
            }
            for _ in 0..<zoom { bytes += line }
        }
        guard let data = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(
            width: width, height: height * zoom, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

extension Ink {
    /// 0xRRGGBB
    func color(of buddy: Buddy, dark: Bool) -> UInt32 {
        let look = buddy.look
        return switch self {
        case .fur: look.fur
        case .shade: look.shade
        case .pale: look.pale
        case .outline: look.outline
        case .coat: look.coat
        case .fold, .hem: look.fold
        case .eye: 0x1c1b22
        case .glint: 0xffffff
        case .mouth: 0x4a3230
        case .blush: 0xeba3a0
        case .tongue: 0xd96c6c
        case .lamp: 0x7ff0d8
        case .laptop: 0xd9dde4
        case .metal: 0x8b93a1
        case .band: dark ? 0xd5dae3 : 0x33353d
        case .cup: 0x8f95a1
        case .snore: dark ? 0xa1a3ac : 0x74767d
        }
    }
}

extension Buddy {
    typealias Look = (fur: UInt32, shade: UInt32, pale: UInt32, outline: UInt32, coat: UInt32, fold: UInt32)

    var look: Look {
        switch self {
        case .cat: (0x9aa1b0, 0x7d8494, 0xf1f2f5, 0x555c6d, 0x4a7cc4, 0x335a94)
        case .rabbit: (0xf3e4da, 0xdcc6b8, 0xffffff, 0x94776a, 0x3d95a0, 0x2a6c75)
        case .bear: (0xa87850, 0x8c6140, 0xe6c9a8, 0x5f3f28, 0x7f8c42, 0x5c662d)
        case .frog: (0x86c05f, 0x69a044, 0xe4f3cf, 0x3f6b29, 0xa266b5, 0x75458a)
        case .robot: (0xc3ced9, 0x9aa8b6, 0x24313d, 0x5b6a79, 0x5a69ad, 0x3d497f)
        case .ghost: (0xd9d4f8, 0xbdb5ec, 0xffffff, 0x7a6fbd, 0x4f86cf, 0x34609c)
        case .dog: (0xefdab4, 0xa4764b, 0xfff8ea, 0x7d5a38, 0xcf5a55, 0x983a37)
        case .fox: (0xd4693f, 0xb04f2b, 0xfdf1e6, 0x7c331a, 0xd8749b, 0xa84d73)
        }
    }
}
