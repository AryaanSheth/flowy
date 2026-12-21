import AVFoundation
import Combine

protocol MeetingInput: AnyObject {
    var format: AVAudioFormat { get }
    func start(onLevel: ((Double) -> Void)?, interrupted: @escaping () -> Void,
               append: @escaping (AVAudioPCMBuffer) -> Void) throws
    func stop()
}

extension AudioCapture: MeetingInput {}

// Only the serialized audio tap writes. AudioCapture.stop() drains its lock
// before the main actor reads the finished segment.
private final class MeetingSegment {
    let samples: WhisperSamples
    var framesLeft: Int
    var full = false

    init(format: AVAudioFormat, remaining: Int) throws {
        guard (8_000...192_000).contains(format.sampleRate) else {
            throw FlowyError.message("Unsupported input rate")
        }
        samples = try WhisperSamples(format: format)
        framesLeft = Int(Double(remaining) * format.sampleRate / 16_000)
    }

    func append(_ buffer: AVAudioPCMBuffer, limit: () -> Void) {
        guard !full else { return }
        let frames = Int(buffer.frameLength)
        if frames <= framesLeft {
            samples.append(buffer)
            framesLeft -= frames
        } else {
            framesLeft = 0
        }
        if framesLeft == 0 {
            full = true
            limit()
        }
    }
}

@MainActor
final class LocalMeeting: ObservableObject {
    enum Phase: Equatable {
        case ready, requesting, recording, paused, reviewing, cancelling
        case transcript(String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .ready
    @Published private(set) var summary: String?
    private let available: () -> Bool
    private let authorize: () async -> Bool
    private let makeInput: () throws -> MeetingInput
    private let recognize: ([Float]) async throws -> String
    private var work: Task<Void, Never>?
    private var active: (MeetingInput, MeetingSegment)?
    private var audio = [Float]()
    private var timeout: Task<Void, Never>?
    private var started: ContinuousClock.Instant?
    private var remainingTime = Duration.seconds(FloweyFileAudio.maximumSeconds)
    private static let capacity = FloweyFileAudio.maximumSeconds * 16_000

    init(available: @escaping () -> Bool,
         authorize: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) },
         makeInput: @escaping () throws -> MeetingInput = { try AudioCapture(deviceUID: nil) },
         recognize: @escaping ([Float]) async throws -> String) {
        self.available = available
        self.authorize = authorize
        self.makeInput = makeInput
        self.recognize = recognize
    }

    @discardableResult
    func start(consented: Bool) -> Task<Void, Never>? {
        guard consented, phase == .ready || phase == .paused else { return nil }
        guard available() else {
            if phase == .ready { fail("Finish dictation and bring this window forward first.") }
            return nil
        }
        phase = .requesting
        let task = Task { [weak self, authorize] in
            guard !Task.isCancelled else { return }
            let allowed = await authorize()
            guard !Task.isCancelled, let self else { return }
            self.work = nil
            guard allowed else {
                self.fail("Allow microphone access in System Settings, then start again.")
                return
            }
            guard self.available() else { self.suspend(); return }
            do {
                let input = try self.makeInput()
                let segment = try MeetingSegment(format: input.format, remaining: Self.capacity - self.audio.count)
                self.active = (input, segment)
                self.phase = .recording
                self.started = .now
                let interrupt = { [weak self, weak segment] in
                    DispatchQueue.main.async {
                        guard let self, let segment, self.active?.1 === segment else { return }
                        self.fail("Microphone changed. Audio discarded.")
                    }
                }
                try input.start(onLevel: nil, interrupted: interrupt) { [weak self] buffer in
                    segment.append(buffer) {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.active?.1 === segment else { return }
                            self.end()
                        }
                    }
                }
                self.timeout = Task { [weak self, remainingTime = self.remainingTime] in
                    do { try await Task.sleep(for: remainingTime) } catch { return }
                    guard let self, self.active?.1 === segment else { return }
                    self.end()
                }
            } catch {
                self.fail("Couldn’t start the microphone. Check the default input and try again.")
            }
        }
        work = task
        return task
    }

    private func stopInput() {
        timeout?.cancel()
        timeout = nil
        active?.0.stop()
        if let started { remainingTime -= started.duration(to: .now) }
        started = nil
        active = nil
    }

    private func fail(_ reason: String) {
        stopInput()
        audio = []
        phase = .failed(reason)
    }

    func suspend() {
        if phase == .requesting {
            work?.cancel()
            work = nil
            phase = audio.isEmpty ? .ready : .paused
            return
        }
        guard let (_, segment) = active else { return }
        stopInput()
        do {
            let chunk = try segment.samples.finish()
            audio.append(contentsOf: chunk.prefix(Self.capacity - audio.count))
            phase = .paused
            if segment.full || audio.count == Self.capacity || remainingTime <= .zero { end() }
        } catch {
            fail("Audio input failed. Recording discarded.")
        }
    }

    @discardableResult
    func end() -> Task<Void, Never>? {
        if phase == .recording { suspend() }
        guard phase == .paused else { return nil }
        guard !audio.isEmpty else { fail("No audible input. Check your microphone."); return nil }
        phase = .reviewing
        let task = Task { [weak self, audio, recognize] in
            defer {
                self?.work = nil
                if Task.isCancelled { self?.phase = .ready }
            }
            do {
                try Task.checkCancellation()
                let text = try await recognize(audio).trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                guard !text.isEmpty else { self?.fail("No speech transcribed."); return }
                self?.phase = .transcript(text)
            } catch {
                if !Task.isCancelled { self?.fail("Local transcription failed. Audio discarded.") }
            }
        }
        audio = []
        work = task
        return task
    }

    func summarize() {
        guard case .transcript(let text) = phase else { return }
        var sentences = [String]()
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence { sentences.append(sentence.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let excerpts = sentences.isEmpty ? [text] : sentences
        let indices = excerpts.count <= 3 ? Array(excerpts.indices) : [0, excerpts.count / 2, excerpts.count - 1]
        summary = indices.map {
            let line = excerpts[$0]
            return "• " + String(line.prefix(240)) + (line.count > 240 ? "…" : "")
        }.joined(separator: "\n")
    }

    func discard() {
        stopInput()
        work?.cancel()
        audio = []
        summary = nil
        remainingTime = .seconds(FloweyFileAudio.maximumSeconds)
        if phase == .reviewing || phase == .cancelling {
            phase = .cancelling
        } else {
            work = nil
            phase = .ready
        }
    }
}
