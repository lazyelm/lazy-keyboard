import Foundation

/// A keyboard extension cannot use the microphone, so the app records and
/// transcribes while the keyboard drives it: Darwin notifications carry the
/// commands, small files in the shared container carry state and results.
enum DictationState: String, Codable {
    case idle, recording, transcribing, error
}

struct DictationStatus: Codable {
    var state: DictationState = .idle
    var error: String?
    /// Rewritten every second while the app's microphone session is running.
    var heartbeat: Date = .distantPast
    /// How the live preview is doing, for the diagnostics display.
    var live: String?
    /// Changes with every recording, so a keyboard can tell its own from another.
    var recording: String?

    var sessionAlive: Bool { abs(Date().timeIntervalSince(heartbeat)) < 3 }
}

struct DictationResult: Codable {
    var id: String
    var text: String
    var date: Date
}

/// What has been heard so far in the recording that is still running.
struct DictationPartial: Codable {
    /// Changes with every recording.
    var session: String
    var text: String
    var date: Date
}

/// Which app the keyboard was in when it had to open this one, so the app can
/// send the user back there. Either part may be missing: iOS does not always
/// let a keyboard see its host.
struct HostInfo: Codable {
    static let file = "dictation-host.json"
    var bundle: String?
    var pid: Int?
    var date: Date
}

enum DictationBridge {
    enum Note: String, CaseIterable {
        case start, stop, cancel, stateChanged, result, partial

        var darwinName: String { "app.lazykeyboard.dictation." + rawValue }
        var localName: Notification.Name { Notification.Name(darwinName) }
    }

    private static let statusFile = "dictation-status.json"
    private static let resultFile = "dictation-result.json"
    private static let partialFile = "dictation-partial.json"
    private static let consumedKey = "consumedDictationResult"
    private static var observed = Set<String>()

    static var status: DictationStatus {
        get { SharedStore.read(DictationStatus.self, from: statusFile) ?? DictationStatus() }
        set { SharedStore.write(newValue, to: statusFile) }
    }

    static func publish(partial text: String, session: String) {
        SharedStore.write(DictationPartial(session: session, text: text, date: Date()), to: partialFile)
    }

    /// The live transcript, if one was written in the last few seconds.
    static var partial: DictationPartial? {
        guard let partial = SharedStore.read(DictationPartial.self, from: partialFile),
              Date().timeIntervalSince(partial.date) < 15 else { return nil }
        return partial
    }

    static func publish(result text: String) {
        SharedStore.write(DictationResult(id: UUID().uuidString, text: text, date: Date()), to: resultFile)
    }

    /// Returns a result exactly once per process that asks. One older than
    /// `maxAge` seconds is used up without being returned.
    static func takeResult(maxAge: TimeInterval = 120) -> String? {
        guard let result = SharedStore.read(DictationResult.self, from: resultFile),
              UserDefaults.standard.string(forKey: consumedKey) != result.id else { return nil }
        UserDefaults.standard.set(result.id, forKey: consumedKey)
        return Date().timeIntervalSince(result.date) < maxAge ? result.text : nil
    }

    static func post(_ note: Note) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(note.darwinName as CFString), nil, nil, true)
    }

    /// Re-broadcasts the cross-process notification on NotificationCenter.default
    /// under `note.localName`.
    static func observe(_ note: Note) {
        guard observed.insert(note.darwinName).inserted else { return }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil,
            { _, _, name, _, _ in
                guard let name = name else { return }
                let local = Notification.Name(name.rawValue as String)
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: local, object: nil)
                }
            },
            note.darwinName as CFString, nil, .deliverImmediately)
    }
}
