import AVFoundation
import MetricKit
import SwiftUI
import os

/// A record of when this app was running, paused or stopped, kept so that the
/// times iOS shuts the microphone session down can be seen and explained.
///
/// iOS gives no notice when it kills an app. What can be done is to leave a
/// "still alive" mark every few seconds and, at the next start, read the last
/// one: it says when the app stopped running and what it was doing.
@MainActor
final class LifeLog: NSObject, ObservableObject {
    static let shared = LifeLog()

    struct Entry: Codable, Identifiable {
        var id = UUID()
        var date: Date
        var text: String
        /// Something that went wrong, shown in red.
        var alert = false
    }

    private struct Pulse: Codable {
        var seen: Date
        var background: Bool
        var backgroundSince: Date?
        var session: Bool
        var state: String
        var memoryMB: Int
        var build: String
        /// Set when iOS said the app was about to quit.
        var ended: String?
    }

    @Published private(set) var entries: [Entry] = []

    /// Kept up to date by the dictation service.
    var session = false
    var dictation = "idle"

    private let defaults = UserDefaults.standard
    private let entriesKey = "lifeLogEntries"
    private let pulseKey = "lifeLogPulse"
    private var tokens: [NSObjectProtocol] = []
    private var timer: Timer?
    private var lastTick = Date()
    private var background = false
    private var backgroundSince: Date?
    private var ended: String?

    private static let build: String = {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleShortVersionString"] as? String) ?? "?"
    }()

    private override init() {
        super.init()
        if let data = defaults.data(forKey: entriesKey),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        }
        reviewLastRun()
        add("App started (version \(LifeLog.build)), using \(LifeLog.memoryMB()) MB")
        observe()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        savePulse()
        MXMetricManager.shared.add(self)
    }

    // MARK: Recording

    func add(_ text: String, alert: Bool = false) {
        entries.append(Entry(date: Date(), text: text, alert: alert))
        if entries.count > 300 { entries.removeFirst(entries.count - 300) }
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: entriesKey) }
        savePulse()
    }

    func clear() {
        entries = []
        defaults.removeObject(forKey: entriesKey)
    }

    /// The whole log as text, oldest first, for pasting somewhere.
    var exported: String {
        entries.map { LifeLog.stamp($0.date) + "  " + ($0.alert ? "! " : "") + $0.text }.joined(separator: "\n")
    }

    /// The most recent thing that went wrong.
    var lastAlert: Entry? { entries.last { $0.alert } }

    private func savePulse() {
        let pulse = Pulse(seen: Date(), background: background, backgroundSince: backgroundSince,
                          session: session, state: dictation, memoryMB: LifeLog.memoryMB(),
                          build: LifeLog.build, ended: ended)
        if let data = try? JSONEncoder().encode(pulse) { defaults.set(data, forKey: pulseKey) }
    }

    /// Works out from the last "still alive" mark how the previous run ended.
    private func reviewLastRun() {
        guard let data = defaults.data(forKey: pulseKey),
              let last = try? JSONDecoder().decode(Pulse.self, from: data) else {
            add("Log started")
            return
        }
        let gap = Date().timeIntervalSince(last.seen)
        var detail = "Last alive \(LifeLog.stamp(last.seen)), \(LifeLog.span(gap)) before this start. It was "
        if last.background {
            let since = last.backgroundSince.map { LifeLog.span(last.seen.timeIntervalSince($0)) } ?? "some time"
            detail += "in the background for \(since)"
        } else {
            detail += "on screen"
        }
        detail += ", mic session \(last.session ? "on" : "off"), \(last.state), using \(last.memoryMB) MB."

        if let ended = last.ended {
            add("Last run was closed with notice (\(ended)). " + detail)
        } else if ProcessInfo.processInfo.systemUptime < gap - 5 {
            add("The phone restarted since the last run. " + detail)
        } else if last.build != LifeLog.build {
            add("The app was updated (\(last.build) to \(LifeLog.build)), which stops it. " + detail)
        } else if last.background, !last.session {
            add("Last run was paused and later removed by iOS. Normal while the mic session is off. " + detail)
        } else {
            add("iOS stopped the app with no notice (or it crashed). " + detail, alert: true)
        }
    }

    private func tick() {
        let now = Date()
        let gap = now.timeIntervalSince(lastTick)
        lastTick = now
        // The timer fires every 5 s while the app runs. A long gap means no code
        // ran at all: iOS had the app frozen.
        if gap > 20 {
            add("App was frozen by iOS for \(LifeLog.span(gap)) (mic session \(session ? "on" : "off"))",
                alert: session)
        } else {
            savePulse()
        }
    }

    // MARK: System events

    private func watch(_ name: Notification.Name, _ handler: @escaping @MainActor (Notification) -> Void) {
        tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { handler(note) }
        })
    }

    private func observe() {
        watch(UIApplication.didEnterBackgroundNotification) { [weak self] _ in
            guard let self else { return }
            self.background = true
            self.backgroundSince = Date()
            self.add("Went to the background, mic session \(self.session ? "on" : "off"), using \(LifeLog.memoryMB()) MB")
        }
        watch(UIApplication.willEnterForegroundNotification) { [weak self] _ in
            guard let self else { return }
            let away = self.backgroundSince.map { LifeLog.span(Date().timeIntervalSince($0)) } ?? "?"
            self.background = false
            self.backgroundSince = nil
            self.add("Opened again after \(away) in the background")
        }
        watch(UIApplication.willTerminateNotification) { [weak self] _ in
            guard let self else { return }
            self.ended = "swiped away, or shut down by iOS"
            self.add("iOS says the app is quitting (swiped away, or shut down)")
        }
        watch(UIApplication.didReceiveMemoryWarningNotification) { [weak self] _ in
            self?.add("Memory warning from iOS: using \(LifeLog.memoryMB()) MB, \(LifeLog.headroomMB()) MB left before its limit",
                      alert: true)
        }
        watch(UIApplication.protectedDataWillBecomeUnavailableNotification) { [weak self] _ in
            self?.add("Phone locked")
        }
        watch(UIApplication.protectedDataDidBecomeAvailableNotification) { [weak self] _ in
            self?.add("Phone unlocked")
        }
        watch(AVAudioSession.interruptionNotification) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if type == AVAudioSession.InterruptionType.began.rawValue {
                let reason = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
                let why: String
                switch reason ?? 0 {
                case 1: why = "iOS had paused the app"
                case 2: why = "the microphone was muted"
                case 4: why = "the audio route went away"
                default: why = "a call, Siri or another app took the microphone"
                }
                self?.add("Microphone interrupted: \(why)", alert: true)
            } else {
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                self?.add("Microphone interruption over" + (options & 1 == 1 ? "" : " (iOS did not offer to resume)"))
            }
        }
        watch(AVAudioSession.mediaServicesWereLostNotification) { [weak self] _ in
            self?.add("iOS audio system stopped", alert: true)
        }
        watch(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in
            self?.add("iOS audio system restarted", alert: true)
        }
    }

    // MARK: Helpers

    /// Memory iOS counts against this app, the figure its limit applies to.
    nonisolated static func memoryMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int(info.phys_footprint / 1_048_576)
    }

    /// How much more it may use before iOS kills it.
    nonisolated static func headroomMB() -> Int {
        Int(os_proc_available_memory() / 1_048_576)
    }

    nonisolated static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d HH:mm:ss"
        return formatter.string(from: date)
    }

    nonisolated static func span(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        if s < 90 { return "\(s) s" }
        if s < 5400 { return "\(s / 60) min" }
        return String(format: "%.1f h", Double(s) / 3600)
    }
}

