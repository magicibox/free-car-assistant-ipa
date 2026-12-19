import AVFoundation
import Foundation

struct AssistantError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum AssistantPhase: String {
    case idle
    case listening
    case thinking
    case speaking
}

@MainActor
final class AssistantEngine: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = AssistantEngine()

    @Published var status: String = "Ready — tap to talk" {
        didSet { onStatusChange?() }
    }
    @Published var phase: AssistantPhase = .idle {
        didSet { onStatusChange?() }
    }
    @Published var isRecording = false {
        didSet { onStatusChange?() }
    }
    @Published var isBusy = false
    @Published var lastTranscript = ""
    @Published var lastReply = ""

    var onStatusChange: (() -> Void)?

    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private let synthesizer = AVSpeechSynthesizer()
    private var chimePlayer: AVAudioPlayer?
    private var meteringTimer: Timer?
    private var processTask: Task<Void, Never>?

    /// True while a hands-free CarPlay session may listen for one follow-up
    /// turn automatically after speaking a reply.
    private var followUpPending = false
    private var isFollowUpTurn = false

    private var recordingStartedAt: Date?
    private var lastSpeechAt: Date?
    private var hasDetectedSpeech = false

    private let silenceInterval: TimeInterval = 1.8
    private let maxRecordingDuration: TimeInterval = 30
    private let noSpeechTimeout: TimeInterval = 8
    private let speechThresholdDB: Float = -35

    private override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - Turn control

    /// Single tap action: start a turn when idle, send early while
    /// listening, or interrupt while thinking/speaking.
    func toggle() {
        SettingsStore.shared.reloadEmptyKeysFromKeychain()
        switch phase {
        case .idle:
            startHandsFreeTurn(isFollowUp: false)
        case .listening:
            stopRecordingAndProcess(reason: "manual")
        case .thinking, .speaking:
            interrupt()
        }
    }

    /// Auto-start used when the CarPlay scene connects, and for the one
    /// automatic follow-up turn after a spoken reply.
    func startHandsFreeTurn(isFollowUp: Bool) {
        SettingsStore.shared.reloadEmptyKeysFromKeychain()
        guard phase == .idle, !isRecording, !isBusy else { return }
        DiagnosticsLog.log("startHandsFreeTurn isFollowUp=\(isFollowUp)")
        isFollowUpTurn = isFollowUp
        followUpPending = !isFollowUp
        phase = .listening
        status = isFollowUp ? "Listening for a follow-up…" : "Listening…"
        playStartChimeThenRecord()
    }

    func interrupt() {
        processTask?.cancel()
        processTask = nil
        followUpPending = false
        isFollowUpTurn = false
        stopMetering()
        recorder?.stop()
        recorder = nil
        recordingURL = nil
        isRecording = false
        isBusy = false
        synthesizer.stopSpeaking(at: .immediate)
        phase = .idle
        status = "Ready — tap to talk"
        deactivateAudioSession()
    }

    /// Stops any recording or speech and releases the audio session.
    /// Called when CarPlay disconnects so the car audio returns to idle.
    func stopAll() {
        interrupt()
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }

    private func becomeIdle(status: String = "Ready — tap to talk") {
        phase = .idle
        isBusy = false
        self.status = status
        deactivateAudioSession()
    }

    // MARK: - Start chime

    private func playStartChimeThenRecord() {
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                guard granted else {
                    DiagnosticsLog.log("audio session error=microphone permission not granted")
                    self.followUpPending = false
                    self.becomeIdle(status: "Microphone permission is not granted")
                    return
                }
                self.configureRecordingSessionAndChime()
            }
        }
    }

    private func configureRecordingSessionAndChime() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.allowBluetooth, .defaultToSpeaker]
            )
            try session.setActive(true)
            DiagnosticsLog.log("audio session active")

            // Short start chime before the microphone goes live, so the
            // driver knows when to speak and the chime is not recorded.
            if let player = try? AVAudioPlayer(data: Self.chimeWAVData()) {
                chimePlayer = player
                player.prepareToPlay()
                player.play()
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard self.phase == .listening, !self.isRecording else { return }
                self.beginRecording()
            }
        } catch {
            DiagnosticsLog.log("audio session error=\(error.localizedDescription)")
            followUpPending = false
            becomeIdle(status: "Recording error: \(error.localizedDescription)")
        }
    }

    /// Generates a short 880 Hz sine chime as in-memory WAV data.
    private static func chimeWAVData() -> Data {
        let sampleRate = 44_100
        let duration = 0.18
        let frameCount = Int(Double(sampleRate) * duration)
        var samples = Data()
        for frame in 0..<frameCount {
            let time = Double(frame) / Double(sampleRate)
            let envelope = 1.0 - (Double(frame) / Double(frameCount))
            let value = sin(2 * Double.pi * 880 * time) * envelope * 0.35
            var sample = Int16(max(-1, min(1, value)) * Double(Int16.max)).littleEndian
            withUnsafeBytes(of: &sample) { samples.append(contentsOf: $0) }
        }

        var wav = Data()
        func appendString(_ string: String) { wav.append(Data(string.utf8)) }
        func appendUInt32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { wav.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { wav.append(contentsOf: $0) }
        }
        appendString("RIFF")
        appendUInt32(UInt32(36 + samples.count))
        appendString("WAVEfmt ")
        appendUInt32(16)
        appendUInt16(1) // PCM
        appendUInt16(1) // mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2))
        appendUInt16(2)
        appendUInt16(16)
        appendString("data")
        appendUInt32(UInt32(samples.count))
        wav.append(samples)
        return wav
    }

    // MARK: - Recording with silence detection

    private func beginRecording() {
        do {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("recording-\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
                throw AssistantError(message: "Could not start recording")
            }
            self.recorder = recorder
            self.recordingURL = url
            isRecording = true
            phase = .listening
            status = isFollowUpTurn ? "Listening for a follow-up…" : "Listening…"
            DiagnosticsLog.log("recording started")
            recordingStartedAt = Date()
            lastSpeechAt = nil
            hasDetectedSpeech = false
            startMetering()
        } catch {
            DiagnosticsLog.log("recording error=\(error.localizedDescription)")
            followUpPending = false
            becomeIdle(status: "Recording error: \(error.localizedDescription)")
        }
    }

    private func startMetering() {
        stopMetering()
        meteringTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkSilence()
            }
        }
    }

    private func stopMetering() {
        meteringTimer?.invalidate()
        meteringTimer = nil
    }

    private func checkSilence() {
        guard isRecording, let recorder, let startedAt = recordingStartedAt else { return }
        recorder.updateMeters()
        let level = recorder.averagePower(forChannel: 0)
        let now = Date()

        if level > speechThresholdDB {
            hasDetectedSpeech = true
            lastSpeechAt = now
        }

        if now.timeIntervalSince(startedAt) >= maxRecordingDuration {
            stopRecordingAndProcess(reason: "max")
            return
        }

        if hasDetectedSpeech, let lastSpeechAt,
           now.timeIntervalSince(lastSpeechAt) >= silenceInterval {
            stopRecordingAndProcess(reason: "silence")
            return
        }

        if !hasDetectedSpeech, now.timeIntervalSince(startedAt) >= noSpeechTimeout {
            // Silence with no speech at all (including a silent follow-up
            // turn): stop cleanly without calling the APIs.
            cancelRecordingSilently()
        }
    }

    private func cancelRecordingSilently() {
        DiagnosticsLog.log("recording stopped bytes=0 reason=silence")
        stopMetering()
        recorder?.stop()
        recorder = nil
        if let url = recordingURL {
            try? FileManager.default.removeItem(at: url)
        }
        recordingURL = nil
        isRecording = false
        followUpPending = false
        isFollowUpTurn = false
        becomeIdle()
    }

    private func stopRecordingAndProcess(reason: String) {
        stopMetering()
        recorder?.stop()
        recorder = nil
        isRecording = false
        guard let url = recordingURL else {
            followUpPending = false
            becomeIdle(status: "No recording available")
            return
        }
        recordingURL = nil
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        DiagnosticsLog.log("recording stopped bytes=\(bytes) reason=\(reason)")
        isBusy = true
        phase = .thinking
        processTask = Task {
            await process(audioURL: url)
            if !Task.isCancelled {
                isBusy = false
            }
        }
    }

    // MARK: - Pipeline

    private func process(audioURL: URL) async {
        do {
            phase = .thinking
            status = "Transcribing speech…"
            let transcript: String
            do {
                transcript = try await transcribe(audioURL: audioURL)
                DiagnosticsLog.log("stt ok chars=\(transcript.count)")
            } catch {
                DiagnosticsLog.log("stt error=\(error.localizedDescription)")
                throw error
            }
            try Task.checkCancellation()
            lastTranscript = transcript
            guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AssistantError(message: "I did not hear anything clearly")
            }

            status = "Thinking of a reply…"
            let reply: String
            do {
                reply = try await chatReply(to: transcript)
                DiagnosticsLog.log("llm ok chars=\(reply.count)")
            } catch {
                DiagnosticsLog.log("llm error=\(error.localizedDescription)")
                throw error
            }
            try Task.checkCancellation()
            lastReply = reply

            phase = .speaking
            status = "Speaking now…"
            speak(reply)
        } catch is CancellationError {
            // Interrupted by the driver; interrupt() already reset state.
        } catch {
            followUpPending = false
            isFollowUpTurn = false
            becomeIdle(status: "Error: \(error.localizedDescription)")
        }
    }

    private func normalizedBase(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private func checkedData(from request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw AssistantError(message: "Network request failed (\(http.statusCode)): \(String(body.prefix(300)))")
        }
        return data
    }

    // MARK: - Speech to text

    private struct TranscriptionResponse: Decodable {
        let text: String
    }

    private func transcribe(audioURL: URL) async throws -> String {
        let settings = SettingsStore.shared
        let key = settings.sttAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw AssistantError(message: "Enter your STT API key in Settings on iPhone first")
        }
        let base = normalizedBase(settings.sttBaseURL)
        guard let url = URL(string: "\(base)/audio/transcriptions") else {
            throw AssistantError(message: "The STT base URL is not valid")
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120

        var body = Data()
        func appendField(name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        appendField(name: "model", value: settings.sttModel)
        // No language field: Whisper auto-detects Arabic or English speech.

        let audioData = try Data(contentsOf: audioURL)
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"audio.m4a\"\r\n".utf8))
        body.append(Data("Content-Type: audio/m4a\r\n\r\n".utf8))
        body.append(audioData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body

        let data = try await checkedData(from: request)
        return try JSONDecoder().decode(TranscriptionResponse.self, from: data).text
    }

    // MARK: - Chat reply

    private let systemPrompt = """
    You are a voice assistant in a car. Reply in the same language the driver used, \
    Arabic or English, very briefly, in one or two sentences, with no lists, symbols, \
    or headings, because the reply will be read aloud to the driver.
    """

    private func chatReply(to transcript: String) async throws -> String {
        let settings = SettingsStore.shared
        switch settings.provider {
        case .groq:
            return try await openAICompatibleReply(
                baseURL: settings.groqBaseURL,
                model: settings.groqModel,
                apiKey: settings.groqAPIKey,
                transcript: transcript
            )
        case .gemini:
            return try await geminiReply(
                model: settings.geminiModel,
                apiKey: settings.geminiAPIKey,
                transcript: transcript
            )
        case .custom:
            let key = settings.reuseSTTKeyForCustom ? settings.sttAPIKey : settings.customAPIKey
            return try await openAICompatibleReply(
                baseURL: settings.customBaseURL,
                model: settings.customModel,
                apiKey: key,
                transcript: transcript
            )
        }
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
        }
        let choices: [Choice]
    }

    private func openAICompatibleReply(
        baseURL rawBase: String,
        model: String,
        apiKey rawKey: String,
        transcript: String
    ) async throws -> String {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw AssistantError(message: "Enter your chat provider API key in Settings on iPhone first")
        }
        let base = normalizedBase(rawBase)
        guard !base.isEmpty, let url = URL(string: "\(base)/chat/completions") else {
            throw AssistantError(message: "The chat provider base URL is not valid")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "temperature": 0.3,
            "max_tokens": 350,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": transcript]
            ]
        ])

        let data = try await checkedData(from: request)
        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        guard let content = decoded.choices.first?.message.content, !content.isEmpty else {
            throw AssistantError(message: "The chat provider returned an empty reply")
        }
        return cleaned(content)
    }

    private struct GeminiResponse: Decodable {
        struct Candidate: Decodable {
            struct Content: Decodable {
                struct Part: Decodable { let text: String? }
                let parts: [Part]?
            }
            let content: Content?
        }
        let candidates: [Candidate]?
    }

    private func geminiReply(model: String, apiKey rawKey: String, transcript: String) async throws -> String {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw AssistantError(message: "Enter your Gemini API key in Settings on iPhone first")
        }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(
            string: "https://generativelanguage.googleapis.com/v1beta/models/\(trimmedModel):generateContent"
        ) else {
            throw AssistantError(message: "The Gemini model name is not valid")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "systemInstruction": ["parts": [["text": systemPrompt]]],
            "contents": [["role": "user", "parts": [["text": transcript]]]],
            "generationConfig": ["temperature": 0.3, "maxOutputTokens": 350]
        ])

        let data = try await checkedData(from: request)
        let decoded = try JSONDecoder().decode(GeminiResponse.self, from: data)
        let text = decoded.candidates?.first?.content?.parts?
            .compactMap { $0.text }
            .joined(separator: " ") ?? ""
        guard !text.isEmpty else {
            throw AssistantError(message: "Gemini returned an empty reply")
        }
        return cleaned(text)
    }

    private func cleaned(_ raw: String) -> String {
        var text = raw
        if let end = text.range(of: "</think>") {
            text = String(text[end.upperBound...])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Text to speech

    private func speak(_ text: String) {
        // Stop the recorder/tap completely before reconfiguring the
        // session for playback, so recording never holds the route.
        stopMetering()
        recorder?.stop()
        recorder = nil
        isRecording = false

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playback,
                mode: .spokenAudio,
                options: [.duckOthers]
            )
            try session.setActive(true)
        } catch {
            let nsError = error as NSError
            DiagnosticsLog.log(
                "tts error=\(error.localizedDescription)"
            )
            // 560557684 = AVAudioSessionErrorCodeCannotInterruptOthers:
            // a non-mixable session cannot activate while backgrounded.
            // Retry once with a mixable session so TTS still speaks.
            if nsError.code == 560557684 {
                do {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(
                        .playback,
                        mode: .spokenAudio,
                        options: [.mixWithOthers, .duckOthers]
                    )
                    try session.setActive(true)
                    DiagnosticsLog.log("tts retry 560557684 mixWithOthers active")
                } catch {
                    DiagnosticsLog.log(
                        "tts retry error=\(error.localizedDescription)"
                    )
                }
            }
        }

        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)

        // Select the reply voice safely by language prefix, with a
        // fallback so speaking never fails silently when an enhanced
        // voice is not downloaded.
        let containsArabic = text.unicodeScalars.contains {
            (0x0600...0x06FF).contains(Int($0.value))
        }
        let languagePrefix = containsArabic ? "ar" : "en"
        let preferredLanguage = containsArabic ? "ar-SA" : "en-US"
        utterance.voice = AVSpeechSynthesisVoice(language: preferredLanguage)
            ?? AVSpeechSynthesisVoice.speechVoices().first {
                $0.language.hasPrefix(languagePrefix)
            }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.volume = 1.0

        DiagnosticsLog.log(
            "tts start chars=\(text.count) voice=\(utterance.voice?.identifier ?? "system-default")"
        )
        synthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        DiagnosticsLog.log("tts didFinish")
        Task { @MainActor in
            let engine = AssistantEngine.shared
            if engine.followUpPending {
                // Automatically listen for one follow-up turn.
                engine.phase = .idle
                engine.isBusy = false
                engine.startHandsFreeTurn(isFollowUp: true)
            } else {
                engine.isFollowUpTurn = false
                engine.becomeIdle()
            }
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        DiagnosticsLog.log("tts didCancel")
        Task { @MainActor in
            let engine = AssistantEngine.shared
            engine.followUpPending = false
            engine.isFollowUpTurn = false
            if engine.phase == .speaking {
                engine.becomeIdle()
            }
        }
    }
}
