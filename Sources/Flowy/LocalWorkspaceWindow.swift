import AppKit
import SwiftUI

@MainActor
final class LocalWorkspaceWindow: NSObject, NSWindowDelegate {
    private let idle: () -> Bool
    private var window: NSWindow?
    private var loading: Task<Void, Never>?
    private var file: FloweyFileTranscription?
    private var meeting: LocalMeeting?

    init(idle: @escaping () -> Bool) { self.idle = idle }

    func show() {
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 440),
                                 styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            panel.title = "Local Transcription"
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.titlebarAppearsTransparent = true
            panel.backgroundColor = NSColor(FloweyDesign.Instrument(scheme: .dark, contrast: .standard).paper)
            panel.contentMinSize = NSSize(width: 440, height: 360)
            panel.isReleasedWhenClosed = false
            panel.isRestorable = false
            panel.delegate = self
            panel.center()
            window = panel
            setup()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func setup(failed: Bool = false) {
        window?.contentView = NSHostingView(rootView: LocalModelChoice(failed: failed) { [weak self] meeting in
            self?.pickModel(forMeeting: meeting)
        })
    }

    private func pickModel(forMeeting: Bool) {
        guard let window, loading == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a prepared multilingual WhisperKit folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canDownloadUbiquitousContents = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let folder = panel.url, self.window === window else { return }
        window.contentView = NSHostingView(rootView: VStack {
            ProgressView("Preparing local model…")
            Button("Cancel") { [weak self] in self?.close() }
        })
        loading = Task { [weak self, weak window] in
            defer { if !Task.isCancelled { self?.loading = nil } }
            do {
                let kit = try await LocalWorkspaceModel.prepare(folder: folder)
                guard !Task.isCancelled, let self, let window, self.window === window else { return }
                if forMeeting {
                    let meeting = LocalMeeting(available: { [weak window, weak self] in
                        window?.isKeyWindow == true && window?.occlusionState.contains(.visible) == true && self?.idle() == true
                    }, recognize: { audio in
                        let results = try await kit.transcribe(audioArray: audio)
                        return results.map(\.text).joined(separator: " ")
                    })
                    self.meeting = meeting
                    window.contentView = NSHostingView(rootView: LocalMeetingView(meeting: meeting))
                } else {
                    let job = FloweyFileTranscription(preparedWhisper: { kit })
                    self.file = job
                    window.contentView = NSHostingView(rootView: FloweyFileTranscriptionView(job: job))
                }
            } catch {
                if !Task.isCancelled { self?.setup(failed: true) }
            }
        }
    }

    func pauseMeeting() { meeting?.suspend() }

    func windowDidResignKey(_ notification: Notification) {
        if meeting?.phase == .recording { pauseMeeting() }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) != true { pauseMeeting() }
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        loading?.cancel()
        loading = nil
        file?.cancel()
        file = nil
        meeting?.discard()
        meeting = nil
        window?.contentView = nil
        window = nil
    }
}

struct LocalModelChoice: View {
    let failed: Bool
    let choose: (Bool) -> Void

    var body: some View {
        ScrollView {
            FloweyDesign.TidalWave().frame(height: 104)
            VStack(alignment: .leading, spacing: FloweyDesign.Space.inset) {
                Text("Transcribe on this Mac").font(FloweyDesign.TypeStyle.title).accessibilityAddTraits(.isHeader)
                Text("Choose a trusted multilingual WhisperKit folder. Flowy uses it only in this window. Nothing is downloaded or shared with dictation.")
                    .fixedSize(horizontal: false, vertical: true)
                if failed {
                    Label("Model unavailable. Check the files and choose a compatible folder.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { choices }.fixedSize()
                    VStack(alignment: .leading) { choices }
                }
                Text("Required: AudioEncoder, TextDecoder and MelSpectrogram (.mlmodelc), plus matching tokenizer.json and tokenizer_config.json.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, FloweyDesign.Space.section)
            .padding(.bottom, FloweyDesign.Space.section)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tidalWorkspace()
    }

    @ViewBuilder private var choices: some View {
        Button("Choose Model for WAV…") { choose(false) }
            .buttonStyle(.borderedProminent)
            .tint(FloweyDesign.Instrument.action)
        Button("Choose Model for Meeting…") { choose(true) }
    }
}

extension View {
    func tidalWorkspace() -> some View {
        modifier(WorkspaceSurfaceStyle())
    }
}

private struct WorkspaceSurfaceStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let ink = FloweyDesign.Instrument(scheme: scheme, contrast: contrast)
        content.background(ink.paper)
    }
}
