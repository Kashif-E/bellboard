@preconcurrency import AVFoundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
@testable import Buddies

/// Puts the recorded window in front of a sky that goes from morning to night, and draws the pointer, keys and words.
@MainActor final class Cut {
    static let rate = 60.0
    private static let size = CGSize(width: 1920, height: 1080), base = 1.2, board = CGSize(width: 1280, height: 760), middle = CGPoint(x: 960, y: 500)
    /// The window makes way for the last picture here.
    private var close: Double { 94.7 + notes.late }
    var length: Double { 100 + notes.late }

    private let folder: URL, notes: Notes
    private let context: CIContext
    private var pills: [Int: CIImage] = [:]

    init(_ folder: URL) throws {
        self.folder = folder
        notes = try JSONDecoder().decode(Notes.self, from: Data(contentsOf: folder.appending(path: "notes.json")))
        guard let device = MTLCreateSystemDefaultDevice() else { throw Trouble.noDevice }
        context = CIContext(mtlDevice: device, options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, .workingFormat: CIFormat.RGBAh])
    }

    enum Trouble: Error { case noDevice, noVideo, noBuffer }

    func make(_ file: URL, from: Double, until: Double) async throws {
        let asset = AVURLAsset(url: folder.appending(path: "window.mov"))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Trouble.noVideo }
        let reader = try AVAssetReader(asset: asset)
        let source = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(source)
        reader.startReading()
        try? FileManager.default.removeItem(at: file)
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 40_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel, AVVideoMaxKeyFrameIntervalKey: 120],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080,
            kCVPixelBufferMetalCompatibilityKey as String: true])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        var here: CIImage?, next: (at: Double, image: CIImage)?, before: [Double: CIImage] = [:]
        func read() {
            next = nil
            while let buffer = source.copyNextSampleBuffer() {
                guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { continue }
                next = (CMSampleBufferGetPresentationTimeStamp(buffer).seconds + notes.start, CIImage(cvPixelBuffer: pixels, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!]))
                return
            }
        }
        read()
        for number in Int(from * Self.rate)..<Int(until * Self.rate) {
            let time = Double(number) / Self.rate
            while let coming = next, coming.at <= time || here == nil {
                for fade in notes.fades where coming.at >= fade && before[fade] == nil { before[fade] = here }
                here = coming.image
                read()
            }
            let picture = frame(time, here, before)
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { throw Trouble.noBuffer }
            context.render(picture, to: buffer, bounds: CGRect(origin: .zero, size: Self.size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(number - Int(from * Self.rate)), timescale: CMTimeScale(Self.rate))) else { throw writer.error ?? Trouble.noBuffer }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        if reader.status == .failed { throw reader.error ?? Trouble.noVideo }
    }

    // MARK: One frame

    private func frame(_ time: Double, _ window: CIImage?, _ before: [Double: CIImage]) -> CIImage {
        var picture = sky(time)
        let leaving = ramp(time, close, 0.9)
        if let window, leaving < 1 {
            var image = buttons.composited(over: window)
            for (fade, old) in before {
                let part = min(max((time - fade) / 1.9, 0), 1)
                if part < 1 { image = fall(image, over: buttons.composited(over: old), part) }
            }
            let shot = camera(time), scale = Self.base * shot.zoom * (1 - 0.06 * leaving)
            // From window points, top left, to the picture, bottom left. The recording has two pixels for each point.
            let left = Self.middle.x - shot.middle.x * scale
            let bottom = Self.size.height - (Self.middle.y + (Self.board.height - shot.middle.y) * scale)
            let place = CGAffineTransform(translationX: left, y: bottom).scaledBy(x: scale, y: scale)
            let cast = shade.transformed(by: place).cropped(to: CGRect(origin: .zero, size: Self.size))
            picture = fade(cast, 1 - leaving).composited(over: picture)
            let cut = CIFilter.blendWithMask()
            (cut.inputImage, cut.backgroundImage, cut.maskImage) = (image, CIImage.empty(), mask)
            let half = place.scaledBy(x: 0.5, y: 0.5)
            let sheet = (cut.outputImage ?? image).samplingLinear().transformed(by: half, highQualityDownsample: true).cropped(to: CGRect(origin: .zero, size: Self.size))
            picture = fade(sheet, 1 - leaving).composited(over: picture)
            if let point = pointer(time) {
                let at = CGPoint(x: left + point.at.x * scale, y: bottom + (Self.board.height - point.at.y) * scale)
                let big = 1.18 * shot.zoom.squareRoot() * (point.down ? 0.86 : 1) / 4
                let put = CGAffineTransform(translationX: at.x, y: at.y).scaledBy(x: big, y: big).translatedBy(x: -arrowTip.x, y: -arrowTip.y)
                picture = fade(arrow.transformed(by: put), point.seen).composited(over: picture)
            }
        }
        for (number, cap) in notes.caps.enumerated() where time > cap.at - 0.01 && time < cap.until + 0.3 {
            let seen = min(ramp(time, cap.at, 0.16), 1 - ramp(time, cap.until, 0.24))
            guard seen > 0 else { continue }
            let pill = pills[number] ?? draw(cap)
            pills[number] = pill
            let rise = (1 - ramp(time, cap.at, 0.22)) * -10
            picture = fade(pill.transformed(by: .init(translationX: ((Self.size.width - pill.extent.width) / 2).rounded(), y: 26 + rise)), seen).composited(over: picture)
        }
        if time > close { picture = ending(time).composited(over: picture) }
        // A little grain, so that the sky has no steps in it.
        let slide = CGAffineTransform(translationX: CGFloat((Int(time * 24) * 71) % 256) - 256, y: CGFloat((Int(time * 24) * 37) % 256) - 256)
        picture = grain.transformed(by: slide).cropped(to: CGRect(origin: .zero, size: Self.size)).composited(over: picture)
        let out = 1 - ramp(time, length - 0.8, 0.7)
        return out < 1 ? mix(CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: Self.size)), picture, out) : picture
    }

    private func ramp(_ time: Double, _ from: Double, _ long: Double) -> Double { Director.ease((time - from) / long) }

    private func fade(_ image: CIImage, _ part: Double) -> CIImage {
        guard part < 1 else { return image }
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = image
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: part)
        return matrix.outputImage ?? image
    }

    private func mix(_ old: CIImage, _ new: CIImage, _ part: Double) -> CIImage {
        let mix = CIFilter.dissolveTransition()
        (mix.inputImage, mix.targetImage, mix.time) = (old, new, Float(part))
        return mix.outputImage ?? new
    }

    /// Night comes down like a blind, with a soft edge.
    private func fall(_ night: CIImage, over day: CIImage, _ part: Double) -> CIImage {
        let edge = CIFilter.smoothLinearGradient(), soft = 620.0, low = 1520 - (1520 + soft) * (part * part * (3 - 2 * part))
        (edge.point0, edge.point1, edge.color0, edge.color1) = (CGPoint(x: 0, y: low), CGPoint(x: 0, y: low + soft), .black, .white)
        let blend = CIFilter.blendWithMask()
        (blend.inputImage, blend.backgroundImage, blend.maskImage) = (night, day, edge.outputImage?.cropped(to: night.extent))
        return blend.outputImage ?? night
    }

    private func camera(_ time: Double) -> Notes.Shot {
        func value(_ number: Int, _ time: Double) -> Notes.Shot {
            let shot = shots[number]
            guard number > 0, shot.for_ > 0, time < shot.at + shot.for_ else { return shot }
            let old = value(number - 1, shot.at), part = Director.ease((time - shot.at) / shot.for_)
            var now = shot
            now.middle = CGPoint(x: old.middle.x + (shot.middle.x - old.middle.x) * part, y: old.middle.y + (shot.middle.y - old.middle.y) * part)
            now.zoom = old.zoom * pow(shot.zoom / old.zoom, part)
            return now
        }
        return value(shots.lastIndex { $0.at <= time } ?? 0, time)
    }

    private lazy var shots = notes.shots.sorted { $0.at < $1.at }

    private func pointer(_ time: Double) -> (at: CGPoint, down: Bool, seen: Double)? {
        guard let shown = notes.shown.last(where: { $0[0] <= time }), time < shown[1] + 0.3 else { return nil }
        let seen = min(ramp(time, shown[0], 0.25), 1 - ramp(time, shown[1], 0.25))
        let down = notes.presses.contains { $0[0] <= time && time < $0[1] }
        guard let move = notes.moves.last(where: { $0.at <= time }) ?? notes.moves.first else { return nil }
        let part = Director.ease((time - move.at) / move.for_)
        // Hands do not move in straight lines.
        let bow = sin(part * .pi) * hypot(move.to.x - move.from.x, move.to.y - move.from.y) * (notes.presses.contains { $0[0] <= move.at + 0.1 && $0[1] > move.at + move.for_ * 0.5 } ? 0 : 0.05)
        return (CGPoint(x: move.from.x + (move.to.x - move.from.x) * part, y: move.from.y + (move.to.y - move.from.y) * part - bow), down, seen)
    }

    // MARK: The sky

    private struct Hour { let at: Double, top: SIMD3<Double>, low: SIMD3<Double>, sun: SIMD3<Double>, glow: Double }
    private static func hex(_ n: Int) -> SIMD3<Double> { SIMD3(Double(n >> 16 & 255), Double(n >> 8 & 255), Double(n & 255)) / 255 }
    private lazy var hours = [
        Hour(at: 0, top: Cut.hex(0xBFD3E2), low: Cut.hex(0xF7DFC8), sun: Cut.hex(0xFFD9A0), glow: 0.75),
        Hour(at: 22, top: Cut.hex(0xA9CBE0), low: Cut.hex(0xE9EFE6), sun: Cut.hex(0xFFF1C9), glow: 0.5),
        Hour(at: 52, top: Cut.hex(0xA3C6DD), low: Cut.hex(0xEDEBDD), sun: Cut.hex(0xFFF1C9), glow: 0.45),
        Hour(at: 70, top: Cut.hex(0xA9B9D6), low: Cut.hex(0xF4D6B2), sun: Cut.hex(0xFFD08A), glow: 0.7),
        Hour(at: 80, top: Cut.hex(0x7F82B4), low: Cut.hex(0xF2A57F), sun: Cut.hex(0xFF9E64), glow: 0.9),
        Hour(at: 87.5 + notes.late, top: Cut.hex(0x252A50), low: Cut.hex(0x6A4F78), sun: Cut.hex(0xD9694F), glow: 0.35),
        Hour(at: 92 + notes.late, top: Cut.hex(0x0D1124), low: Cut.hex(0x20274A), sun: Cut.hex(0x20274A), glow: 0),
    ]

    private func sky(_ time: Double) -> CIImage {
        let late = notes.late, at = max(hours.lastIndex { $0.at <= time } ?? 0, 0)
        let a = hours[at], b = hours[min(at + 1, hours.count - 1)]
        let part = a.at == b.at ? 0 : min(max((time - a.at) / (b.at - a.at), 0), 1)
        func blend(_ x: SIMD3<Double>, _ y: SIMD3<Double>) -> CIColor { let c = x + (y - x) * part; return CIColor(red: c.x, green: c.y, blue: c.z) }
        let area = CGRect(origin: .zero, size: Self.size)
        let ground = CIFilter.smoothLinearGradient()
        (ground.point0, ground.point1, ground.color0, ground.color1) = (CGPoint(x: 0, y: 1080), CGPoint(x: 0, y: 40), blend(a.top, b.top), blend(a.low, b.low))
        var sky = (ground.outputImage ?? CIImage(color: .white)).cropped(to: area)
        // It rises on the left, goes over behind the window, and sets on the right.
        let way = time / (86 + late), sun = CGPoint(x: 60 + 1800 * way, y: 330 + sin(min(way, 1.1) * .pi) * 1000)
        let glow = CIFilter.radialGradient(), warm = blend(a.sun, b.sun), strong = a.glow + (b.glow - a.glow) * part
        (glow.center, glow.radius0, glow.radius1) = (sun, 30, 820)
        (glow.color0, glow.color1) = (CIColor(red: warm.red, green: warm.green, blue: warm.blue, alpha: strong), CIColor(red: warm.red, green: warm.green, blue: warm.blue, alpha: 0))
        if strong > 0, let light = glow.outputImage { sky = light.cropped(to: area).composited(over: sky) }
        let low = ramp(time, 84 + late, 4)
        if low < 1 { sky = fade(put(disc, sun.x, sun.y - low * 260), 1 - ramp(time, 86 + late, 2)).composited(over: sky) }
        let dark = ramp(time, 87 + late, 4)
        if dark > 0 {
            for (number, layer) in stars.enumerated() { sky = fade(layer, dark * (0.62 + 0.38 * sin(time * 1.7 + Double(number) * 2.1))).composited(over: sky) }
            sky = fade(put(moon, 96, 640 + 180 * ramp(time, 86.5 + late, 7)), dark).composited(over: sky)
        }
        return sky
    }

    private func put(_ image: CIImage, _ x: Double, _ y: Double) -> CIImage { image.transformed(by: .init(translationX: (x - image.extent.width / 2).rounded(), y: (y - image.extent.height / 2).rounded())) }

    /// Drawn in squares, as the buddies are.
    private func squares(_ across: Int, _ each: CGFloat, _ color: (Double, Double) -> NSColor?) -> CIImage {
        let side = CGFloat(across) * each
        return paint(CGSize(width: side, height: side)) { _ in
            for y in 0..<across { for x in 0..<across {
                guard let ink = color(Double(x) + 0.5 - Double(across) / 2, Double(y) + 0.5 - Double(across) / 2) else { continue }
                ink.setFill()
                NSRect(x: CGFloat(x) * each, y: CGFloat(y) * each, width: each, height: each).fill()
            } }
        }
    }

    private lazy var disc = squares(13, 8) { x, y in hypot(x, y) > 6.4 ? nil : hypot(x, y) > 5.2 ? NSColor(srgbRed: 1, green: 0.90, blue: 0.68, alpha: 0.85) : NSColor(srgbRed: 1, green: 0.96, blue: 0.84, alpha: 1) }
    private lazy var moon = squares(13, 7) { x, y in hypot(x, y) > 6.2 || hypot(x - 2.8, y - 1.6) < 5.2 ? nil : NSColor(srgbRed: 0.93, green: 0.93, blue: 0.86, alpha: 1) }
    private lazy var stars: [CIImage] = (0..<3).map { layer in
        var seed = UInt64(layer * 7919 + 17)
        func roll() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) }
        return paint(Self.size) { _ in
            for _ in 0..<34 {
                let side: CGFloat = roll() > 0.8 ? 6 : 4, x = (roll() * 480).rounded() * 4, y = (roll() * 270).rounded() * 4
                NSColor(srgbRed: 0.88, green: 0.90, blue: 1, alpha: 0.35 + 0.5 * roll()).setFill()
                NSRect(x: x, y: y, width: side, height: side).fill()
            }
        }
    }

    private lazy var grain: CIImage = {
        var bytes = [UInt8](repeating: 0, count: 256 * 256 * 4), seed: UInt64 = 99
        for at in stride(from: 0, to: bytes.count, by: 4) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let light = seed >> 40 & 1 == 1, alpha = UInt8(seed >> 44 & 7)
            (bytes[at], bytes[at + 1], bytes[at + 2], bytes[at + 3]) = (light ? alpha : 0, light ? alpha : 0, light ? alpha : 0, alpha)
        }
        let tile = CIFilter.affineTile()
        tile.inputImage = CIImage(bitmapData: Data(bytes), bytesPerRow: 1024, size: CGSize(width: 256, height: 256), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        tile.transform = .identity
        return tile.outputImage ?? CIImage.empty()
    }()

    // MARK: Things that are drawn

    private func paint(_ size: CGSize, _ body: (CGContext) -> Void) -> CIImage {
        guard let canvas = CGContext(data: nil, width: Int(size.width.rounded(.up)), height: Int(size.height.rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return CIImage.empty() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
        body(canvas)
        NSGraphicsContext.restoreGraphicsState()
        return canvas.makeImage().map { CIImage(cgImage: $0) } ?? CIImage.empty()
    }

    private static let corner: CGFloat = 26

    /// The window's own three, from a picture of the app: 28 pixels wide, 40 apart, the first 64 in from the corner.
    private lazy var buttons: CIImage = {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../buttons.png").standardized
        guard let picture = NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { fatalError("buttons.png is missing") }
        return paint(CGSize(width: 180, height: 90)) { canvas in
            let round = CGMutablePath()
            for at in 0..<3 { round.addEllipse(in: CGRect(x: 30 + at * 40, y: 32, width: 28, height: 28)) }
            canvas.addPath(round)
            canvas.clip()
            canvas.draw(picture, in: CGRect(x: 0, y: 0, width: 180, height: 90))
        }.transformed(by: .init(translationX: 20, y: 1520 - 110))
    }()

    private lazy var mask = paint(CGSize(width: 2560, height: 1520)) { _ in
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 2558, height: 1518), xRadius: Self.corner * 2, yRadius: Self.corner * 2).fill()
    }

    /// In window points, with room around it.
    private lazy var shade: CIImage = {
        let image = paint(CGSize(width: 1280 + 240, height: 760 + 240)) { canvas in
            let sheet = NSBezierPath(roundedRect: NSRect(x: 120, y: 120, width: 1280, height: 760), xRadius: Self.corner, yRadius: Self.corner)
            for (blur, drop, dark) in [(60.0, -26.0, 0.30), (12, -4, 0.16), (1.5, 0, 0.25)] {
                canvas.setShadow(offset: CGSize(width: 0, height: drop), blur: blur, color: NSColor(srgbRed: 0.08, green: 0.09, blue: 0.16, alpha: dark).cgColor)
                NSColor(white: 0.5, alpha: 1).setFill()
                sheet.fill()
            }
        }
        return image.transformed(by: .init(translationX: -120, y: -120))
    }()

    /// Four times its size. The tip is where it points.
    private let arrowTip = CGPoint(x: 24, y: 120)
    private lazy var arrow = paint(CGSize(width: 120, height: 144)) { canvas in
        let points = [(0.0, 0.0), (0, 17.2), (3.9, 13.6), (6.5, 19.6), (9.3, 18.4), (6.8, 12.6), (12.1, 12.2)]
        let path = NSBezierPath()
        for (at, point) in points.enumerated() {
            let spot = NSPoint(x: 24 + point.0 * 4.6, y: 120 - point.1 * 4.6)
            if at == 0 { path.move(to: spot) } else { path.line(to: spot) }
        }
        path.close()
        (path.lineWidth, path.lineJoinStyle) = (9, .round)
        canvas.setShadow(offset: CGSize(width: 0, height: -5), blur: 12, color: NSColor.black.withAlphaComponent(0.4).cgColor)
        NSColor.white.setStroke(); path.stroke()
        canvas.setShadow(offset: .zero, blur: 0, color: nil)
        NSColor(white: 0.08, alpha: 1).setFill(); path.fill()
    }

    private func words(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }

    private func draw(_ cap: Notes.Cap) -> CIImage {
        let keys = cap.keys.split(separator: " ").map { words(String($0), 27, .medium, NSColor(white: 0.12, alpha: 1)) }
        let text = words(cap.words, 28, .medium, NSColor(white: 1, alpha: 0.96))
        let widths = keys.map { max(46, $0.size().width.rounded(.up) + 26) }
        let inner = widths.reduce(0, +) + CGFloat(max(keys.count - 1, 0)) * 7 + (keys.isEmpty ? 0 : 18) + text.size().width.rounded(.up)
        let wide = inner + (keys.isEmpty ? 52 : 40) + 4, tall: CGFloat = 70
        return paint(CGSize(width: wide + 60, height: tall + 60)) { canvas in
            let pill = NSBezierPath(roundedRect: NSRect(x: 30, y: 30, width: wide, height: tall), xRadius: 24, yRadius: 24)
            canvas.setShadow(offset: CGSize(width: 0, height: -5), blur: 20, color: NSColor.black.withAlphaComponent(0.28).cgColor)
            NSColor(srgbRed: 0.13, green: 0.135, blue: 0.17, alpha: 1).setFill(); pill.fill()
            canvas.setShadow(offset: .zero, blur: 0, color: nil)
            var x: CGFloat = 30 + (keys.isEmpty ? 27 : 13)
            for (key, width) in zip(keys, widths) {
                NSColor(white: 0.62, alpha: 1).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: 41, width: width, height: 46), xRadius: 12, yRadius: 12).fill()
                NSColor(white: 0.97, alpha: 1).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: 44, width: width, height: 44), xRadius: 12, yRadius: 12).fill()
                let size = key.size()
                key.draw(at: NSPoint(x: x + (width - size.width) / 2, y: 44 + (44 - size.height) / 2))
                x += width + 7
            }
            if !keys.isEmpty { x += 11 }
            text.draw(at: NSPoint(x: x, y: 30 + (tall - text.size().height) / 2))
        }.transformed(by: .init(translationX: 0, y: -30))
    }

    // MARK: The last picture

    private static let row: [Buddy] = [.fox, .rabbit, .robot, .frog, .ghost, .dog, .cat, .bear]

    private func ending(_ time: Double) -> CIImage {
        let seen = ramp(time, close + 0.5, 0.9)
        let each: CGFloat = 5, wide = 24 * each, gap: CGFloat = 30, left = (Self.size.width - 8 * wide - 7 * gap) / 2
        var picture = title
        for (at, buddy) in Self.row.enumerated() {
            let awake = buddy == .ghost
            let pose = Pose(buddy: buddy, act: awake ? .wave : .sleep, tick: awake ? 1 + Int((time - close) / 0.42) % 4 : 0, bust: false, closed: true, dark: true, zoom: Int(each))
            guard let image = pose.picture else { continue }
            let body = CIImage(cgImage: image)
            let spot = CGAffineTransform(translationX: left + CGFloat(at) * (wide + gap), y: 520).scaledBy(x: wide / body.extent.width, y: wide / body.extent.width)
            picture = fade(body.samplingNearest().transformed(by: spot), awake ? 1 : 0.72).composited(over: picture)
        }
        return fade(picture, seen)
    }

    private lazy var title = paint(Self.size) { _ in
        let name = words("Bellboard", 92, .semibold, NSColor(white: 0.97, alpha: 1)), line = words("Every Claude Code session, in one window.", 34, .regular, NSColor(white: 0.97, alpha: 0.78))
        name.draw(at: NSPoint(x: (1920 - name.size().width) / 2, y: 335))
        line.draw(at: NSPoint(x: (1920 - line.size().width) / 2, y: 270))
    }
}
