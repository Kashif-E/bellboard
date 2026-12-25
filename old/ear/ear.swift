// Turns speech into text with Apple's on-device model. Bellboard runs it while the microphone is on.
//
//   bellboard-ear [--file sound.wav] [word …]
//
// The words are names likely to be said, such as the project's. One JSON object is printed per line:
//   {"state":"downloading","progress":0.4}  {"state":"listening"}  {"level":0.3}
//   {"settled":"text so far","guess":"what may still change"}  {"done":"everything"}  {"error":"…"}
// Closing standard input, or a line saying "stop", ends the recording and settles the last words.
// "cancel" ends it with nothing. Sound never leaves the Mac and is never written to disk.

import AVFoundation
import Foundation
import Speech

func say(_ message: [String: Any]) {
    do {
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: message) + Data([10]))
    } catch {
        FileHandle.standardError.write(Data("bellboard-ear: writing a message failed: \(error)\n".utf8))
    }
}

func fail(_ words: String) -> Never {
    say(["error": words])
    exit(1)
}

/// The two engines give the same kind of result under different types.
struct Heard { let text: String; let final: Bool }

func transcriber() async -> (module: any SpeechModule, heard: AsyncThrowingStream<Heard, Error>)? {
    for wanted in [Locale.current, Locale(identifier: "en_US")] {
        if SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
            let module = SpeechTranscriber(
                locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: [])
            return (module, AsyncThrowingStream { stream in
                Task {
                    do {
                        for try await r in module.results { stream.yield(Heard(text: String(r.text.characters), final: r.isFinal)) }
                        stream.finish()
                    } catch { stream.finish(throwing: error) }
                }
            })
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
            let module = DictationTranscriber(
                locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                reportingOptions: [.volatileResults], attributeOptions: [])
            return (module, AsyncThrowingStream { stream in
                Task {
                    do {
                        for try await r in module.results { stream.yield(Heard(text: String(r.text.characters), final: r.isFinal)) }
                        stream.finish()
                    } catch { stream.finish(throwing: error) }
                }
            })
        }
    }
    return nil
}

func loudness(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
    var sum: Float = 0
    for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
    let decibels = 10 * log10(max(sum / Float(buffer.frameLength), 1e-9))
    return min(max((decibels + 55) / 55, 0), 1)
}

struct Unreadable: LocalizedError {
    var errorDescription: String? { "This microphone's sound cannot be read." }
}

/// Changes sound into the format the model wants and hands it over.
final class Pipe: Sendable {
    let format: AVAudioFormat
    let sound: AsyncStream<AnalyzerInput>
    private let feed: AsyncStream<AnalyzerInput>.Continuation
    private let converter: AVAudioConverter
    private let ratio: Double

    init(from natural: AVAudioFormat, module: any SpeechModule) async throws {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: natural),
              let converter = AVAudioConverter(from: natural, to: format)
        else { throw Unreadable() }
        converter.primeMethod = .none
        self.format = format
        self.converter = converter
        ratio = format.sampleRate / natural.sampleRate
        (sound, feed) = AsyncStream<AnalyzerInput>.makeStream()
    }

    /// Called from one place at a time: the audio thread, or the loop reading a file.
    func push(_ buffer: AVAudioPCMBuffer) {
        say(["level": loudness(buffer)])
        let room = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
        do {
            try converted.fill(from: buffer, with: converter)
            if converted.frameLength > 0 { feed.yield(AnalyzerInput(buffer: converted)) }
        } catch {
            say(["error": error.localizedDescription])
        }
    }

    func finish() { feed.finish() }
}

extension AVAudioPCMBuffer {
    func fill(from source: AVAudioPCMBuffer, with converter: AVAudioConverter) throws {
        var left: AVAudioPCMBuffer? = source
        var problem: NSError?
        converter.convert(to: self, error: &problem) { _, status in
            defer { left = nil }
            status.pointee = left == nil ? .noDataNow : .haveData
            return left
        }
        if let problem { throw problem }
    }
}

@main
struct Ear {
    static func main() async {
        var words = Array(CommandLine.arguments.dropFirst())
        var file: URL?
        if let flag = words.firstIndex(of: "--file"), flag + 1 < words.count {
            file = URL(fileURLWithPath: words[flag + 1])
            words.removeSubrange(flag...(flag + 1))
        }
        do { try await listen(file: file, words: words) } catch { fail(error.localizedDescription) }
    }

    static func listen(file: URL?, words: [String]) async throws {
        if file == nil, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            fail("microphone")
        }
        guard let (module, heard) = await transcriber() else {
            fail("This Mac has no on-device speech model for your language.")
        }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            say(["state": "downloading", "progress": 0])
            let watch = Task {
                while !Task.isCancelled {
                    say(["state": "downloading", "progress": request.progress.fractionCompleted])
                    try await Task.sleep(for: .milliseconds(400))
                }
            }
            try await request.downloadAndInstall()
            watch.cancel()
        }

        let analyzer = SpeechAnalyzer(modules: [module])
        if !words.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = words
            try await analyzer.setContext(context)
        }

        let printing = Task { () -> String in
            var settled = "", guess = ""
            for try await piece in heard {
                if piece.final { settled += piece.text; guess = "" } else { guess = piece.text }
                say(["settled": settled, "guess": guess])
            }
            return (settled + guess).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let file {
            // The same road as the microphone's sound, in the same small pieces.
            let sound = try AVAudioFile(forReading: file)
            let pipe = try await Pipe(from: sound.processingFormat, module: module)
            try await analyzer.prepareToAnalyze(in: pipe.format)
            try await analyzer.start(inputSequence: pipe.sound)
            say(["state": "listening"])
            while sound.framePosition < sound.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: 2048) else { break }
                try sound.read(into: buffer)
                pipe.push(buffer)
                // At the speed it was spoken, so what the app shows can be checked by eye.
                try await Task.sleep(for: .seconds(Double(buffer.frameLength) / sound.processingFormat.sampleRate))
            }
            pipe.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return say(["done": try await printing.value])
        }

        let engine = AVAudioEngine()
        let natural = engine.inputNode.outputFormat(forBus: 0)
        guard natural.sampleRate > 0, natural.channelCount > 0 else { fail("No microphone is connected.") }
        let pipe = try await Pipe(from: natural, module: module)
        try await analyzer.prepareToAnalyze(in: pipe.format)
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: natural) { buffer, _ in pipe.push(buffer) }
        try await analyzer.start(inputSequence: pipe.sound)
        engine.prepare()
        try engine.start()
        say(["state": "listening"])

        let order = await Task.detached { readLine() ?? "stop" }.value
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        pipe.finish()
        if order == "cancel" { exit(0) }
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        say(["done": try await printing.value])
    }
}
