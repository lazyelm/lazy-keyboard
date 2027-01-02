import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var dictation: DictationService
    @State private var keyboard = KeyboardSettings.load()
    @State private var scratch = ""

    @AppStorage(Prefs.engine) private var engine = TranscriptionEngine.apple.rawValue
    @AppStorage(Prefs.language) private var language = "en"
    @AppStorage(Prefs.localModel) private var localModel = ModelCatalog.defaultID
    @AppStorage(Prefs.apiBaseURL) private var apiBaseURL = Prefs.defaultAPIBaseURL
    @AppStorage(Prefs.apiModel) private var apiModel = Prefs.defaultAPIModel
    @AppStorage(Prefs.cleanupMode) private var cleanupMode = CleanupMode.off.rawValue
    @AppStorage(Prefs.cleanupModel) private var cleanupModel = Prefs.defaultClaudeModel
    @AppStorage(Prefs.cleanupBaseURL) private var cleanupBaseURL = Prefs.defaultAPIBaseURL
    @AppStorage(Prefs.cleanupChatModel) private var cleanupChatModel = Prefs.defaultChatModel
    @AppStorage(Prefs.keepAliveMinutes) private var keepAlive = -1.0
    @AppStorage(Prefs.livePreview) private var livePreview = true
    @AppStorage(ReturnToHost.enabledKey) private var autoReturn = true

    var body: some View {
        NavigationStack {
            Form {
                if dictation.startedFromKeyboard, dictation.state == .recording {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Recording", systemImage: "mic.fill")
                                .font(.headline)
                                .foregroundStyle(.red)
                            Text("Swipe back to the app you were typing in (or tap ‹ at the top left), then tap the stop button on the keyboard.")
                                .font(.subheadline)
                        }
                        .padding(.vertical, 4)
                    }
                }
                dictationSection
                setupSection
                Section("Try it") {
                    TextField("Type or dictate here…", text: $scratch, axis: .vertical)
                        .lineLimit(3...8)
                }
                keyboardSection
                engineSection
                cleanupSection
                Section {
                    Toggle("Type while I speak", isOn: $livePreview)
                } header: {
                    Text("Live dictation")
                } footer: {
                    Text("Words appear in the text field as you talk and are revised as the model hears more. The final pass (and cleanup, if on) replaces them when you stop. Works with Apple and local models; with your own API key the text arrives when you stop.")
                }
                Section {
                    Picker("Keep microphone ready", selection: $keepAlive) {
                        Text("Always").tag(-1.0)
                        Text("30 minutes").tag(30.0)
                        Text("5 minutes").tag(5.0)
                        Text("Only while dictating").tag(0.0)
                    }
                    Toggle("Go back to the app I was typing in", isOn: $autoReturn)
                    LifeLogRow(log: LifeLog.shared)
                } header: {
                    Text("Background session")
                } footer: {
                    Text("With Always, the mic key works from any app without ever opening this one, until the phone restarts or you swipe this app away. iOS shows its orange microphone dot the whole time and it uses some battery; nothing is recorded or sent until you tap the mic key.")
                }
            }
            .navigationTitle("Lazy Keyboard")
            .onChange(of: keyboard) { _, new in new.save() }
        }
    }

    // MARK: Sections

    private var dictationSection: some View {
        Section("Dictation") {
            HStack {
                Button {
                    if dictation.state == .recording {
                        dictation.stopAndTranscribe()
                    } else {
                        Task { await dictation.startRecording() }
                    }
                } label: {
                    Label(dictation.state == .recording ? "Stop" : "Test dictation",
                          systemImage: dictation.state == .recording ? "stop.circle.fill" : "mic.circle.fill")
                }
                .disabled(dictation.state == .transcribing)
                Spacer()
                Text(statusText).foregroundStyle(.secondary).font(.footnote)
            }
            if !dictation.lastTranscript.isEmpty {
                Text(dictation.lastTranscript).font(.callout).textSelection(.enabled)
            }
            if let error = dictation.lastError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            if dictation.sessionActive {
                Button("Close microphone session", role: .destructive) { dictation.endSession() }
            }
        }
    }

    private var statusText: String {
        switch dictation.state {
        case .recording: return "Listening…"
        case .transcribing: return "Transcribing…"
        case .error: return "Error"
        case .idle: return dictation.sessionActive ? "Ready" : "Idle"
        }
    }

    private var setupSection: some View {
        Section {
            Text("1. Settings › General › Keyboard › Keyboards › Add New Keyboard › Lazy Keyboard")
            Text("2. Tap Lazy Keyboard in that list and turn on Allow Full Access (needed for dictation and haptics).")
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            LabeledContent("Shared storage") {
                Text(SharedStore.isAvailable ? "OK" : "Unavailable")
                    .foregroundStyle(SharedStore.isAvailable ? .green : .red)
            }
        } header: {
            Text("Setup")
        } footer: {
            if !SharedStore.isAvailable {
                Text("The app and keyboard cannot share data (group \(AppGroup.identifier)). Settings and dictation will not reach the keyboard. Re-sign with App Groups enabled.")
            }
        }
    }

    private var keyboardSection: some View {
        Group {
        Section("Keyboard") {
            Picker("Layout", selection: $keyboard.layout) {
                ForEach(LayoutID.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Toggle("Number row", isOn: $keyboard.numberRow)
            Picker("Key height", selection: $keyboard.keyHeight) {
                ForEach(KeyHeight.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Picker("One-handed", selection: $keyboard.handedness) {
                ForEach(Handedness.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Toggle("Record diagnostics", isOn: $keyboard.touchDebug)
            Toggle("Alternate touch capture", isOn: $keyboard.altTouch)
        }
        Section {
            Button("Turn everything off") { keyboard.setAllProcessing(false) }
            Button("Turn everything on") { keyboard.setAllProcessing(true) }
            Toggle("Smart touch targets", isOn: $keyboard.smartTouch)
            Toggle("Autocorrect", isOn: $keyboard.autocorrect)
            Toggle("Word suggestions", isOn: $keyboard.suggestions)
            Toggle("iPhone spell check", isOn: $keyboard.systemSpellCheck)
            Toggle("Auto-capitalize", isOn: $keyboard.autoCapitalize)
            Toggle("Double-space for period", isOn: $keyboard.doubleSpacePeriod)
            Toggle("Key popups", isOn: $keyboard.keyPopups)
            Toggle("Hold for accents", isOn: $keyboard.longPressAccents)
            Toggle("Space bar cursor drag", isOn: $keyboard.spaceCursor)
            Toggle("Haptic feedback", isOn: $keyboard.haptics)
            Toggle("Key click sound", isOn: $keyboard.keySounds)
            Toggle("Edge touch fix", isOn: $keyboard.edgeTouchFix)
            Toggle("Dictation", isOn: $keyboard.dictation)
        } header: {
            Text("Processing")
        } footer: {
            Text("With everything off, a tap types the key under it and nothing else. Changes apply the next time the keyboard appears.")
        }
        }
    }

    private var engineSection: some View {
        Section {
            Picker("Engine", selection: $engine) {
                ForEach(TranscriptionEngine.allCases) { Text($0.displayName).tag($0.rawValue) }
            }
            TextField("Language code (en, es, de…)", text: $language)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            switch TranscriptionEngine(rawValue: engine) ?? .apple {
            case .apple:
                EmptyView()
            case .local:
                NavigationLink {
                    ModelPickerView()
                } label: {
                    LabeledContent("Model", value: ModelCatalog.model(localModel)?.name ?? "Choose…")
                }
            case .api:
                TextField("Base URL", text: $apiBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("Model", text: $apiModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecretField(title: "API key", account: Keychain.transcriptionKey)
                Button("Use Groq preset") {
                    apiBaseURL = "https://api.groq.com/openai/v1"
                    apiModel = "whisper-large-v3-turbo"
                }
            }
        } header: {
            Text("Transcription")
        } footer: {
            switch TranscriptionEngine(rawValue: engine) ?? .apple {
            case .apple: Text("Runs on this iPhone with Apple's recognizer. Nothing to download.")
            case .local: Text("Runs on this iPhone. Pick from Parakeet and Whisper models; each downloads once, then works offline.")
            case .api: Text("Audio is sent to the server above using your key. Works with any OpenAI-compatible /audio/transcriptions endpoint.")
            }
        }
    }

    private var cleanupSection: some View {
        Section {
            Picker("AI cleanup", selection: $cleanupMode) {
                ForEach(CleanupMode.allCases) { Text($0.displayName).tag($0.rawValue) }
            }
            switch CleanupMode(rawValue: cleanupMode) ?? .off {
            case .off:
                EmptyView()
            case .anthropic:
                TextField("Model", text: $cleanupModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecretField(title: "Anthropic API key", account: Keychain.anthropicKey)
            case .openAICompatible:
                TextField("Base URL", text: $cleanupBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("Model", text: $cleanupChatModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecretField(title: "API key", account: Keychain.cleanupKey)
            }
        } header: {
            Text("Polish")
        } footer: {
            Text("Optional. Sends the transcript (text only) to a language model to fix punctuation and remove filler words and false starts.")
        }
    }
}

/// Secure field backed by the keychain.
struct SecretField: View {
    let title: String
    let account: String
    @State private var value = ""
    @State private var loaded = false

    var body: some View {
        SecureField(title, text: $value)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onAppear {
                value = Keychain.get(account)
                loaded = true
            }
            .onChange(of: value) { _, new in
                if loaded { Keychain.set(new, for: account) }
            }
    }
}
