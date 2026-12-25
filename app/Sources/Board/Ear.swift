import AVFoundation
import OSLog
import Speech

/// Turns speech into text with Apple's on-device model. Sound never leaves the Mac and is never written to disk.
///
/// One recording at a time: starting another gives up the one before.
public actor Ear {
    public enum Heard: Equatable, Sendable {
        /// The microphone is open.
        case listening
        /// Apple's model is fetched once, the first time a language is used. From 0 to 1.
        case downloading(Double)
        /// How loud it is now, from 0 to 1.
        case level(Double)
        /// The guess may still change.
        case words(settled: String, guess: String)
        /// Everything that was said. The last word, as `failed` is.
        case done(String)
        case failed(Failure)
    }

    public enum Failure: Error, Equatable, Sendable {
        /// The person has not let Bellboard use the microphone. Only System Settings can change that.
        case notAllowed
        case noMicrophone
        case noModel
        case download
        case unreadable
        case broken

        /// In plain words, with what to do about it.
        public var words: String {
            switch self {
            case .notAllowed: "Bellboard may not use the microphone. Allow it in System Settings, under Privacy & Security, Microphone."
            case .noMicrophone: "No microphone is connected."
            case .noModel: "This Mac has no on-device speech model for your language."
            case .download: "Apple’s speech model could not be downloaded. Check the internet connection and try again."
            case .unreadable: "This sound cannot be read."
            case .broken: "Listening stopped by itself. Try again."
            }
        }
    }

    private enum Source { case microphone, file(URL) }

    private struct Recording {
        let id: UUID
        let out: AsyncStream<Heard>.Continuation
        var work: Task<Void, Never>?
        /// Where the sound comes from, once it is open.
        var open: Open?
        /// No more sound is wanted, only the last words.
        var finishing = false
    }

    private struct Open {
        let pipe: Pipe
        var engine: AVAudioEngine?
        /// Finished when the sound should end.
        let ended: AsyncStream<Never>.Continuation

        /// Closes the microphone first, then lets the last of the sound through.
        func close() {
            if let engine {
                engine.stop()
                engine.inputNode.removeTap(onBus: 0)
            }
            pipe.finish()
            ended.finish()
        }
    }

    private static let log = Logger(subsystem: "app.bellboard", category: "ear")
    private var recording: Recording?

    public init() {}

    /// Opens the microphone. `names` are words likely to be said that a general model would not expect, such as the project's.
    ///
    /// The stream ends after `done` or `failed`. Letting go of it closes the microphone.
    public func start(names: [String] = []) -> AsyncStream<Heard> { begin(.microphone, names) }

    /// The same, hearing a file at the speed it was spoken.
    public func startFile(_ url: URL, names: [String] = []) -> AsyncStream<Heard> { begin(.file(url), names) }

    /// Closes the microphone now, then settles the last words and says `done`.
    public func finish() {
        guard let now = recording, !now.finishing else { return }
        recording?.finishing = true
        if let open = now.open { open.close() } else { end(now.id, with: .done("")) }
    }

    /// Closes the microphone now and says nothing more.
    public func cancel() {
        if let recording { end(recording.id, with: nil) }
    }

    private func begin(_ source: Source, _ names: [String]) -> AsyncStream<Heard> {
        cancel()
        let id = UUID()
        let (heard, out) = AsyncStream<Heard>.makeStream()
        recording = Recording(id: id, out: out)
        out.onTermination = { [weak self] _ in Task { await self?.end(id, with: nil) } }
        recording?.work = Task { await run(id, source, names, out) }
        return heard
    }

    private func end(_ id: UUID, with last: Heard?) {
        guard let now = recording, now.id == id else { return }
        recording = nil
        now.open?.close()
        now.work?.cancel()
        if let last { now.out.yield(last) }
        now.out.finish()
    }

    private func run(_ id: UUID, _ source: Source, _ names: [String], _ out: AsyncStream<Heard>.Continuation) async {
        do {
            end(id, with: .done(try await listen(id, source, names, out)))
        } catch is CancellationError {
            end(id, with: nil)
        } catch let failure as Failure {
            end(id, with: .failed(failure))
        } catch {
            Self.log.error("listening failed: \(Self.kind(error), privacy: .public)")
            end(id, with: .failed(.broken))
        }
    }

    /// Everything waits for something, and anything can happen meanwhile.
    private func check(_ id: UUID) throws {
        guard recording?.id == id else { throw CancellationError() }
    }

    private func listen(_ id: UUID, _ source: Source, _ names: [String], _ out: AsyncStream<Heard>.Continuation) async throws -> String {
        if case .microphone = source, !(await AVCaptureDevice.requestAccess(for: .audio)) { throw Failure.notAllowed }
        try check(id)
        guard let model = await Model.best() else { throw Failure.noModel }
        try check(id)
        try await fetch(model, out)
        let analyzer = SpeechAnalyzer(modules: [model.module])
        if !names.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = names
            try await analyzer.setContext(context)
        }
        try check(id)

        let words = Task {
            var settled = "", guess = ""
            do {
                for try await piece in model.pieces {
                    if piece.final { (settled, guess) = (settled + piece.text, "") } else { guess = piece.text }
                    out.yield(.words(settled: settled, guess: guess))
                }
            } catch where !(error is CancellationError) {
                // Said at once, or the person would go on talking to no one.
                Self.log.error("the speech model stopped: \(Self.kind(error), privacy: .public)")
                end(id, with: .failed(.broken))
                throw CancellationError()
            }
            return (settled + guess).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        do {
            switch source {
            case .microphone: try await hearMicrophone(id, model, analyzer, out)
            case .file(let url): try await hearFile(url, id, model, analyzer, out)
            }
            try check(id)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await words.value
        } catch {
            words.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private func fetch(_ model: Model, _ out: AsyncStream<Heard>.Continuation) async throws {
        do {
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: [model.module]) else { return }
            out.yield(.downloading(0))
            let watch = Task {
                while !Task.isCancelled {
                    out.yield(.downloading(request.progress.fractionCompleted))
                    try await Task.sleep(for: .milliseconds(400))
                }
            }
            defer { watch.cancel() }
            try await request.downloadAndInstall()
        } catch where !(error is CancellationError) {
            Self.log.error("fetching the speech model failed: \(Self.kind(error), privacy: .public)")
            throw Failure.download
        }
    }

    private func hearMicrophone(_ id: UUID, _ model: Model, _ analyzer: SpeechAnalyzer, _ out: AsyncStream<Heard>.Continuation) async throws {
        let engine = AVAudioEngine()
        let natural = engine.inputNode.outputFormat(forBus: 0)
        guard natural.sampleRate > 0, natural.channelCount > 0 else { throw Failure.noMicrophone }
        let pipe = try await Pipe(from: natural, model.module, out)
        try await analyzer.prepareToAnalyze(in: pipe.format)
        try await analyzer.start(inputSequence: pipe.sound)
        // From here to the wait nothing can come between, so a microphone once open can always be closed.
        try check(id)
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: natural, block: pipe.tap)
        let (end, ended) = AsyncStream<Never>.makeStream()
        recording?.open = Open(pipe: pipe, engine: engine, ended: ended)
        engine.prepare()
        do { try engine.start() } catch {
            Self.log.error("opening the microphone failed: \(Self.kind(error), privacy: .public)")
            throw Failure.noMicrophone
        }
        out.yield(.listening)
        for await _ in end {}
    }

    private func hearFile(_ url: URL, _ id: UUID, _ model: Model, _ analyzer: SpeechAnalyzer, _ out: AsyncStream<Heard>.Continuation) async throws {
        let sound: AVAudioFile
        do { sound = try AVAudioFile(forReading: url) } catch {
            Self.log.error("reading a sound file failed: \(Self.kind(error), privacy: .public)")
            throw Failure.unreadable
        }
        // The same road as the microphone's sound, in the same small pieces.
        let pipe = try await Pipe(from: sound.processingFormat, model.module, out)
        try await analyzer.prepareToAnalyze(in: pipe.format)
        try await analyzer.start(inputSequence: pipe.sound)
        try check(id)
        recording?.open = Open(pipe: pipe, engine: nil, ended: AsyncStream<Never>.makeStream().continuation)
        out.yield(.listening)
        while sound.framePosition < sound.length, recording?.id == id, recording?.finishing == false {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: 2048) else { throw Failure.unreadable }
            try sound.read(into: buffer)
            pipe.push(buffer)
            try await Task.sleep(for: .seconds(Double(buffer.frameLength) / sound.processingFormat.sampleRate))
        }
        pipe.finish()
    }

    /// Enough to look into it, and nothing of what was said or where a file is.
    fileprivate static func kind(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }
}

