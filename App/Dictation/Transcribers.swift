import AVFoundation
import Speech
import WhisperKit

/// Turns recorded audio into text with whichever engine is selected.
enum TranscriptionPipeline {
    /// Final pass: transcribe, then apply the optional cleanup.
    static func run(_ samples: [Float]) async throws -> String {
        var text = try await raw(samples)
        guard !text.isEmpty else { return "" }
        // Cleanup is best effort: if it fails, the raw transcript is still useful.
        if Prefs.currentCleanup != .off, let cleaned = try? await TextCleanup.clean(text), !cleaned.isEmpty {
            text = cleaned
        }
        return text
    }

    /// Just the speech model, as used for the live preview while speaking.
    static func raw(_ samples: [Float]) async throws -> String {
        guard samples.count > Int(AudioRecorder.sampleRate * 0.3) else { return "" }
        let language = Prefs.string(Prefs.language, default: "en")
        var text: String
        switch Prefs.currentEngine {
        case .apple:
            text = try await AppleSpeech.transcribe(samples, language: language)
        case .local:
            let model = Prefs.string(Prefs.localModel, default: ModelCatalog.defaultID)
            text = try await LocalEngine.transcribe(samples, id: model, language: language)
        case .api:
            text = try await OpenAICompatible.transcribe(samples, language: language)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Apple on-device speech

enum AppleSpeech {
    static func transcribe(_ samples: [Float], language: String) async throws -> String {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else {
            throw DictationError.message("Speech recognition is not allowed. Enable it in Settings.")
        }
        let locale = Locale(identifier: language == "en" ? "en-US" : language)
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            throw DictationError.message("Apple speech recognition is unavailable for this language")
        }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioRecorder.sampleRate,
                                         channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData else {
            throw DictationError.message("Could not prepare audio")
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel[0].update(from: base, count: samples.count) }
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        request.append(buffer)
        request.endAudio()

        return try await withCheckedThrowingContinuation { continuation in
            var finished = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !finished else { return }
                if let result, result.isFinal {
                    finished = true
                    continuation.resume(returning: result.bestTranscription.formattedString)
                } else if let error {
                    finished = true
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - Local Whisper (WhisperKit / Core ML)

actor WhisperEngine {
    static let shared = WhisperEngine()

    private var kit: WhisperKit?
    private var loadedModel: String?

    var currentModel: String? { loadedModel }

    /// Downloads the model on first use, then loads it into memory.
    func load(_ model: String) async throws {
        if loadedModel == model, kit != nil { return }
        kit = nil
        loadedModel = nil
        // The mel stage must stay off the GPU: iOS forbids GPU work in the
        // background, and dictation runs while another app is in front.
        let config = WhisperKitConfig(model: model, computeOptions: ModelComputeOptions(melCompute: .cpuOnly))
        kit = try await WhisperKit(config)
        loadedModel = model
    }

    /// Frees the model's memory; it reloads on the next dictation.
    func unload() {
        kit = nil
        loadedModel = nil
    }

    func transcribe(_ samples: [Float], model: String, language: String) async throws -> String {
        try await load(model)
        guard let kit else { throw DictationError.message("Whisper model is not loaded") }
        let multilingual = !model.hasSuffix(".en")
        let options = DecodingOptions(language: multilingual ? language : "en")
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        return results.map { $0.text }.joined(separator: " ")
    }
}

// MARK: - Bring-your-own-key transcription (OpenAI-compatible)

enum OpenAICompatible {
    static func endpoint(_ base: String, _ path: String) throws -> URL {
        let trimmed = base.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: trimmed + "/" + path), url.scheme?.hasPrefix("http") == true else {
            throw DictationError.message("The API base URL is not valid")
        }
        return url
    }

    static func transcribe(_ samples: [Float], language: String) async throws -> String {
        let key = Keychain.get(Keychain.transcriptionKey)
        guard !key.isEmpty else { throw DictationError.message("Add your transcription API key in the app") }
        let url = try endpoint(Prefs.string(Prefs.apiBaseURL, default: Prefs.defaultAPIBaseURL), "audio/transcriptions")
        let model = Prefs.string(Prefs.apiModel, default: Prefs.defaultAPIModel)

        let boundary = "lazykeyboard-" + UUID().uuidString
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("response_format", "json")
        if !language.isEmpty { field("language", language) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(WAV.encode(samples, sampleRate: Int(AudioRecorder.sampleRate)))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        let json = try await HTTP.sendJSON(request, body: body)
        guard let text = json["text"] as? String else {
            throw DictationError.message("The transcription API returned no text")
        }
        return text
    }
}

enum HTTP {
    static func sendJSON(_ request: URLRequest, body: Data) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let detail = (json["error"] as? [String: Any])?["message"] as? String
            throw DictationError.message("API error \(code)" + (detail.map { ": " + $0 } ?? ""))
        }
        return json
    }
}
