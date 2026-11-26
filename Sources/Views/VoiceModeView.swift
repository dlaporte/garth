import SwiftUI

/// Hands-free conversation: the reply is spoken sentence by sentence as it is written, and the microphone stays open
/// (with echo cancellation) so the user can simply start talking to interrupt.
struct VoiceModeView: View {
    @ObservedObject var session: ChatSession
    @EnvironmentObject var app: AppModel
    @ObservedObject var dictation = Dictation.shared
    @ObservedObject var speaker = Speaker.shared
    @Environment(\.dismiss) private var dismiss
    @State private var active = true
    @State private var pulse = false
    @State private var interrupted = false

    var state: String {
        if dictation.mediaHold && !session.generating { return "Music is playing — tap to talk" }
        if session.generating { return session.phase.isEmpty ? "Answering…" : session.phase }
        if dictation.listening && interrupted && !dictation.transcript.isEmpty { return dictation.transcript }
        if speaker.speaking { return dictation.echoActive ? "Speaking — just talk to interrupt" : "Speaking — tap to interrupt" }
        if dictation.listening { return dictation.transcript.isEmpty ? "Listening…" : dictation.transcript }
        return dictation.error ?? "Tap to talk"
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.03, green: 0.13, blue: 0.14), .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 28) {
                HStack { Spacer(); Button { close() } label: { Image(systemName: "xmark").font(.title3.bold()).foregroundStyle(.white.opacity(0.8)).padding(12).background(.white.opacity(0.12), in: Circle()) }.accessibilityLabel("Close voice mode") }
                Spacer()
                ZStack {
                    Circle().fill(Theme.accent.opacity(0.18)).frame(width: 250, height: 250)
                        .scaleEffect(1 + CGFloat(dictation.level) * 0.5 + (speaker.speaking || session.generating ? (pulse ? 0.12 : 0) : 0))
                    Circle().fill(Theme.gradient).frame(width: 170, height: 170)
                        .scaleEffect(1 + CGFloat(dictation.level) * 0.2)
                    Image(systemName: session.generating ? "ellipsis" : speaker.speaking ? "speaker.wave.3.fill" : "mic.fill")
                        .font(.system(size: 54, weight: .semibold)).foregroundStyle(.white)
                        .symbolEffect(.variableColor.iterative, isActive: session.generating)
                }
                .animation(.easeOut(duration: 0.12), value: dictation.level)
                .onTapGesture { tap() }
                Text(state).font(.title3).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.9)).lineLimit(5).padding(.horizontal, 28).frame(minHeight: 90, alignment: .top)
                if let last = session.messages.last(where: { $0.role == .assistant && !$0.content.isEmpty }), !dictation.listening {
                    ScrollView { Text(Speaker.plain(last.content)).font(.callout).foregroundStyle(.white.opacity(0.6)).padding(.horizontal, 28) }.frame(maxHeight: 160)
                }
                Spacer()
            }.padding()
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever()) { pulse = true }
            dictation.echoCancel = true; dictation.silenceSeconds = 1.2
            speaker.manageSession = false
            dictation.onSilence = { text in submit(text) }
            speaker.onFinish = { if active { listen() } }
            listen()
        }
        .onChange(of: dictation.transcript) { _, t in
            // barge-in: the user started talking over the reply
            guard dictation.listening, !interrupted, speaker.speaking || session.generating,
                  t.split(separator: " ").count >= 2 else { return }
            interrupted = true
            speaker.stop(); session.stop()
        }
        .onDisappear { teardown() }
    }

    private func listen() {
        guard active, !dictation.listening, !dictation.mediaHold else { return }
        // without echo cancellation the microphone would hear the reply, so wait until it is quiet
        if !dictation.echoActive && (session.generating || speaker.speaking) { return }
        Task { await dictation.start() }
    }

    /// Called when the user pauses. Sends what they said and keeps listening for an interruption.
    private func submit(_ text: String) {
        let busy = speaker.speaking || session.generating
        if busy && !interrupted { listen(); return }          // stray noise picked up during the reply
        interrupted = false
        Task {
            for _ in 0..<40 where session.generating { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard active else { return }
            dictation.mediaHold = false
            session.send(text, speak: true)
            listen()
        }
    }

    private func tap() {
        if dictation.mediaHold { dictation.mediaHold = false; listen(); return }
        if speaker.speaking { speaker.stop(); listen() }
        else if session.generating { session.stop() }
        else if dictation.listening {
            let t = dictation.transcript
            dictation.stop()
            if !t.isEmpty { interrupted = true; submit(t) } else { listen() }
        } else { listen() }
    }

    private func teardown() {
        active = false
        dictation.onSilence = nil; speaker.onFinish = nil
        dictation.stop(); speaker.stop()
        dictation.echoCancel = false; dictation.silenceSeconds = 1.8; speaker.manageSession = true; dictation.mediaHold = false
    }

    private func close() { teardown(); dismiss() }
}
