import Foundation

enum KeyHeight: String, CaseIterable, Codable {
    case compact, normal, tall

    var displayName: String { rawValue.capitalized }
    var points: CGFloat {
        switch self {
        // Normal matches the row spacing of the iPhone's own keyboard, so thumbs
        // trained on it land on the same rows here.
        case .compact: return 48
        case .normal: return 54
        case .tall: return 60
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
    /// Shows a running count of touches received and letters typed.
    var touchDebug = false

    init() {}

    /// Settings saved by an older build lack newer fields; keep the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = KeyboardSettings()
        layout = try c.decodeIfPresent(LayoutID.self, forKey: .layout) ?? d.layout
        numberRow = try c.decodeIfPresent(Bool.self, forKey: .numberRow) ?? d.numberRow
        keyHeight = try c.decodeIfPresent(KeyHeight.self, forKey: .keyHeight) ?? d.keyHeight
        handedness = try c.decodeIfPresent(Handedness.self, forKey: .handedness) ?? d.handedness
        autocorrect = try c.decodeIfPresent(Bool.self, forKey: .autocorrect) ?? d.autocorrect
        autoCapitalize = try c.decodeIfPresent(Bool.self, forKey: .autoCapitalize) ?? d.autoCapitalize
        doubleSpacePeriod = try c.decodeIfPresent(Bool.self, forKey: .doubleSpacePeriod) ?? d.doubleSpacePeriod
        haptics = try c.decodeIfPresent(Bool.self, forKey: .haptics) ?? d.haptics
        smartTouch = try c.decodeIfPresent(Bool.self, forKey: .smartTouch) ?? d.smartTouch
        touchDebug = try c.decodeIfPresent(Bool.self, forKey: .touchDebug) ?? d.touchDebug
    }

    private static let file = "keyboard-settings.json"

    static func load() -> KeyboardSettings {
        SharedStore.read(KeyboardSettings.self, from: file) ?? KeyboardSettings()
    }

    func save() {
        SharedStore.write(self, to: KeyboardSettings.file)
    }
}
