import AVFoundation
import Combine
import Foundation
import WhisperKit

enum FloweyFileTranscriptionError: LocalizedError, Equatable {
    case unsupported, unreadable, tooLarge, tooLong, noAudio
    case modelNotReady, inferenceFailed, noTranscript

    var errorDescription: String? {
        switch self {
        case .unsupported: return "Choose a mono or stereo PCM WAV at 8–48 kHz."
        case .unreadable: return "Couldn’t read this WAV. Make sure it’s complete and available on this Mac."
        case .tooLarge: return "This WAV exceeds 256 MB. Choose a smaller copy."
        case .tooLong: return "This WAV is longer than 10 minutes. Choose a shorter copy."
        case .noAudio: return "This WAV is empty or silent. Choose a file with speech."
        case .modelNotReady: return "No local Whisper model is ready. Prepare one before trying again."
        case .inferenceFailed: return "Local transcription failed. Try again or choose another WAV."
        case .noTranscript: return "No speech was transcribed. Try a WAV with clearer speech."
        }
    }
}

enum FloweyFileAudio {
    static let maximumBytes = 256_000_000
    static let maximumSeconds = 600

    static func read(
        _ url: URL,
        progress: (Int) async -> Void
    ) async throws -> [Float] {
        guard url.isFileURL, url.pathExtension.lowercased() == "wav" else {
            throw FloweyFileTranscriptionError.unsupported
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try Task.checkCancellation()
            var source = url
            source.removeAllCachedResourceValues()
            let values = try source.resourceValues(forKeys: [
                .isRegularFileKey, .fileSizeKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
            ])
            guard values.isRegularFile == true, let size = values.fileSize,
                  values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current else {
                throw FloweyFileTranscriptionError.unreadable
            }
            guard size <= maximumBytes else { throw FloweyFileTranscriptionError.tooLarge }
            try checkHeader(url, size: size)
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            guard file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM,
                  (1...2).contains(format.channelCount),
                  (8_000...48_000).contains(format.sampleRate) else {
                throw FloweyFileTranscriptionError.unsupported
            }
            let length = file.length
            guard length > 0 else { throw FloweyFileTranscriptionError.noAudio }
            guard Double(length) <= Double(maximumSeconds) * format.sampleRate else {
                throw FloweyFileTranscriptionError.tooLong
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
                throw FloweyFileTranscriptionError.unreadable
            }
            let downmix: AVAudioPCMBuffer?
            if format.channelCount == 2 {
                guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate,
                                               channels: 1, interleaved: false),
                      let mixed = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameCapacity) else {
                    throw FloweyFileTranscriptionError.unreadable
                }
                downmix = mixed
            } else {
                downmix = nil
            }
            let samples = try WhisperSamples(format: downmix?.format ?? format)
            var read: AVAudioFramePosition = 0
            var reported = 0
            while read < length {
                try Task.checkCancellation()
                let chunk = AVAudioFrameCount(min(Int64(buffer.frameCapacity), length - read))
                try file.read(into: buffer, frameCount: chunk)
                guard buffer.frameLength > 0 else { throw FloweyFileTranscriptionError.unreadable }
                if let downmix {
                    // AVAudioFile decodes to planar float. Mix before the shared resampler,
                    // whose default stereo-to-mono conversion selects one channel.
                    guard let input = buffer.floatChannelData, let output = downmix.floatChannelData else {
                        throw FloweyFileTranscriptionError.unreadable
                    }
                    downmix.frameLength = buffer.frameLength
                    for frame in 0..<Int(buffer.frameLength) {
                        output[0][frame] = 0.5 * input[0][frame] + 0.5 * input[1][frame]
                    }
                    samples.append(downmix)
                } else {
                    samples.append(buffer)
                }
                read += Int64(buffer.frameLength)
                let percent = Int(read * 100 / length)
                if percent >= reported + 5 || percent == 100 {
                    reported = percent
                    await progress(percent)
                }
            }
            try Task.checkCancellation()
            let audio = try samples.finish()
            guard !audio.isEmpty else { throw FloweyFileTranscriptionError.noAudio }
            return audio
        } catch let error as FloweyFileTranscriptionError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw FloweyFileTranscriptionError.unreadable
        }
    }

    private static func checkHeader(_ url: URL, size: Int) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 12), header.count == 12,
              header.prefix(4).elementsEqual("RIFF".utf8),
              header.suffix(4).elementsEqual("WAVE".utf8) else {
            throw FloweyFileTranscriptionError.unsupported
        }
        let declaredSize = header[4..<8].enumerated().reduce(0) { size, byte in
            size | (Int(byte.element) << (byte.offset * 8))
        }
        guard declaredSize >= 4, declaredSize <= size - 8 else {
            throw FloweyFileTranscriptionError.unreadable
        }
    }
}

@MainActor
final class FloweyFileTranscription: ObservableObject {
    enum State: Equatable {
        case idle
        case reading(name: String, percent: Int)
        case transcribing(name: String)
        case cancelling(name: String)
        case cancelled(name: String)
        case failed(name: String, error: FloweyFileTranscriptionError)
        case result(name: String, text: String)
    }

    @Published private(set) var state: State = .idle
    private var job: Task<Void, Never>?
    private let recognize: @MainActor ([Float]) async throws -> String

    convenience init(preparedWhisper: @escaping @MainActor () -> WhisperKit?) {
        self.init(recognize: { audio in
            guard let whisper = preparedWhisper(), whisper.modelState == .loaded, whisper.tokenizer != nil else {
                throw FloweyFileTranscriptionError.modelNotReady
            }
            let result = try await whisper.transcribe(audioArray: audio)
            return result.map(\.text).joined(separator: " ")
        })
    }

    init(recognize: @escaping @MainActor ([Float]) async throws -> String) {
        self.recognize = recognize
    }

    deinit {
        job?.cancel()
    }

    @discardableResult
    func start(_ url: URL) -> Task<Void, Never>? {
        guard job == nil else { return nil }
        let name = url.lastPathComponent
        state = .reading(name: name, percent: 0)
        let job = Task { [weak self, recognize] in
            defer { self?.job = nil }
            do {
                let audio = try await FloweyFileAudio.read(url) { percent in
                    await MainActor.run { [weak self] in
                        guard case .reading = self?.state else { return }
                        self?.state = .reading(name: name, percent: percent)
                    }
                }
                try Task.checkCancellation()
                self?.state = .transcribing(name: name)
                let text = try await recognize(audio).trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                guard !text.isEmpty else { throw FloweyFileTranscriptionError.noTranscript }
                self?.state = .result(name: name, text: text)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    self?.state = .cancelled(name: name)
                } else {
                    self?.state = .failed(name: name, error: error as? FloweyFileTranscriptionError ?? .inferenceFailed)
                }
            }
        }
        self.job = job
        return job
    }

    func cancel() {
        switch state {
        case .reading(let name, _), .transcribing(let name):
            job?.cancel()
            state = .cancelling(name: name)
        default:
            break
        }
    }
}
