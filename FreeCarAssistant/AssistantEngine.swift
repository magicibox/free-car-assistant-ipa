import AVFoundation
import Foundation

struct AssistantError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class AssistantEngine: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = AssistantEngine()

    @Published var status: String = "Ready — tap to talk" {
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

    private override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle() {
        SettingsStore.shared.save()
        if isRecording {
            stopRecordingAndProcess()
        } else if !isBusy {
            startRecording()
        }
    }

    /// Stops any recording or speech and releases the audio session.
    /// Called when CarPlay disconnects so the car audio returns to idle.
    func stopAll() {
        recorder?.stop()
        recorder = nil
        recordingURL = nil
        isRecording = false
        isBusy = false
        synthesizer.stopSpeaking(at: .immediate)
        status = "Ready — tap to talk"
        deactivateAudioSession()
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }

    // MARK: - Recording

    private func startRecording() {
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                guard granted else {
                    self.status = "Microphone permission is not granted"
                    self.deactivateAudioSession()
                    return
                }
                self.beginRecording()
            }
        }
    }

    private func beginRecording() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
            )
            try session.setActive(true)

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
            status = "Recording — tap again to send"
        } catch {
            status = "Recording error: \(error.localizedDescription)"
            deactivateAudioSession()
        }
    }

    private func stopRecordingAndProcess() {
        recorder?.stop()
        recorder = nil
        isRecording = false
        guard let url = recordingURL else {
            status = "No recording available"
            return
        }
        recordingURL = nil
        isBusy = true
        Task {
            await process(audioURL: url)
            isBusy = false
        }
    }

    // MARK: - Pipeline

    private func process(audioURL: URL) async {
        do {
            status = "Transcribing speech…"
            let transcript = try await transcribe(audioURL: audioURL)
            lastTranscript = transcript
            guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AssistantError(message: "I did not hear anything clearly")
            }

            status = "Thinking of a reply…"
            let reply = try await chatReply(to: transcript)
            lastReply = reply

            status = "Speaking now…"
            speak(reply)
        } catch {
            status = "Error: \(error.localizedDescription)"
            deactivateAudioSession()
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
        appendField(name: "language", value: "ar")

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
    You are a voice assistant in a car. Reply in Arabic, very briefly, in one or two sentences, \
    with no lists, symbols, or headings, because the reply will be read aloud to the driver.
    """

    private func chatReply(to transcript: String) async throws -> String {
        let settings = SettingsStore.shared
        switch settings.provider {
        case .groq:
            return try await openAICompatibleReply(
                baseURL: "https://api.groq.com/openai/v1",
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
            "generationConfig": ["temperature": 0.3]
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
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playback,
                mode: .spokenAudio,
                options: [.duckOthers, .allowBluetoothA2DP, .defaultToSpeaker]
            )
            try session.setActive(true)
        } catch {
            // Speaking can still be attempted with the current session.
        }

        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "ar-SA")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            AssistantEngine.shared.status = "Ready — tap to talk"
            AssistantEngine.shared.deactivateAudioSession()
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            AssistantEngine.shared.status = "Ready — tap to talk"
            AssistantEngine.shared.deactivateAudioSession()
        }
    }
}