/// The two engines give the same kind of result under different types.
private struct Model {
    struct Piece { let text: String, final: Bool }
    let module: any SpeechModule
    let pieces: AsyncThrowingStream<Piece, any Error>

    static func best() async -> Model? {
        for wanted in [Locale.current, Locale(identifier: "en_US")] {
            if SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
                let module = SpeechTranscriber(
                    locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
                return Model(module: module, results: module.results) { Piece(text: String($0.text.characters), final: $0.isFinal) }
            }
            if let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
                let module = DictationTranscriber(
                    locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults],
                    attributeOptions: [])
                return Model(module: module, results: module.results) { Piece(text: String($0.text.characters), final: $0.isFinal) }
            }
        }
        return nil
    }

    private init<Results: AsyncSequence & Sendable>(
        module: any SpeechModule, results: Results, _ piece: @escaping @Sendable (Results.Element) -> Piece
    ) {
        self.module = module
        pieces = AsyncThrowingStream { stream in
            let reading = Task {
                do {
                    for try await result in results { stream.yield(piece(result)) }
                    stream.finish()
                } catch { stream.finish(throwing: error) }
            }
            stream.onTermination = { _ in reading.cancel() }
        }
    }
}

/// Changes sound into the format the model wants and hands it over.
private final class Pipe: Sendable {
    let format: AVAudioFormat
    let sound: AsyncStream<AnalyzerInput>
    private let feed: AsyncStream<AnalyzerInput>.Continuation
    private let out: AsyncStream<Ear.Heard>.Continuation
    private let converter: AVAudioConverter
    private let ratio: Double