/// iOS's own count of why it ended the app in the background. It arrives about
/// once a day, covering the day before.
extension LifeLog: MXMetricManagerSubscriber {
    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        var lines: [String] = []
        for payload in payloads {
            guard let exits = payload.applicationExitMetrics else { continue }
            let b = exits.backgroundExitData
            let crashes = b.cumulativeBadAccessExitCount + b.cumulativeAbnormalExitCount
                + b.cumulativeIllegalInstructionExitCount
            let counts: [(String, Int)] = [
                ("over iOS's memory limit", b.cumulativeMemoryResourceLimitExitCount),
                ("phone short of memory", b.cumulativeMemoryPressureExitCount),
                ("too much processor use", b.cumulativeCPUResourceLimitExitCount),
                ("too slow to respond", b.cumulativeAppWatchdogExitCount),
                ("background time ran out", b.cumulativeBackgroundTaskAssertionTimeoutExitCount),
                ("held a locked file", b.cumulativeSuspendedWithLockedFileExitCount),
                ("crashed", crashes),
                ("normal exit", b.cumulativeNormalAppExitCount),
            ]
            let parts = counts.filter { $0.1 > 0 }.map { "\($0.1) × \($0.0)" }
            guard !parts.isEmpty else { continue }
            lines.append("iOS report for \(LifeLog.stamp(payload.timeStampBegin)) to \(LifeLog.stamp(payload.timeStampEnd)), "
                         + "background exits: " + parts.joined(separator: ", "))
        }
        guard !lines.isEmpty else { return }
        Task { @MainActor in
            for line in lines { LifeLog.shared.add(line, alert: true) }
        }
    }
}

/// The row on the main screen: the last problem, and a way into the full log.
struct LifeLogRow: View {
    @ObservedObject var log: LifeLog

    var body: some View {
        NavigationLink {
            LifeLogView(log: log)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Background log")
                if let alert = log.lastAlert {
                    Text(LifeLog.stamp(alert.date) + ": " + alert.text)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .lineLimit(3)
                } else {
                    Text("No problems recorded")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct LifeLogView: View {
    @ObservedObject var log: LifeLog
    @State private var copied = false

    var body: some View {
        List {
            Section {
                Button(copied ? "Copied" : "Copy log") {
                    UIPasteboard.general.string = log.exported
                    copied = true
                }
                Button("Clear log", role: .destructive) {
                    log.clear()
                    copied = false
                }
            } footer: {
                Text("Newest first. Red lines are when iOS stopped, froze or interrupted the app. iOS gives no notice when it kills an app, so a kill is worked out at the next start from the last moment the app was seen running.")
            }
            Section {
                ForEach(log.entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LifeLog.stamp(entry.date))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(entry.text)
                            .font(.footnote)
                            .foregroundStyle(entry.alert ? Color.red : Color.primary)
                    }
                }
            }
        }
        .navigationTitle("Background log")
        .navigationBarTitleDisplayMode(.inline)
    }
}
