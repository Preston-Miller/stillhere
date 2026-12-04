// Voice in and out, all on the phone.
// In: Apple's on-device transcriber (SpeechAnalyzer, iOS 26). Its English model is a one-time system download
// (a few hundred MB, shared with dictation), fetched quietly at launch so it's there before the internet isn't.
// Out: the phone's built-in voices (AVSpeechSynthesizer), no download.
//
// The page talks to this through the "voice" message handler and hears back on window.stillhereVoice({type, ...}):
//   listen      -> "ready" (or "download" {fraction} first), then "partial" {text} as words arrive, then "final" {text}
//   stop        -> ends listening now; "final" follows
//   speak {text, queue} -> reads text aloud; queue adds to what's already being read. "speaking" {on} as it starts and ends
//   hush        -> stops reading
// Errors come back as "error" {message}.

import AVFoundation
import Speech
import WebKit

final class Voice: NSObject, WKScriptMessageHandler, AVSpeechSynthesizerDelegate {
    static let shared = Voice()
    weak var web: WKWebView?

    static var canListen: Bool {
        if #available(iOS 26, *) { return SpeechTranscriber.isAvailable }
        return false
    }

    private let synth = AVSpeechSynthesizer()
    private var listener: AnyObject?   // Listener, iOS 26 only

    override init() {
        super.init()
        synth.delegate = self
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let cmd = body["cmd"] as? String else { return }
        switch cmd {
        case "listen": listen()
        case "stop": if #available(iOS 26, *), let l = listener as? Listener { Task { @MainActor in l.finish() } }
        case "speak": speak(body["text"] as? String ?? "", queue: body["queue"] as? Bool ?? false)
        case "hush": hush()
        default: break
        }
    }

    func send(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        let js = "window.stillhereVoice&&window.stillhereVoice(\(String(decoding: data, as: UTF8.self)))"
        DispatchQueue.main.async { [weak self] in self?.web?.evaluateJavaScript(js) }
    }

    // MARK: Listening

    private func listen() {
        hush()
        guard #available(iOS 26, *) else { return send(["type": "error", "message": "Voice input needs iOS 26 or later."]) }
        if let l = listener as? ListenerState, l.running { return }
        AVAudioApplication.requestRecordPermission { [weak self] ok in
            guard let self else { return }
            guard ok else {
                return self.send(["type": "error", "message": "Stillhere can’t use the microphone. Turn it on in Settings › Apps › Stillhere."])
            }
            Task { @MainActor in
                let l = Listener(voice: self)
                self.listener = l
                await l.run()
            }
        }
    }

    /// At launch: fetch the speech model now if it isn't on the phone, so voice input works offline later.
    func prefetch() {
        guard #available(iOS 26, *) else { return }
        Task.detached(priority: .background) {
            guard let locale = await Self.speechLocale() else { return }
            let t = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            if await AssetInventory.status(forModules: [t]) == .supported,
               let req = try? await AssetInventory.assetInstallationRequest(supporting: [t]) {
                try? await req.downloadAndInstall()
            }
        }
    }

    /// The phone's language if the transcriber has it, else US English.
    @available(iOS 26, *)
    static func speechLocale() async -> Locale? {
        if let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) { return l }
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
    }

    // MARK: Speaking

    private func speak(_ text: String, queue: Bool) {
        if !queue { synth.stopSpeaking(at: .immediate) }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
        let u = AVSpeechUtterance(string: text)
        u.voice = Self.bestVoice
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        synth.speak(u)
    }

    private func hush() {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
    }

    /// The best installed voice for the phone's language: premium, then enhanced, then the default.
    private static let bestVoice: AVSpeechSynthesisVoice? = {
        let lang = AVSpeechSynthesisVoice.currentLanguageCode()
        let base = lang.split(separator: "-").first.map(String.init) ?? "en"
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == lang }
        let any = voices.isEmpty ? AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(base) } : voices
        return any.filter { !$0.voiceTraits.contains(.isNoveltyVoice) }.max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: lang)
    }()

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { send(["type": "speaking", "on": true]) }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { if !s.isSpeaking { idle() } }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { if !s.isSpeaking { idle() } }

    private func idle() {
        // didFinish fires per sentence; only go quiet once nothing more is queued.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            guard !synth.isSpeaking else { return }
            send(["type": "speaking", "on": false])
            if !((listener as? ListenerState)?.running ?? false) {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }
}

protocol ListenerState: AnyObject { @MainActor var running: Bool { get } }

