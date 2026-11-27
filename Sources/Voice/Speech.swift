import Foundation
import AVFoundation
import Speech
import SwiftUI

/// Speaks replies with the system voices (fully on device).
@MainActor
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    @Published var speaking = false
    private let synth = AVSpeechSynthesizer()
    var onFinish: (() -> Void)?

    override init() { super.init(); synth.delegate = self }

    static func plain(_ markdown: String) -> String {
        var s = markdown
        s = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: " (code omitted) ", options: .regularExpression)
        s = s.replacingOccurrences(of: "!\\[[^\\]]*\\]\\([^)]*\\)", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*[#>|\\-*]+\\s*", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "[*_`~|]", with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func speak(_ text: String, settings: AppSettings) {
        let t = Speaker.plain(text)
        guard !t.isEmpty, !muted else { onFinish?(); return }
        stop()
        if manageSession {
            try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .duckOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        let u = AVSpeechUtterance(string: t)
        u.rate = settings.speechRate
        if let id = settings.voiceID, let v = AVSpeechSynthesisVoice(identifier: id) { u.voice = v }
        else { u.voice = Speaker.bestVoice() }
        speaking = true
        synth.speak(u)
    }

    func stop() { streamOpen = false; pending = 0; if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }; speaking = false }

    // Streaming speech (voice mode): sentences are queued as the reply is written, so talking starts after the first one.
    /// False while voice mode owns the audio session (it runs the microphone with echo cancellation).
    var manageSession = true
    private var streamOpen = false
    private var pending = 0
    private var streamSettings: AppSettings?

    /// Set for one turn when a tool has started music: speaking over it would stop or duck the playback.
    var muted = false

    func beginStream(settings: AppSettings) { stop(); streamSettings = settings; streamOpen = true }

    func enqueue(_ text: String) {
        guard streamOpen, !muted, let settings = streamSettings else { return }
        let t = Speaker.plain(text)
        guard !t.isEmpty else { return }
        let u = AVSpeechUtterance(string: t)
        u.rate = settings.speechRate
        if let id = settings.voiceID, let v = AVSpeechSynthesisVoice(identifier: id) { u.voice = v } else { u.voice = Speaker.bestVoice() }
        pending += 1; speaking = true
        synth.speak(u)
    }

    /// No more sentences are coming; `onFinish` fires once the queue has been spoken.
    func endStream() {
        guard streamOpen else { return }
        streamOpen = false
        if pending == 0 { speaking = false; onFinish?() }
    }

    static func bestVoice() -> AVSpeechSynthesisVoice? {
        let lang = AVSpeechSynthesisVoice.currentLanguageCode()
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == lang }
        return voices.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: lang)
    }

    static func voices() -> [AVSpeechSynthesisVoice] {
        let prefix = String(AVSpeechSynthesisVoice.currentLanguageCode().prefix(2))
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(prefix) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in
            if self.pending > 0 { self.pending -= 1 }
            if self.pending > 0 { return }
            self.speaking = false
            if !self.streamOpen { self.onFinish?() }
        }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in if self.pending == 0 { self.speaking = false } }
    }
}

/// Live dictation. Uses on-device recognition whenever the language supports it.
@MainActor
final class Dictation: ObservableObject {
    static let shared = Dictation()
    @Published var listening = false
    @Published var transcript = ""
    @Published var level: Float = 0
    @Published var error: String?
    /// Called when the speaker pauses long enough (hands-free mode).
    var onSilence: ((String) -> Void)?
    /// Voice mode: run the microphone with echo cancellation so it can stay open while the reply is spoken.
    var echoCancel = false
    /// True when echo cancellation was actually switched on for the current session.
    private(set) var echoActive = false
    var silenceSeconds = 1.8
    /// True after a tool started music: the microphone stays off (an open mic session stops the music) until the user taps.
    @Published var mediaHold = false

    /// Stops listening and hands the audio session back so other audio can play.
    func releaseForMedia() {
        mediaHold = true
        stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private let recognizer = SFSpeechRecognizer()
    private let audio = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recTask: SFSpeechRecognitionTask?
    private var silence: Task<Void, Never>?

    func authorize() async -> Bool {
        let speech = await withCheckedContinuation { k in SFSpeechRecognizer.requestAuthorization { k.resume(returning: $0 == .authorized) } }
        let mic = await AVAudioApplication.requestRecordPermission()
        if !speech || !mic { error = "Allow Microphone and Speech Recognition for Garth in Settings." }
        return speech && mic
    }

    func start() async {
        #if targetEnvironment(simulator)
        error = "Dictation is not available in the simulator."
        return
        #else
        await startReal()
        #endif
    }

    /// Installed from a nonisolated context so the audio thread never touches main-actor state directly.
    private nonisolated static func installTap(on input: AVAudioInputNode, request: SFSpeechAudioBufferRecognitionRequest, level: @escaping @Sendable (Float) -> Void) {
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buf, _ in
            request.append(buf)
            guard let ch = buf.floatChannelData?[0] else { return }
            var sum: Float = 0
            let n = Int(buf.frameLength)
            for i in 0..<n { sum += ch[i] * ch[i] }
            level(n > 0 ? min(1, sqrt(sum / Float(n)) * 12) : 0)
        }
    }

    private var starting = false

    private func startReal() async {
        guard !listening, !starting else { return }       // a second start while the first waits for permission would orphan it
        starting = true; defer { starting = false }
        guard await authorize() else { return }
        guard let recognizer, recognizer.isAvailable else { error = "Speech recognition is unavailable right now."; return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: echoCancel ? .voiceChat : .measurement, options: [.defaultToSpeaker, .allowBluetooth, .duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
            req.addsPunctuation = true
            request = req
            transcript = ""; error = nil
            let input = audio.inputNode
            if echoCancel {
                do {
                    if !input.isVoiceProcessingEnabled { try input.setVoiceProcessingEnabled(true) }
                    input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
                    echoActive = true
                } catch { echoActive = false }
            } else {
                if input.isVoiceProcessingEnabled { try? input.setVoiceProcessingEnabled(false) }
                echoActive = false
            }
            guard input.outputFormat(forBus: 0).sampleRate > 0 else { stop(); error = "No microphone is available."; return }
            Dictation.installTap(on: input, request: req) { [weak self] v in Task { @MainActor in self?.level = v } }
            audio.prepare()
            try audio.start()
            listening = true
            recTask = recognizer.recognitionTask(with: req) { [weak self] result, err in
                Task { @MainActor in
                    guard let self, self.listening else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                        self.armSilence()
                    }
                    if err != nil || result?.isFinal == true { self.stop() }
                }
            }
        } catch {
            self.error = "Could not start the microphone: \(error.localizedDescription)"
            stop()
        }
    }

    private func armSilence() {
        silence?.cancel()
        guard onSilence != nil else { return }
        silence = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.silenceSeconds ?? 1.8) * 1_000_000_000))
            guard let self, !Task.isCancelled, self.listening, !self.transcript.isEmpty else { return }
            let t = self.transcript
            self.stop()
            self.onSilence?(t)
        }
    }

    func stop() {
        silence?.cancel()
        if audio.isRunning { audio.stop() }
        audio.inputNode.removeTap(onBus: 0)
        request?.endAudio(); recTask?.cancel()
        request = nil; recTask = nil
        listening = false; level = 0
    }
}
