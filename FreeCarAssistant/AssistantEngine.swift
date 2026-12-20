import AVFoundation
import Foundation
import Speech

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
final class AssistantEngine: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = AssistantEngine()

    @Published var status: String = L10n.readyStatus {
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
    @Published var hasLastQuestion = false
    @Published var hasLastReplyAudio = false
    private var lastQuery = ""
    private var lastReplyAudio: Data?

    var onStatusChange: (() -> Void)?

    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var replyPlayer: AVAudioPlayer?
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

    private let silenceInterval: TimeInterval = 2.6
    private let maxRecordingDuration: TimeInterval = 30
    private let noSpeechTimeout: TimeInterval = 8
    private let speechThresholdDB: Float = -35

    private override init() {
        super.init()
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
        status = isFollowUp ? L10n.listeningFollowUp : L10n.listening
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
        replyPlayer?.stop()
        replyPlayer = nil
        phase = .idle
        status = L10n.readyStatus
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

    private func becomeIdle(status: String? = nil) {
        phase = .idle
        isBusy = false
        self.status = status ?? L10n.readyStatus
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
                    self.becomeIdle(status: L10n.pick("لم يتم منح إذن الميكروفون", "Microphone permission is not granted"))
                    return
                }
                self.configureRecordingSessionAndChime()
            }
        }
    }

    private func configureRecordingSessionAndChime() {
        // Stop any reply playback and cleanly reset the session before
        // recording, so a just-finished AVAudioPlayer cannot make the
        // recorder fail to start (locked or unlocked, CarPlay connected).
        replyPlayer?.stop()
        replyPlayer = nil
        chimePlayer?.stop()
        chimePlayer = nil
        deactivateAudioSession()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard self.phase == .listening, !self.isRecording else { return }
            self.activateRecordingSessionAndChime()
        }
    }

    private func activateRecordingSessionAndChime() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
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
            becomeIdle(status: L10n.pick("خطأ في التسجيل: \(error.localizedDescription)", "Recording error: \(error.localizedDescription)"))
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
                throw AssistantError(message: L10n.pick("تعذر بدء التسجيل", "Could not start recording"))
            }
            self.recorder = recorder
            self.recordingURL = url
            isRecording = true
            phase = .listening
            status = isFollowUpTurn ? L10n.listeningFollowUp : L10n.listening
            DiagnosticsLog.log("recording started")
            recordingStartedAt = Date()
            lastSpeechAt = nil
            hasDetectedSpeech = false
            startMetering()
        } catch {
            DiagnosticsLog.log("recording error=\(error.localizedDescription)")
            followUpPending = false
            becomeIdle(status: L10n.pick("خطأ في التسجيل: \(error.localizedDescription)", "Recording error: \(error.localizedDescription)"))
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
            becomeIdle(status: L10n.pick("لا يوجد تسجيل", "No recording available"))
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
            status = L10n.transcribing
            let transcript: String
            do {
                transcript = try await transcribeOnDevice(audioURL: audioURL)
                DiagnosticsLog.log("stt ok chars=\(transcript.count)")
            } catch {
                DiagnosticsLog.log("stt error=\(error.localizedDescription)")
                throw error
            }
            try Task.checkCancellation()
            lastTranscript = transcript
            guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AssistantError(message: L10n.pick("لم أسمع شيئًا واضحًا، حاول مرة أخرى", "I did not hear anything clearly, please try again"))
            }

            lastQuery = transcript
            hasLastQuestion = true

            // Pending state while the backend prepares the audio reply.
            status = L10n.waitingReply
            playPendingChime()
            let audioData: Data
            do {
                audioData = try await askBackend(query: transcript)
                DiagnosticsLog.log("backend ok bytes=\(audioData.count)")
            } catch {
                DiagnosticsLog.log("backend error=\(error.localizedDescription)")
                throw error
            }
            try Task.checkCancellation()

            lastReplyAudio = audioData
            hasLastReplyAudio = true
            phase = .speaking
            status = L10n.playingReply
            try playReplyAudio(audioData)
        } catch is CancellationError {
            // Interrupted by the driver; interrupt() already reset state.
        } catch {
            followUpPending = false
            isFollowUpTurn = false
            becomeIdle(status: error.localizedDescription)
        }
    }

    private func playPendingChime() {
        if let player = try? AVAudioPlayer(data: Self.chimeWAVData()) {
            chimePlayer = player
            player.volume = 0.4
            player.prepareToPlay()
            player.play()
        }
    }

    // MARK: - On-device speech to text (no provider API key)

    private func transcribeOnDevice(audioURL: URL) async throws -> String {
        let authStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard authStatus == .authorized else {
            throw AssistantError(
                message: L10n.pick(
                    "لم يتم منح إذن التعرف على الكلام. فعّله من إعدادات الآيفون ثم حاول مرة أخرى",
                    "Speech recognition permission is not granted. Enable it in iPhone Settings and try again"
                )
            )
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: SettingsStore.shared.selectedLanguage == "en" ? "en-US" : "ar-SA")),
              recognizer.isAvailable else {
            throw AssistantError(message: L10n.pick("التعرف على الكلام غير متاح حاليًا على هذا الجهاز", "Speech recognition is not available on this device right now"))
        }
        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    if !resumed {
                        resumed = true
                        continuation.resume(
                            returning: result.bestTranscription.formattedString
                        )
                    }
                } else if let error {
                    if !resumed {
                        resumed = true
                        continuation.resume(throwing: AssistantError(
                            message: L10n.pick("تعذر تحويل الكلام إلى نص: \(error.localizedDescription)", "Could not transcribe speech: \(error.localizedDescription)")
                        ))
                    }
                }
            }
        }
    }

    // MARK: - Personal assistant backend

    private func askBackend(query: String) async throws -> Data {
        let settings = SettingsStore.shared
        let token = settings.carToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw AssistantError(
                message: L10n.pick(
                    "لم يتم إدخال رمز السيارة بعد. الصقه في إعدادات التطبيق على الآيفون أولًا",
                    "The car token has not been entered yet. Paste it in the app Settings on iPhone first"
                )
            )
        }
        let rawURL = settings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: rawURL), url.scheme == "https" else {
            throw AssistantError(message: L10n.pick(
                "رابط الخادم في الإعدادات غير صحيح",
                "The server URL in Settings is not valid"
            ))
        }

        // Wake the Tailscale tunnel with a silent health check first.
        await wakeTunnel(serverURL: url)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-Car-Token")
        request.timeoutInterval = 45
        // Exact same JSON body is resent on every retry.
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": query,
            "voice": settings.selectedVoice.rawValue,
            "language": settings.selectedLanguage
        ])

        var transientRetriesUsed = 0
        var timeoutRetriesUsed = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw AssistantError(message: L10n.pick(
                        "رد غير متوقع من الخادم", "Unexpected response from the server"
                    ))
                }
                guard (200..<300).contains(http.statusCode) else {
                    // HTTP errors (including 401/400) are never retried.
                    switch http.statusCode {
                    case 401, 403:
                        throw AssistantError(message: L10n.pick(
                            "رفض الخادم الطلب (\(http.statusCode)): رمز السيارة غير صحيح أو منتهٍ. تحقق من الرمز في الإعدادات",
                            "The server rejected the request (\(http.statusCode)): the car token is wrong or expired. Check the token in Settings"
                        ))
                    case 400:
                        throw AssistantError(message: L10n.pick(
                            "رفض الخادم الطلب (400): بيانات الطلب غير صحيحة",
                            "The server rejected the request (400): invalid request data"
                        ))
                    case 404:
                        throw AssistantError(message: L10n.pick(
                            "لم يتم العثور على خدمة المساعد على الخادم (404). تحقق من رابط الخادم في الإعدادات",
                            "The assistant service was not found on the server (404). Check the server URL in Settings"
                        ))
                    case 500..<600:
                        throw AssistantError(message: L10n.pick(
                            "خطأ داخل خادم المساعد (\(http.statusCode)). حاول مرة أخرى بعد قليل",
                            "Error inside the assistant server (\(http.statusCode)). Please try again shortly"
                        ))
                    default:
                        throw AssistantError(message: L10n.pick(
                            "فشل الطلب إلى الخادم (\(http.statusCode)). حاول مرة أخرى",
                            "Request to the server failed (\(http.statusCode)). Please try again"
                        ))
                    }
                }
                guard !data.isEmpty else {
                    throw AssistantError(message: L10n.pick(
                        "وصل رد فارغ من الخادم، حاول مرة أخرى",
                        "The server returned an empty reply, please try again"
                    ))
                }
                let voiceUsed = http.value(forHTTPHeaderField: "X-Voice-Used") ?? "-"
                let intent = http.value(forHTTPHeaderField: "X-Intent") ?? "-"
                DiagnosticsLog.log("backend voice=\(voiceUsed) intent=\(intent)")
                if let preview = http.value(forHTTPHeaderField: "X-Reply-Preview"),
                   let decoded = preview.removingPercentEncoding,
                   !decoded.isEmpty {
                    lastReply = decoded
                }
                return data
            } catch let error as URLError {
                if Task.isCancelled || error.code == .cancelled {
                    throw CancellationError()
                }
                let transientCodes: [URLError.Code] = [
                    .notConnectedToInternet, .networkConnectionLost,
                    .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed
                ]
                if transientCodes.contains(error.code), transientRetriesUsed < 2 {
                    transientRetriesUsed += 1
                    DiagnosticsLog.log(
                        "backend retry transient \(transientRetriesUsed) code=\(error.code.rawValue)"
                    )
                    try await Task.sleep(nanoseconds: 1_200_000_000)
                    continue
                }
                if error.code == .timedOut, timeoutRetriesUsed < 1 {
                    timeoutRetriesUsed += 1
                    DiagnosticsLog.log("backend retry timeout \(timeoutRetriesUsed)")
                    try await Task.sleep(nanoseconds: 1_200_000_000)
                    continue
                }
                throw AssistantError(message: Self.localizedNetworkError(error))
            }
        }
    }

    /// Silent GET /health (derived from serverURL) to wake the
    /// Tailscale tunnel before the first attempt. Errors are ignored.
    private func wakeTunnel(serverURL: URL) async {
        var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false)
        components?.path = "/health"
        components?.query = nil
        guard let healthURL = components?.url else { return }
        var request = URLRequest(url: healthURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 3
        _ = try? await URLSession.shared.data(for: request)
        DiagnosticsLog.log("backend health wake sent")
    }

    private static func localizedNetworkError(_ error: URLError) -> String {
        switch error.code {
        case .timedOut:
            return L10n.pick(
                "انتهت مهلة الانتظار دون رد من الخادم. تأكد أن Tailscale متصل وأن الخادم يعمل",
                "Timed out waiting for the server. Make sure Tailscale is connected and the server is running"
            )
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return L10n.pick(
                "تعذر الوصول إلى خادم المساعد. يبدو أن Tailscale غير متصل أو أن الخادم متوقف",
                "Could not reach the assistant server. Tailscale seems disconnected or the server is down"
            )
        case .notConnectedToInternet, .networkConnectionLost:
            return L10n.pick(
                "لا يوجد اتصال بالإنترنت حاليًا. تحقق من الاتصال ومن Tailscale ثم حاول مرة أخرى",
                "No internet connection right now. Check the connection and Tailscale, then try again"
            )
        case .secureConnectionFailed, .serverCertificateUntrusted,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return L10n.pick(
                "فشل الاتصال الآمن بالخادم (مشكلة في الشهادة). تحقق من إعداد Tailscale على الخادم",
                "Secure connection to the server failed (certificate problem). Check the Tailscale setup on the server"
            )
        case .cancelled:
            return L10n.pick("تم إلغاء الطلب", "Request cancelled")
        default:
            return L10n.pick(
                "فشل الاتصال بالخادم: \(error.localizedDescription)",
                "Connection to the server failed: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - iPhone-only quick controls

    /// Resends the last transcribed question to the backend.
    func resendLastQuestion() {
        guard phase == .idle, !lastQuery.isEmpty else { return }
        followUpPending = false
        isFollowUpTurn = false
        isBusy = true
        phase = .thinking
        status = L10n.waitingReply
        playPendingChime()
        let query = lastQuery
        processTask = Task {
            do {
                let audioData = try await askBackend(query: query)
                try Task.checkCancellation()
                lastReplyAudio = audioData
                hasLastReplyAudio = true
                phase = .speaking
                status = L10n.playingReply
                try playReplyAudio(audioData)
            } catch is CancellationError {
            } catch {
                becomeIdle(status: error.localizedDescription)
            }
            if !Task.isCancelled {
                isBusy = false
            }
        }
    }

    /// Replays the last received reply audio from memory.
    func replayReply() {
        guard phase == .idle || phase == .speaking,
              let audioData = lastReplyAudio else { return }
        followUpPending = false
        isFollowUpTurn = false
        phase = .speaking
        status = L10n.playingReply
        do {
            try playReplyAudio(audioData)
        } catch {
            becomeIdle(status: error.localizedDescription)
        }
    }

    // MARK: - Reply audio playback (audio/mpeg from backend)

    private func playReplyAudio(_ data: Data) throws {
        // Stop the recorder completely before reconfiguring the session
        // for playback, so recording never holds the route.
        stopMetering()
        recorder?.stop()
        recorder = nil
        isRecording = false
        chimePlayer?.stop()
        chimePlayer = nil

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
            DiagnosticsLog.log("playback session error=\(error.localizedDescription)")
            // 560557684 = AVAudioSessionErrorCodeCannotInterruptOthers:
            // retry once with a mixable session so playback still works.
            if nsError.code == 560557684 {
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(
                    .playback,
                    mode: .spokenAudio,
                    options: [.mixWithOthers, .duckOthers]
                )
                try? session.setActive(true)
                DiagnosticsLog.log("playback retry 560557684 mixWithOthers active")
            }
        }

        replyPlayer?.stop()
        let player = try AVAudioPlayer(data: data)
        player.delegate = self
        player.volume = 1.0
        player.prepareToPlay()
        replyPlayer = player
        DiagnosticsLog.log("playback start bytes=\(data.count)")
        guard player.play() else {
            throw AssistantError(message: L10n.pick("تعذر تشغيل الصوت الوارد من الخادم", "Could not play the audio received from the server"))
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(
        _ player: AVAudioPlayer,
        successfully flag: Bool
    ) {
        DiagnosticsLog.log("playback didFinish success=\(flag)")
        Task { @MainActor in
            let engine = AssistantEngine.shared
            engine.replyPlayer = nil
            engine.followUpPending = false
            engine.isFollowUpTurn = false
            engine.isBusy = false
            // No automatic follow-up listening: deactivate politely and
            // return to idle so cabin silence is never recorded.
            engine.becomeIdle()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(
        _ player: AVAudioPlayer,
        error: Error?
    ) {
        DiagnosticsLog.log(
            "playback decode error=\(error?.localizedDescription ?? "unknown")"
        )
        Task { @MainActor in
            let engine = AssistantEngine.shared
            engine.replyPlayer = nil
            engine.followUpPending = false
            engine.isFollowUpTurn = false
            engine.becomeIdle(status: L10n.pick("تعذر فك ترميز الصوت الوارد من الخادم", "Could not decode the audio received from the server"))
        }
    }
}
