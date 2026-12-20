import AudioToolbox
import AVFoundation
import Foundation

struct AudioInputDevice: Identifiable, Hashable {
    let uid: String
    let name: String

    var id: String { uid }
}

enum AudioDeviceManager {
    static func inputDevices() -> [AudioInputDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInMicrophone, .externalUnknown],
            mediaType: .audio,
            position: .unspecified
        )
        .devices
            .map { AudioInputDevice(uid: $0.uniqueID, name: $0.localizedName) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID = uid as CFString
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)

        let status = withUnsafePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                uidPointer,
                &size,
                &deviceID
            )
        }

        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }
}

final class AudioCapture {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var closed = false
    private var lastLevel: TimeInterval = 0
    private var observer: NSObjectProtocol?
    let format: AVAudioFormat

    init(deviceUID: String?) throws {
        let input = engine.inputNode
        if let uid = deviceUID, !uid.isEmpty {
            guard var id = AudioDeviceManager.audioDeviceID(forUID: uid),
                  let unit = input.audioUnit,
                  AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else {
                throw FlowyError.message("Selected microphone is unavailable")
            }
        }
        format = input.outputFormat(forBus: 0)
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0,
              !format.isInterleaved, format.commonFormat == .pcmFormatFloat32 else {
            throw FlowyError.message("No supported microphone input format is available")
        }
    }

    func start(onLevel: ((Double) -> Void)?, interrupted: @escaping () -> Void,
               append: @escaping (AVAudioPCMBuffer) -> Void) throws {
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: nil) { _ in interrupted() }
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard !self.closed else { return }
            guard buffer.format == self.format else {
                self.closed = true
                interrupted()
                return
            }
            append(buffer)
            if let onLevel, SpeechRecorder.shouldEmitLevel(
                now: ProcessInfo.processInfo.systemUptime, lastSentAt: &self.lastLevel
            ) {
                onLevel(SpeechRecorder.normalizedLevel(from: buffer))
            }
        }
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        guard let observer else { return }
        NotificationCenter.default.removeObserver(observer)
        self.observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock()
        closed = true
        lock.unlock()
    }
}
