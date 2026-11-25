import SwiftUI

/// Hands-free loop: listen, send on a pause, speak the reply, listen again.
struct VoiceModeView: View {
    @ObservedObject var session: ChatSession
    @EnvironmentObject var app: AppModel
    @ObservedObject var dictation = Dictation.shared
    @ObservedObject var speaker = Speaker.shared
    @Environment(\.dismiss) private var dismiss
    @State private var active = true
    @State private var pulse = false

    var state: String {
        if session.generating { return session.phase.isEmpty ? "Answering…" : session.phase }
        if speaker.speaking { return "Speaking — tap to interrupt" }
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
            dictation.onSilence = { text in session.send(text, speak: true) }
            speaker.onFinish = { if active { listen() } }
            listen()
        }
        .onDisappear { teardown() }
    }

    private func listen() { guard active, !session.generating else { return }; Task { await dictation.start() } }

    private func tap() {
        if speaker.speaking { speaker.stop(); listen() }
        else if session.generating { session.stop() }
        else if dictation.listening {
            let t = dictation.transcript
            dictation.stop()
            if !t.isEmpty { session.send(t, speak: true) }
        } else { listen() }
    }

    private func teardown() {
        active = false
        dictation.onSilence = nil; speaker.onFinish = nil
        dictation.stop(); speaker.stop()
    }

    private func close() { teardown(); dismiss() }
}
