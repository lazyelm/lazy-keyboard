import SwiftUI

/// After the keyboard has had to open this app to start the microphone, sends
/// the user back to the app they were typing in.
///
/// iOS has no supported way to do this. Two things are needed and both lean on
/// parts of iOS that are not public, so every step is checked before use and
/// its outcome goes into the background log:
///  1. which app the keyboard was in: the keyboard passes it along when iOS
///     lets it see it; otherwise this app watches iOS's own keyboard state;
///  2. reopening that app by its identifier.
/// When either fails the "swipe back" hint on screen is what is left.
@MainActor
enum ReturnToHost {
    nonisolated static let enabledKey = "autoReturn"

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) == nil ? true : UserDefaults.standard.bool(forKey: enabledKey)
    }

    private static var running = false

    static func run(_ dictation: DictationService) async {
        guard enabled, !running else { return }
        running = true
        defer { running = false }
        let log = LifeLog.shared
        let own = Bundle.main.bundleIdentifier ?? ""

        var host: String?
        if let info = SharedStore.read(HostInfo.self, from: HostInfo.file),
           Date().timeIntervalSince(info.date) < 15 {
            host = info.bundle
            log.add("Return: keyboard reported app \(info.bundle ?? "unknown") (process \(info.pid.map(String.init) ?? "unknown"))")
        } else {
            log.add("Return: no report from the keyboard")
        }
        if host == nil {
            host = await observedHost(ignoring: own)
            log.add("Return: iOS keyboard state says \(host ?? "nothing")")
        }
        guard let host, !host.isEmpty, !host.hasPrefix(own) else {
            log.add("Return: could not tell which app to go back to")
            return
        }
        // The recording must be running before this app leaves the screen.
        for _ in 0..<20 where dictation.state != .recording {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard dictation.state == .recording else {
            log.add("Return: recording had not started, staying here")
            return
        }
        let asked = reopen(host)
        log.add(asked ? "Return: asked iOS to reopen \(host)" : "Return: iOS would not reopen \(host)", alert: !asked)
    }

    /// Opens an app by its identifier, as the Home Screen does: it resumes where
    /// it was left.
    private static func reopen(_ bundle: String) -> Bool {
        guard let type = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else { return false }
        let shared = NSSelectorFromString("defaultWorkspace")
        guard type.responds(to: shared),
              let workspace = type.perform(shared)?.takeUnretainedValue() as? NSObject else { return false }
        let open = NSSelectorFromString("openApplicationWithBundleID:")
        guard workspace.responds(to: open) else { return false }
        // Answers yes or no, which arrives here as a non-zero or zero value.
        return workspace.perform(open, with: bundle) != nil
    }

    /// Asks iOS's keyboard bookkeeping which app the keyboard was last shown
    /// in. It settles a moment after this app comes to the front.
    private static func observedHost(ignoring own: String) async -> String? {
        let watcher = HostWatcher()
        guard watcher.start() else { return nil }
        defer { watcher.stop() }
        for _ in 0..<20 {
            if let seen = watcher.latest, !seen.isEmpty, !seen.hasPrefix(own) { return seen }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }
}

private final class HostWatcher: NSObject {
    private(set) var latest: String?
    private var target: NSObject?

    func start() -> Bool {
        guard let type = NSClassFromString("_UIRemoteKeyboards") as? NSObject.Type else { return false }
        let shared = NSSelectorFromString("sharedRemoteKeyboards")
        guard type.responds(to: shared),
              let keyboards = type.perform(shared)?.takeUnretainedValue() as? NSObject,
              keyboards.responds(to: NSSelectorFromString("currentState")) else { return false }
        target = keyboards
        keyboards.addObserver(self, forKeyPath: "currentState", options: [.initial, .new], context: nil)
        return true
    }

    func stop() {
        target?.removeObserver(self, forKeyPath: "currentState")
        target = nil
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard let state = change?[.newKey] as? NSObject else { return }
        let source = NSSelectorFromString("sourceBundleIdentifier")
        guard state.responds(to: source),
              let bundle = state.perform(source)?.takeUnretainedValue() as? String else { return }
        latest = bundle
    }
}
