import Foundation

/// The app and the keyboard talk through a shared App Group container.
/// Sideloading tools re-sign the app and usually rename the group (for example
/// by appending the signer's team ID), so the real name is discovered at runtime.
enum AppGroup {
    static let declared = "group.app.lazykeyboard"

    static let identifier: String = {
        func pick(_ groups: [String]) -> String? {
            groups.first { $0.contains("lazykeyboard") } ?? groups.first
        }
        // AltStore / SideStore record the renamed groups here.
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let group = pick(groups) {
            return group
        }
        if let group = pick(provisionedGroups()) { return group }
        return declared
    }()

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// Reads the group list out of the provisioning profile embedded by the signer.
    private static func provisionedGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)),
              start.lowerBound < end.upperBound,
              let plist = try? PropertyListSerialization.propertyList(
                from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups
    }
}

/// Small JSON files in the shared container. File writes are atomic and visible
/// to the other process immediately, unlike shared UserDefaults.
enum SharedStore {
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    /// Proved by writing a file and reading it back. Asking the system whether
    /// the folder is writable answers "no" for a container that works fine.
    static var isAvailable: Bool {
        if works { return true }
        guard let url = AppGroup.containerURL?.appendingPathComponent("storage-check.txt") else { return false }
        let mark = Data("ok".utf8)
        works = (try? mark.write(to: url, options: .atomic)) != nil && (try? Data(contentsOf: url)) == mark
        return works
    }
    private static var works = false

    static func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let url = AppGroup.containerURL?.appendingPathComponent(name),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    @discardableResult
    static func write<T: Encodable>(_ value: T, to name: String) -> Bool {
        guard let url = AppGroup.containerURL?.appendingPathComponent(name),
              let data = try? encoder.encode(value) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}
