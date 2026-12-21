import SwiftUI

@MainActor
struct LocalMeetingView: View {
    @ObservedObject var meeting: LocalMeeting
    @State private var consent = false

    var body: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.section) {
            FloweyDesign.SectionHeading(title: "Local meeting", detail:
                "Default microphone only • No system audio or speaker identification. Up to 10 minutes in memory. Leaving this window pauses capture. Closing discards everything.")
            controls
            Spacer(minLength: 0)
        }
        .padding(FloweyDesign.Space.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(FloweyDesign.canvas)
        .onDisappear { meeting.discard() }
    }

    @ViewBuilder private var controls: some View {
        switch meeting.phase {
        case .ready:
            Toggle("Everyone has agreed to microphone recording and local transcription.", isOn: $consent)
            Button("Start Microphone Recording") {
                meeting.start(consented: consent)
                consent = false
            }.buttonStyle(.borderedProminent).disabled(!consent)
        case .requesting:
            ProgressView("Checking microphone access…")
            discard
        case .recording, .paused:
            if meeting.phase == .recording {
                Label("Recording • Default microphone", systemImage: "record.circle.fill")
                    .font(.headline).foregroundStyle(.red)
            } else {
                Label("Paused • Microphone off", systemImage: "pause.circle")
                Text("Finish any dictation before resuming. Resume uses the current default microphone.")
            }
            HStack {
                if meeting.phase == .recording {
                    Button("Pause", action: meeting.suspend)
                } else {
                    Button("Resume") { meeting.start(consented: true) }
                }
                Button("End & Review") { meeting.end() }.buttonStyle(.borderedProminent)
                discard
            }
        case .reviewing:
            ProgressView("Microphone off • Transcribing locally…")
            discard
        case .cancelling:
            ProgressView("Discarding • Waiting for transcription to stop…")
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle")
            Button("Start Over", action: meeting.discard)
        case .transcript(let text):
            HStack {
                Text("Microphone transcript").font(.headline)
                Spacer()
                if meeting.summary == nil {
                    Button("Summarize Locally", action: meeting.summarize)
                }
                discard
            }
            ScrollView {
                VStack(alignment: .leading, spacing: FloweyDesign.Space.inset) {
                    if let summary = meeting.summary {
                        Text("Excerpts • Beginning, middle and end").font(.headline)
                        Text(verbatim: summary)
                        Divider()
                    }
                    Text(verbatim: text)
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var discard: some View {
        Button("Discard", role: .destructive, action: meeting.discard)
    }
}
