import AVFoundation
import WhisperKit

@MainActor
final class WhisperRecorder {
    private var capture: AudioCapture?
    private var samples: WhisperSamples?
    private var loadTask: Task<WhisperKit, Error>?
    private var loadedModelName = ""
    private var generation = 0
    private var transcription: Task<Void, Never>?
    private var completion: ((Result<String, Error>) -> Void)?

    func warmUp(model: String) {
        guard completion == nil, loadTask == nil || loadedModelName != model else { return }
        loadTask?.cancel()
        loadedModelName = model
        loadTask = Task { [weak self] in
            do {
                return try await WhisperKit(WhisperKitConfig(model: model))
            } catch {
                if !Task.isCancelled, self?.loadedModelName == model { self?.loadTask = nil }
                throw error
            }
        }
    }

    func start(
        deviceUID: String?,
        model: String,
        onLevel: ((Double) -> Void)? = nil,
        completion: @escaping (Result<String, Error>) -> Void
    ) throws {
        guard self.completion == nil else { throw FlowyError.message("Recording already active") }
        let input = try AudioCapture(deviceUID: deviceUID)
        let audio = try WhisperSamples(format: input.format)
        generation &+= 1
        let id = generation
        try input.start(onLevel: onLevel, interrupted: { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.generation == id, self.capture != nil else { return }
                self.deliver(.failure(FlowyError.message("Microphone configuration changed")), generation: id)
            }
        }, append: audio.append)
        warmUp(model: model)
        capture = input
        samples = audio
        self.completion = completion
    }

    func stop() {
        guard let capture, let samples else { return }
        capture.stop()
        self.capture = nil
        self.samples = nil
        let id = generation
        let model = loadTask
        transcription = Task { [weak self] in
            guard self?.generation == id, !Task.isCancelled else { return }
            do {
                let audio = try samples.finish()
                guard !audio.isEmpty else {
                    self?.deliver(.success(""), generation: id)
                    return
                }
                guard let model else { throw FlowyError.message("Whisper model failed to load. Try again.") }
                let whisper = try await model.value
                guard self?.generation == id, !Task.isCancelled else { return }
                let results = try await whisper.transcribe(audioArray: audio)
                try Task.checkCancellation()
                self?.deliver(.success(results.map(\.text).joined(separator: " ")), generation: id)
            } catch {
                self?.deliver(.failure(error), generation: id)
            }
        }
    }

    func cancel() {
        generation &+= 1
        if let transcription {
            transcription.cancel()
            loadTask?.cancel()
            loadTask = nil
        }
        transcription = nil
        capture?.stop()
        capture = nil
        samples = nil
        completion = nil
    }

    private func deliver(_ result: Result<String, Error>, generation id: Int) {
        guard generation == id, let callback = completion else { return }
        transcription = nil
        cancel()
        callback(result)
    }
}

final class WhisperSamples {
    private let converter: AVAudioConverter
    private var samples = [Float]()
    private var failure: Error?

    init(format: AVAudioFormat) throws {
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw FlowyError.message("Cannot convert microphone audio for Whisper")
        }
        self.converter = converter
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard failure == nil, buffer.frameLength > 0 else { return }
        do {
            guard buffer.format == converter.inputFormat else {
                throw FlowyError.message("Microphone format changed")
            }
            try convert(buffer)
        } catch {
            failure = error
        }
    }

    func finish() throws -> [Float] {
        if let failure { throw failure }
        try convert(nil)
        guard samples.allSatisfy(\.isFinite) else { throw FlowyError.message("Invalid microphone samples") }
        return samples.contains(where: { $0 != 0 }) ? samples : []
    }

    private func convert(_ buffer: AVAudioPCMBuffer?) throws {
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 4096) else {
            throw FlowyError.message("Cannot allocate Whisper audio buffer")
        }
        var pending = buffer
        var error: NSError?
        while true {
            output.frameLength = 0
            let status = converter.convert(to: output, error: &error) { _, status in
                guard let input = pending else {
                    status.pointee = buffer == nil ? .endOfStream : .noDataNow
                    return nil
                }
                pending = nil
                status.pointee = .haveData
                return input
            }
            if let error { throw error }
            guard status != .error, let channel = output.floatChannelData,
                  status != .haveData || output.frameLength > 0 else {
                throw FlowyError.message("Whisper audio conversion failed")
            }
            samples.append(contentsOf: UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
            if status != .haveData { return }
        }
    }
}
