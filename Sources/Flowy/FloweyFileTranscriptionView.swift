import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum FloweyFileTranscriptOutput {
    static func openPanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = "Choose a WAV"
        panel.prompt = "Transcribe"
        panel.allowedContentTypes = [.wav]
        panel.allowsOtherFileTypes = false
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canDownloadUbiquitousContents = false
        panel.canResolveUbiquitousConflicts = false
        return panel
    }

    static func savePanel(for name: String) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = "Export Transcript"
        panel.prompt = "Export"
        panel.allowedContentTypes = [.utf8PlainText]
        panel.allowsOtherFileTypes = false
        panel.nameFieldStringValue = (name as NSString).deletingPathExtension + "-transcript.txt"
        return panel
    }

    static func copy(_ text: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    static func export(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: [.withoutOverwriting])
    }
}

@MainActor
struct FloweyFileTranscriptionView: View {
    @ObservedObject var job: FloweyFileTranscription
    @State private var outputNotice: LocalizedStringKey?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FloweyDesign.Space.section) {
                FloweyDesign.SectionHeading(
                    title: "Transcribe a File",
                    detail: "Choose a mono or stereo PCM WAV (8–48 kHz, up to 10 minutes and 256 MB). Whisper transcribes it on this Mac without changing the audio file."
                )
                content
            }
            .padding(FloweyDesign.Space.section)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(FloweyDesign.canvas)
        .onDisappear { job.cancel() }
    }

    @ViewBuilder
    private var content: some View {
        switch job.state {
        case .idle:
            choose
        case .reading(let name, let percent):
            VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
                fileName(name)
                ProgressView(value: Double(percent), total: 100) { Text("Reading audio…") }
                cancel
            }
        case .transcribing(let name):
            VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
                fileName(name)
                ProgressView("Transcribing on this Mac…")
                cancel
            }
        case .cancelling(let name):
            VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
                fileName(name)
                ProgressView("Cancelling…")
            }
        case .cancelled(let name):
            VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
                fileName(name)
                FloweyDesign.StatusLabel(title: "Transcription cancelled", symbol: "xmark.circle")
                choose
            }
        case .failed(let name, let error):
            VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
                fileName(name)
                FloweyDesign.StatusLabel(title: "Couldn’t transcribe file", symbol: "exclamationmark.triangle", tone: .warning)
                Text(error.localizedDescription)
                    .font(FloweyDesign.TypeStyle.detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                choose
            }
        case .result(let name, let text):
            VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
                fileName(name)
                FloweyDesign.StatusLabel(title: "Transcript ready", symbol: "checkmark.circle", tone: .success)
                Text(verbatim: text)
                    .font(FloweyDesign.TypeStyle.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(FloweyDesign.Space.inset)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    FloweyDesign.Action(title: "Copy Transcript", prominent: true) {
                        outputNotice = FloweyFileTranscriptOutput.copy(text, to: .general)
                            ? "Transcript copied." : "Couldn’t copy the transcript."
                    }
                    FloweyDesign.Action(title: "Export Text…") {
                        export(text, name: name)
                    }
                }
                if let outputNotice {
                    Text(outputNotice)
                        .font(FloweyDesign.TypeStyle.detail)
                        .foregroundStyle(.secondary)
                }
                Button("Choose Another WAV…", action: pick)
                    .buttonStyle(.link)
            }
        }
    }

    private var choose: some View {
        FloweyDesign.Action(title: "Choose WAV…", prominent: true, perform: pick)
    }

    private var cancel: some View {
        FloweyDesign.Action(title: "Cancel", perform: job.cancel)
    }

    private func fileName(_ name: String) -> some View {
        Text(verbatim: name)
            .font(FloweyDesign.TypeStyle.compact)
            .lineLimit(2)
            .truncationMode(.middle)
            .textSelection(.enabled)
    }

    private func pick() {
        let panel = FloweyFileTranscriptOutput.openPanel()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        outputNotice = nil
        job.start(url)
    }

    private func export(_ text: String, name: String) {
        let panel = FloweyFileTranscriptOutput.savePanel(for: name)
        panel.message = "Choose a new text file. Existing files won’t be replaced."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try FloweyFileTranscriptOutput.export(text, to: url)
            outputNotice = "Transcript exported."
        } catch {
            outputNotice = "Couldn’t export the transcript. Choose a new, writable filename."
        }
    }
}
