import AVFoundation
import SwiftUI

/// Owns the microphone session and answers the keyboard's start / stop / cancel
/// commands, including while the app is in the background.
@MainActor
final class DictationService: ObservableObject {
    static let shared = DictationService()

    @Published private(set) var state: DictationState = .idle
    @Published private(set) var sessionActive = false
    @Published private(set) var lastTranscript = ""
    @Published private(set) var lastError: String?
    /// True when recording was started by the keyboard, so the UI can say "go back".
    @Published var startedFromKeyboard = false
    /// Goes up on every cancel, so a transcription already running is thrown away.
    private var cancelCount = 0

    private let recorder = AudioRecorder()
    private var heartbeat: Timer?
    private var micWasRunning = false
    private var recordingID: String?
    private var idleSince = Date()
    private var observers: [NSObjectProtocol] = []
    private var liveTask: Task<Void, Never>?
    /// One line on how the live preview is doing; the keyboard can display it.
    private var liveNote: String?

    private init() {
        for note in [DictationBridge.Note.start, .stop, .cancel] {
            DictationBridge.observe(note)
            observers.append(NotificationCenter.default.addObserver(
                forName: note.localName, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.handle(note) }
                })
        }
        // A call, Siri or a headphone change stops the engine. Recover on our own
        // so the keyboard never has to reopen the app.
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let began = raw == AVAudioSession.InterruptionType.began.rawValue
                Task { @MainActor in self?.interruption(began: began) }
            })
        for name in [Notification.Name.AVAudioEngineConfigurationChange, AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.recoverMicrophone() }
            })
        }
        // iOS kills background apps that hold a lot of memory. When it warns us,
        // drop the loaded speech model (hundreds of MB) rather than lose the session.
        observers.append(center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard self?.state != .transcribing else { return }
                    await LocalEngine.unloadAll()
                }
            })
        publishStatus(alive: false)
    }

    private func interruption(began: Bool) {
        guard sessionActive else { return }
        if began {
            // Keep what was said before the interruption.
            if state == .recording { stopAndTranscribe() }
        } else {
            recoverMicrophone()
        }
    }

    private func recoverMicrophone() {
        guard sessionActive, !recorder.engineRunning else { return }
        try? recorder.restart()
    }

    private func handle(_ note: DictationBridge.Note) {
        switch note {
        case .start: Task { await startRecording() }
        case .stop: stopAndTranscribe()
        case .cancel: cancel()
        default: break
        }
    }

    // MARK: Commands

    func startRecording() async {
        guard state == .idle || state == .error else { return }
        do {
            try await openSession()
            recorder.beginCapture()
            lastError = nil
            recordingID = UUID().uuidString
            // Clear the last recording's live text before the keyboard looks.
            DictationBridge.publish(partial: "", session: UUID().uuidString)
            setState(.recording)
            startLivePreview()
        } catch {
            fail(error)
        }
    }

    func stopAndTranscribe() {
        guard state == .recording else { return }
        liveTask?.cancel()
        let samples = recorder.endCapture()
        setState(.transcribing)
        let started = cancelCount
        Task {
            do {
                let text = try await TranscriptionPipeline.run(samples)
                guard started == cancelCount else { return }
                lastTranscript = text
                // Say so rather than silently inserting nothing.
                guard !text.isEmpty else {
                    throw DictationError.message("Didn't catch any speech")
                }
                DictationBridge.publish(result: text)
                setState(.idle)
                DictationBridge.post(.result)
            } catch {
                guard started == cancelCount else { return }
                fail(error)
            }
            startedFromKeyboard = false
            idleSince = Date()
            if Prefs.keepAlive == 0 { endSession("set to only while dictating") }
        }
    }

    func cancel() {
        cancelCount += 1
        guard state != .idle else { return }
        liveTask?.cancel()
        if state == .recording { _ = recorder.endCapture() }
        lastError = nil
        startedFromKeyboard = false
        idleSince = Date()
        setState(.idle)
    }

    /// While recording, keeps transcribing what has been said and hands it to the
    /// keyboard, so the words appear as you speak. Each pass starts only after the
    /// previous one finished, so a slow model just updates less often. Speech
    /// older than a few seconds is frozen at a pause, so a pass never has to
    /// re-hear more than the last stretch however long the dictation runs.
    private func startLivePreview() {
        liveTask?.cancel()
        liveNote = nil
        // Clear the last recording's text so the keyboard cannot mistake it for this one.
        DictationBridge.publish(partial: "", session: UUID().uuidString)
        guard Prefs.live else { liveNote = "live: off in the app"; return }
        // Not for API engines: every pass would be a paid upload.
        guard Prefs.currentEngine != .api else { liveNote = "live: not used with an API key"; return }
        liveNote = "live: waiting for speech"
        let session = UUID().uuidString
        let rate = Int(AudioRecorder.sampleRate)
        liveTask = Task { [weak self] in
            var frozenText = ""
            var windowStart = 0
            var heard = 0
            var passes = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let service = self, !Task.isCancelled, service.state == .recording else { return }
                let samples = service.recorder.snapshot()
                // Models need about a second of audio; then wait for half a second more each time.
                guard samples.count - windowStart >= rate, samples.count - heard >= rate / 2 else { continue }
                heard = samples.count

                // Freeze everything before a pause once the open stretch gets long.
                if samples.count - windowStart > rate * 10 {
                    let cut = DictationService.quietPoint(samples, from: windowStart + rate * 4, to: samples.count - rate * 2)
                    if let head = try? await TranscriptionPipeline.raw(Array(samples[windowStart..<cut])), !head.isEmpty {
                        frozenText += (frozenText.isEmpty ? "" : " ") + head
                    }
                    windowStart = cut
                    guard !Task.isCancelled, service.state == .recording else { return }
                }

                let began = Date()
                do {
                    let tail = try await TranscriptionPipeline.raw(Array(samples[windowStart...]))
                    passes += 1
                    let ms = Int(Date().timeIntervalSince(began) * 1000)
                    guard !Task.isCancelled, service.state == .recording else { return }
                    service.liveNote = "live: \(passes) passes, \(ms) ms"
                    let text = frozenText + (frozenText.isEmpty || tail.isEmpty ? "" : " ") + tail
                    guard !text.isEmpty else { continue }
                    DictationBridge.publish(partial: text, session: session)
                    DictationBridge.post(.partial)
                } catch {
                    service.liveNote = "live failed: \(error.localizedDescription)"
                }
            }
        }
    }

    /// The quietest tenth of a second in a range: the best place to split speech.
    private static func quietPoint(_ samples: [Float], from: Int, to: Int) -> Int {
        let frame = Int(AudioRecorder.sampleRate / 10)
        var best = from
        var bestEnergy = Float.infinity
        var start = from
        while start + frame <= to {
            var energy: Float = 0
            for i in start..<(start + frame) { energy += samples[i] * samples[i] }
            if energy < bestEnergy {
                bestEnergy = energy
                best = start + frame / 2
            }
            start += frame / 2
        }
        return best
    }

    func endSession(_ why: String = "closed in the app") {
        heartbeat?.invalidate()
        heartbeat = nil
        recorder.stop()
        sessionActive = false
        LifeLog.shared.session = false
        LifeLog.shared.add("Mic session ended: \(why)")
        if state != .transcribing { state = .idle }
        publishStatus(alive: false)
        DictationBridge.post(.stateChanged)
    }

    // MARK: Session

    private func openSession() async throws {
        guard !sessionActive else { return }
        guard await AudioRecorder.requestPermission() else {
            throw DictationError.message("Microphone access is off. Enable it in Settings › Lazy Keyboard.")
        }
        try recorder.start()
        sessionActive = true
        micWasRunning = true
        LifeLog.shared.session = true
        LifeLog.shared.add("Mic session opened")
        idleSince = Date()
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard sessionActive else { return }
        let limit = Prefs.keepAlive
        if limit >= 0, state == .idle, Date().timeIntervalSince(idleSince) > limit * 60 {
            endSession("keep-ready time ran out")
            return
        }
        // Retries every second until iOS gives the microphone back.
        recoverMicrophone()
        let running = recorder.engineRunning
        if running != micWasRunning {
            micWasRunning = running
            LifeLog.shared.add(running ? "Microphone running again" : "Microphone stopped while the session is open",
                               alert: !running)
        }
        publishStatus(alive: recorder.engineRunning)
    }

    private func setState(_ new: DictationState) {
        state = new
        LifeLog.shared.dictation = new.rawValue
        publishStatus(alive: sessionActive)
        DictationBridge.post(.stateChanged)
    }

    private func publishStatus(alive: Bool) {
        DictationBridge.status = DictationStatus(
            state: state, error: lastError, heartbeat: alive ? Date() : .distantPast,
            live: state == .recording ? liveNote : nil, recording: recordingID)
    }

    private func fail(_ error: Error) {
        lastError = error.localizedDescription
        _ = recorder.endCapture()
        setState(.error)
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if state == .error { setState(.idle) }
        }
    }
}
