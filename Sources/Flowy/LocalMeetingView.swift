import SwiftUI

@MainActor
struct LocalMeetingView: View {
    @ObservedObject var meeting: LocalMeeting
    @State private var consent = false
    @State private var paired = false
    @State private var microphones: [MeetingDevice] = []
    @State private var first: UInt32?
    @State private var second: UInt32?

    private var selectedPair: MeetingPair? {
        guard paired,
              let a = microphones.first(where: { $0.id == first }),
              let b = microphones.first(where: { $0.id == second }) else { return nil }
        return MeetingPair(a, b)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.section) {
            FloweyDesign.SectionHeading(title: "Local meeting", detail:
                "Microphones only. Leaving this window pauses capture. Closing discards everything.")
            controls
            if meeting.phase != .ready { Spacer(minLength: 0) }
        }
        .padding(FloweyDesign.Space.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tidalWorkspace()
        .onDisappear { meeting.discard() }
    }

    @ViewBuilder private var controls: some View {
        switch meeting.phase {
        case .ready:
            microphoneChoice
        case .requesting:
            ProgressView("Checking microphone access…")
            discard
        case .recording, .paused:
            if meeting.phase == .recording {
                Label(meeting.pair == nil ? "Recording · Default microphone" : "Recording · Two microphones",
                      systemImage: "record.circle.fill")
                    .font(.headline).foregroundStyle(.red)
            } else {
                Label("Paused • Microphone off", systemImage: "pause.circle")
                Text(meeting.pair == nil
                     ? "Finish any dictation before resuming. Resume uses the current default microphone."
                     : "Finish any dictation before resuming. Resume requires the same two microphones.")
            }
            if let pair = meeting.pair {
                ForEach(pair.labels, id: \.self) { Text(verbatim: $0) }
            }
            HStack {
                if meeting.phase == .recording {
                    Button("Pause", action: meeting.suspend)
                } else {
                    Button("Resume") { meeting.start(consented: true) }
                }
                Button("End & Review") { meeting.end() }
                    .buttonStyle(.borderedProminent)
                    .tint(FloweyDesign.Instrument.action)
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
                Text(meeting.pair == nil ? "Microphone transcript" : "Transcripts by microphone").font(.headline)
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

    private var microphoneChoice: some View {
        VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
            ScrollView {
                VStack(alignment: .leading, spacing: FloweyDesign.Space.related) {
                    Toggle("Use two microphones", isOn: $paired)
                        .onChange(of: paired) { usePair in
                            if usePair { refreshMicrophones() }
                            consent = false
                        }
                    if paired {
                        Text("Choose two different built-in or USB microphones. Up to 5 minutes per input. Labels identify microphones, not speakers.")
                        if microphones.count < 2 {
                            Text("Connect a second microphone, then refresh the list.")
                        } else {
                            microphonePicker("Microphone A", selection: $first)
                            microphonePicker("Microphone B", selection: $second)
                        }
                        Button("Refresh Microphones", action: refreshMicrophones)
                    } else {
                        Text("Uses the current default microphone. Up to 10 minutes in memory.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Toggle("Everyone has agreed to microphone recording and local transcription.", isOn: $consent)
                .fixedSize(horizontal: false, vertical: true)
            Button(paired ? "Start Two-Microphone Recording" : "Start Microphone Recording") {
                let pair = selectedPair
                guard !paired || pair != nil else { return }
                meeting.start(consented: consent, pair: pair)
                consent = false
            }
            .buttonStyle(.borderedProminent)
            .tint(FloweyDesign.Instrument.action)
            .disabled(!consent || (paired && selectedPair == nil))
        }
        .onChange(of: first) { _ in consent = false }
        .onChange(of: second) { _ in consent = false }
    }

    private func microphonePicker(_ title: String, selection: Binding<UInt32?>) -> some View {
        ValueMenu(title: title, selection: selection,
                  value: microphones.first { $0.id == selection.wrappedValue }?.device.name ?? "Choose Microphone") {
            Text("Choose Microphone").tag(nil as UInt32?)
            ForEach(microphones) { microphone in
                Text(verbatim: microphone.device.name).tag(Optional(microphone.id))
            }
        }
    }

    private func refreshMicrophones() {
        microphones = meeting.selectableMicrophones()
        first = nil
        second = nil
        consent = false
    }

    private var discard: some View {
        Button("Discard", role: .destructive, action: meeting.discard)
    }
}