/// One listening session: microphone -> SpeechAnalyzer -> words for the page. Ends on "stop", after a pause once
/// something was said, or after a minute.
@available(iOS 26, *) @MainActor
final class Listener: ListenerState {
    private weak var voice: Voice?
    private let engine = AVAudioEngine()
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private(set) var running = false
    private var finishing = false
    private var done = ""        // finalized text
    private var pending = ""     // the latest guess for what's being said now
    private var lastHeard = Date()
    private var started = Date()
    private var timer: Timer?

    init(voice: Voice) { self.voice = voice }

    func run() async {
        running = true
        do {
            guard let locale = await Voice.speechLocale() else {
                throw Problem("Voice input isn’t available for this phone’s language.")
            }
            let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            try await install(transcriber)

            let analyzer = SpeechAnalyzer(modules: [transcriber])
            self.analyzer = analyzer
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw Problem("The speech model can’t take audio from this microphone.")
            }

            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)

            let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
            input = cont
            let mic = engine.inputNode.outputFormat(forBus: 0)
            guard mic.sampleRate > 0 else { throw Problem("No microphone is available.") }
            Self.tap(engine.inputNode, mic: mic, to: format, into: cont)
            engine.prepare()
            try engine.start()

            let results = Task {
                for try await r in transcriber.results {
                    let text = String(r.text.characters)
                    do {
                        let piece = text.trimmingCharacters(in: .whitespaces)
                        if r.isFinal { if !piece.isEmpty { self.done += (self.done.isEmpty ? "" : " ") + piece }; self.pending = "" }
                        else { self.pending = piece.isEmpty || self.done.isEmpty ? piece : " " + piece }
                        if !text.trimmingCharacters(in: .whitespaces).isEmpty { self.lastHeard = Date() }
                        self.voice?.send(["type": "partial", "text": self.heard])
                    }
                }
            }
            try await analyzer.start(inputSequence: stream)
            started = Date(); lastHeard = Date()
            voice?.send(["type": "ready"])
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            _ = try await results.value
            end()
        } catch {
            stopAudio()
            running = false
            voice?.send(["type": "error", "message": (error as? Problem)?.message ?? "Voice input stopped: \(error.localizedDescription)"])
        }
    }

    private var heard: String { (done + pending).trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Stop after a pause once something was said, after 8 s of nothing, or after a minute.
    private func tick() {
        let quiet = Date().timeIntervalSince(lastHeard)
        if (!heard.isEmpty && quiet > 1.8) || (heard.isEmpty && quiet > 8) || Date().timeIntervalSince(started) > 60 { finish() }
    }

    func finish() {
        guard running, !finishing else { return }
        finishing = true
        timer?.invalidate(); timer = nil
        stopAudio()
        Task { try? await analyzer?.finalizeAndFinishThroughEndOfInput() }   // ends the results loop in run()
    }

    private func end() {
        running = false
        voice?.send(["type": "final", "text": heard])
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        input?.finish(); input = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Download the speech model if it isn't on the phone yet, telling the page how far along it is.
    private func install(_ transcriber: SpeechTranscriber) async throws {
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed: return
        case .unsupported: throw Problem("Voice input isn’t available for this phone’s language.")
        default: break
        }
        guard let req = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return }
        voice?.send(["type": "download", "fraction": 0])
        let v = voice
        let watch = req.progress.observe(\.fractionCompleted) { p, _ in v?.send(["type": "download", "fraction": p.fractionCompleted]) }
        defer { watch.invalidate() }
        do { try await req.downloadAndInstall() } catch {
            throw Problem("Voice input needs a one-time download of Apple’s speech model (a few hundred MB). Connect to the internet once and try again.")
        }
    }

    /// The microphone tap runs on an audio thread, so it's set up here, away from the main actor.
    nonisolated private static func tap(_ node: AVAudioInputNode, mic: AVAudioFormat, to format: AVAudioFormat,
                                        into cont: AsyncStream<AnalyzerInput>.Continuation) {
        let converter = AVAudioConverter(from: mic, to: format)
        node.installTap(onBus: 0, bufferSize: 4096, format: mic) { buf, _ in
            if let out = convert(buf, with: converter, to: format) { cont.yield(AnalyzerInput(buffer: out)) }
        }
    }

    nonisolated private static func convert(_ buf: AVAudioPCMBuffer, with converter: AVAudioConverter?, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter else { return buf.format == format ? buf : nil }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * format.sampleRate / buf.format.sampleRate) + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buf
        }
        return err == nil ? out : nil
    }
}

struct Problem: Error { let message: String; init(_ m: String) { message = m } }
