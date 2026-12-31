import Foundation

enum KeyHeight: String, CaseIterable, Codable {
    case compact, normal, tall

    var displayName: String { rawValue.capitalized }
    var points: CGFloat {
        switch self {
        case .compact: return 44
        case .normal: return 50
        case .tall: return 57
        }
    }
}

enum Handedness: String, CaseIterable, Codable {
    case center, left, right

    var displayName: String {
        switch self {
        case .center: return "Full width"
        case .left: return "Left hand"
        case .right: return "Right hand"
        }
    }
}

/// Edited in the app, read by the keyboard each time it appears.
struct KeyboardSettings: Codable, Equatable {
    var layout: LayoutID = .qwerty
    var numberRow = false
    var keyHeight: KeyHeight = .normal
    var handedness: Handedness = .center
    var autocorrect = true
    var autoCapitalize = true
    var doubleSpacePeriod = true
    var haptics = true
    /// Let likely next letters win touches that land between two keys.
    var smartTouch = true

    private static let file = "keyboard-settings.json"

    static func load() -> KeyboardSettings {
        SharedStore.read(KeyboardSettings.self, from: file) ?? KeyboardSettings()
    }

    func save() {
        SharedStore.write(self, to: KeyboardSettings.file)
    }
}
