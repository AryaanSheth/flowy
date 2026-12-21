import AVFoundation
import Combine
import CoreAudio

struct MeetingDevice: Hashable, Identifiable {
    let device: AudioInputDevice
    let id: AudioDeviceID

    private static func property(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              size == MemoryLayout.size(ofValue: value) else { return nil }
        return value
    }

    static func eligible() -> [Self] {
        var seen = Set<AudioDeviceID>()
        return AudioDeviceManager.inputDevices().compactMap { device in
            guard !device.uid.isEmpty, let id = AudioDeviceManager.audioDeviceID(forUID: device.uid),
                  let transport = property(id, kAudioDevicePropertyTransportType),
                  transport == kAudioDeviceTransportTypeBuiltIn || transport == kAudioDeviceTransportTypeUSB,
                  seen.insert(id).inserted else { return nil }
            return Self(device: device, id: id)
        }
    }

}

struct MeetingPair: Equatable {
    let sources: [MeetingDevice]

    init?(_ first: MeetingDevice, _ second: MeetingDevice) {
        guard first.id != second.id, first.device.uid != second.device.uid,
              !first.device.uid.isEmpty, !second.device.uid.isEmpty else { return nil }
        sources = [first, second]
    }

    var labels: [String] {
        ["A · \(sources[0].device.name)", "B · \(sources[1].device.name)"]
    }
}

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
    private(set) var receivedFrames = false
    private let interruptionLock = NSLock()
    private var interrupted = false
    private var closed = false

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
            if frames > 0 { receivedFrames = true }
        } else {
            framesLeft = 0
        }
        if framesLeft == 0 {
            full = true
            limit()
        }
    }

    func recordInterruption() -> Bool {
        interruptionLock.lock()
        defer { interruptionLock.unlock() }
        guard !closed, !interrupted else { return false }
        interrupted = true
        return true
    }

    func closeAfterDrain() -> Bool {
        interruptionLock.lock()
        defer { interruptionLock.unlock() }
        closed = true
        return interrupted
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
    private(set) var pair: MeetingPair?
    private var transcripts = [String]()
    private let available: () -> Bool
    private let authorize: () async -> Bool
    private let makeInput: () throws -> MeetingInput
    private let devices: () -> [MeetingDevice]
    private let openDevice: (String) throws -> MeetingInput
    private let recognize: ([Float]) async throws -> String
    private var work: Task<Void, Never>?
    private var active: [(input: MeetingInput, segment: MeetingSegment)] = []
    private var audio = [[Float]]()
    private var timeout: Task<Void, Never>?
    private var started: ContinuousClock.Instant?
    private var remainingTime = Duration.seconds(FloweyFileAudio.maximumSeconds)
    private static let capacity = FloweyFileAudio.maximumSeconds * 16_000

    init(available: @escaping () -> Bool,
         authorize: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) },
         makeInput: @escaping () throws -> MeetingInput = { try AudioCapture(deviceUID: nil) },
         devices: @escaping () -> [MeetingDevice] = MeetingDevice.eligible,
         openDevice: @escaping (String) throws -> MeetingInput = { try AudioCapture(deviceUID: $0) },
         recognize: @escaping ([Float]) async throws -> String) {
        self.available = available
        self.authorize = authorize
        self.makeInput = makeInput
        self.devices = devices
        self.openDevice = openDevice
        self.recognize = recognize
    }

    func selectableMicrophones() -> [MeetingDevice] { devices() }

    @discardableResult
    func start(consented: Bool, pair selection: MeetingPair? = nil) -> Task<Void, Never>? {
        guard consented, phase == .ready || phase == .paused else { return nil }
        guard available() else {
            if phase == .ready { fail("Finish dictation and bring this window forward first.") }
            return nil
        }
        if phase == .ready {
            pair = selection
            remainingTime = .seconds(FloweyFileAudio.maximumSeconds / (pair == nil ? 1 : 2))
        } else if let selection, selection != pair {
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
                try self.beginInputs()
            } catch {
                self.fail(self.pair == nil
                    ? "Couldn’t start the microphone. Check the default input and try again."
                    : "Couldn’t start both microphones. Audio discarded. Check your selected inputs and try again.")
            }
        }
        work = task
        return task
    }

    private func beginInputs() throws {
        let inputs: [MeetingInput]
        if let pair {
            let current = devices()
            guard pair.sources.allSatisfy(current.contains) else { throw FlowyError.message("Input changed") }
            inputs = try pair.sources.map { try openDevice($0.device.uid) }
        } else {
            inputs = [try makeInput()]
        }
        if audio.isEmpty { audio = Array(repeating: [], count: inputs.count) }
        for (index, input) in inputs.enumerated() {
            let remaining = Self.capacity / inputs.count - audio[index].count
            active.append((input, try MeetingSegment(format: input.format, remaining: remaining)))
        }
        started = .now
        for (input, segment) in active {
            try input.start(onLevel: nil, interrupted: { [weak self, weak segment] in
                guard segment?.recordInterruption() == true else { return }
                DispatchQueue.main.async {
                    guard let self, let segment, self.active.contains(where: { $0.segment === segment }) else { return }
                    self.fail("Input changed. Audio discarded.")
                }
            }) { [weak self] buffer in
                segment.append(buffer) {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.active.contains(where: { $0.segment === segment }) else { return }
                        self.end()
                    }
                }
            }
        }
        phase = .recording
        let budget = remainingTime - (started?.duration(to: .now) ?? .zero)
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: budget) } catch { return }
            guard !Task.isCancelled else { return }
            self?.end()
        }
    }

    @discardableResult
    private func stopInput() -> Bool {
        timeout?.cancel()
        timeout = nil
        for track in active { track.input.stop() }
        var interrupted = false
        for track in active {
            if track.segment.closeAfterDrain() { interrupted = true }
        }
        if let started { remainingTime -= started.duration(to: .now) }
        started = nil
        active = []
        return interrupted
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
        guard !active.isEmpty else { return }
        let segments = active.map(\.segment)
        guard !stopInput() else {
            fail("Input changed. Audio discarded.")
            return
        }
        if segments.count == 2, segments[0].receivedFrames != segments[1].receivedFrames {
            fail("One microphone sent no audio. Recording discarded. Check both inputs and try again.")
            return
        }
        do {
            let limit = Self.capacity / segments.count
            for (index, segment) in segments.enumerated() {
                let chunk = try segment.samples.finish()
                let remaining = limit - audio[index].count
                audio[index].append(contentsOf: chunk.prefix(remaining))
            }
            phase = .paused
            if segments.contains(where: \.full) || audio.contains(where: { $0.count == limit }) || remainingTime <= .zero {
                end()
            }
        } catch {
            fail("Audio input failed. Recording discarded.")
        }
    }

    @discardableResult
    func end() -> Task<Void, Never>? {
        if phase == .recording { suspend() }
        guard phase == .paused else { return nil }
        guard audio.contains(where: { !$0.isEmpty }) else { fail("No audible input. Check your microphone."); return nil }
        phase = .reviewing
        let task = Task { [weak self, audio, recognize] in
            defer {
                self?.work = nil
                if Task.isCancelled { self?.phase = .ready }
            }
            do {
                var results = [String]()
                for track in audio {
                    try Task.checkCancellation()
                    let text = track.isEmpty ? "" : try await recognize(track)
                    try Task.checkCancellation()
                    results.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                guard results.contains(where: { !$0.isEmpty }) else { self?.fail("No speech transcribed."); return }
                guard let self else { return }
                self.transcripts = results
                self.phase = .transcript(self.labelled(results))
            } catch {
                if !Task.isCancelled { self?.fail("Local transcription failed. Audio discarded.") }
            }
        }
        audio = []
        work = task
        return task
    }

    private func labelled(_ results: [String]) -> String {
        guard let pair else { return results[0] }
        return zip(pair.labels, results).map { label, text in
            label + "\n" + (text.isEmpty ? "No speech transcribed." : text)
        }.joined(separator: "\n\n")
    }

    func summarize() {
        guard case .transcript = phase else { return }
        summary = labelled(transcripts.map(Self.excerpts))
    }

    private static func excerpts(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var sentences = [String]()
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence { sentences.append(sentence.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let excerpts = sentences.isEmpty ? [text] : sentences
        let indices = excerpts.count <= 3 ? Array(excerpts.indices) : [0, excerpts.count / 2, excerpts.count - 1]
        return indices.map {
            let line = excerpts[$0]
            return "• " + String(line.prefix(240)) + (line.count > 240 ? "…" : "")
        }.joined(separator: "\n")
    }

    func discard() {
        stopInput()
        work?.cancel()
        audio = []
        transcripts = []
        pair = nil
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
