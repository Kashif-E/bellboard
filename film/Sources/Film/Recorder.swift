@preconcurrency import AVFoundation
import AppKit
@preconcurrency import ScreenCaptureKit

/// Records one window, also when others lie on top of it. Nobody has to look at it, and no pointer is taken.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "film.frames")
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private var stream: SCStream?
    /// Host time of the first frame: the film's clock is counted from here.
    private(set) var first: Double?
    private(set) var frames = 0, lost = 0

    init(to file: URL, size: CGSize) throws {
        try? FileManager.default.removeItem(at: file)
        writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 45_000_000, AVVideoExpectedSourceFrameRateKey: 60],
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
    }

    @MainActor func start(_ window: NSWindow) async throws {
        let all = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let mine = all.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { throw Trouble.noWindow }
        // Through its screen, with this window alone on it: a window recorded by itself gets a badge over its buttons.
        guard let screen = all.displays.first(where: { $0.displayID == window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }) else { throw Trouble.noWindow }
        let set = SCStreamConfiguration()
        (set.width, set.height) = (Int(mine.frame.width * 2), Int(mine.frame.height * 2))
        set.sourceRect = CGRect(x: mine.frame.minX - screen.frame.minX, y: mine.frame.minY - screen.frame.minY, width: mine.frame.width, height: mine.frame.height)
        set.backgroundColor = .clear
        set.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        (set.showsCursor, set.queueDepth, set.ignoreShadowsSingleWindow) = (false, 8, true)
        (set.pixelFormat, set.colorSpaceName) = (kCVPixelFormatType_32BGRA, CGColorSpace.sRGB)
        set.captureResolution = .best
        let stream = SCStream(filter: SCContentFilter(display: screen, including: [mine]), configuration: set, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        guard writer.startWriting() else { throw writer.error ?? Trouble.noWriter }
        try await stream.startCapture()
        self.stream = stream
        for _ in 0..<200 where queue.sync(execute: { first == nil }) { try await Task.sleep(for: .milliseconds(20)) }
        guard queue.sync(execute: { first != nil }) else { throw Trouble.noFrames }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid,
              let notes = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = notes.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete
        else { return }
        let at = CMSampleBufferGetPresentationTimeStamp(buffer)
        if first == nil { first = at.seconds; writer.startSession(atSourceTime: at) }
        if input.isReadyForMoreMediaData, input.append(buffer) { frames += 1 } else { lost += 1 }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { print("the recording stopped:", error.localizedDescription) }

    func stop() async throws {
        try await stream?.stopCapture()
        queue.sync { input.markAsFinished() }
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }

    enum Trouble: Error { case noWindow, noWriter, noFrames }
}