    init(from natural: AVAudioFormat, _ module: any SpeechModule, _ out: AsyncStream<Ear.Heard>.Continuation) async throws {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: natural),
              let converter = AVAudioConverter(from: natural, to: format) else { throw Ear.Failure.unreadable }
        converter.primeMethod = .none
        (self.format, self.converter, self.out) = (format, converter, out)
        ratio = format.sampleRate / natural.sampleRate
        (sound, feed) = AsyncStream<AnalyzerInput>.makeStream()
    }

    /// Runs on the sound's own thread, which belongs to no actor.
    var tap: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void { { buffer, _ in self.push(buffer) } }

    /// Called from one place at a time: the sound's thread, or the loop reading a file.
    func push(_ buffer: AVAudioPCMBuffer) {
        out.yield(.level(buffer.loudness))
        let room = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
        do {
            try converted.fill(from: buffer, with: converter)
            if converted.frameLength > 0 { feed.yield(AnalyzerInput(buffer: converted)) }
        } catch {
            Logger(subsystem: "app.bellboard", category: "ear").error("converting sound failed: \(Ear.kind(error), privacy: .public)")
        }
    }

    func finish() { feed.finish() }
}

extension AVAudioPCMBuffer {
    /// From 0 to 1.
    fileprivate var loudness: Double {
        guard let samples = floatChannelData?[0], frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(frameLength) { sum += samples[i] * samples[i] }
        let decibels = 10 * log10(max(sum / Float(frameLength), 1e-9))
        return Double(min(max((decibels + 55) / 55, 0), 1))
    }

    fileprivate func fill(from source: AVAudioPCMBuffer, with converter: AVAudioConverter) throws {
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
