import Foundation
import CoreGraphics

public enum LayoutID: String, CaseIterable, Codable, Sendable {
    case qwerty, colemak, azerty

    public var displayName: String {
        switch self {
        case .qwerty: return "QWERTY"
        case .colemak: return "Colemak"
        case .azerty: return "AZERTY"
        }
    }

    var letterRows: [String] {
        switch self {
        case .qwerty: return ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        case .colemak: return ["qwfpgjluy", "arstdhneio", "zxcvbkm"]
        case .azerty: return ["azertyuiop", "qsdfghjklm", "wxcvbn"]
        }
    }
}

public enum KeyboardPage: Equatable, Sendable {
    case letters, numbers, symbols
}

public enum KeyKind: Equatable, Sendable {
    case character(String)
    case shift, backspace, space, returnKey, globe, mic
    case page(KeyboardPage)
}

public struct Key: Equatable, Sendable {
    public var kind: KeyKind
    /// Width in key units (a letter key is 1 unit; a row is 10 units wide).
    public var units: CGFloat
    /// Flexible keys share whatever width is left in their row.
    public var flex: Bool

    public init(_ kind: KeyKind, units: CGFloat = 1, flex: Bool = false) {
        self.kind = kind
        self.units = units
        self.flex = flex
    }

    public var character: String? {
        if case .character(let s) = kind { return s }
        return nil
    }
}

public struct KeyFrame: Sendable {
    public var key: Key
    /// Where the key is drawn.
    public var frame: CGRect
    /// The area that counts as this key. Same as `frame`, except that the keys at
    /// the ends of a short row (A and L) also own the empty space beside them.
    public var hit: CGRect
    public var row: Int

    public var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}

public enum LayoutEngine {
    public static let columns: CGFloat = 10

    public static func rows(layout: LayoutID, page: KeyboardPage, numberRow: Bool,
                            showGlobe: Bool, showMic: Bool) -> [[Key]] {
        var rows: [[Key]] = []
        func chars(_ s: String) -> [Key] { s.map { Key(.character(String($0))) } }

        switch page {
        case .letters:
            let letters = layout.letterRows
            if numberRow { rows.append(chars("1234567890")) }
            rows.append(chars(letters[0]))
            rows.append(chars(letters[1]))
            rows.append([Key(.shift, units: 1.3, flex: true)] + chars(letters[2])
                        + [Key(.backspace, units: 1.3, flex: true)])
        case .numbers:
            rows.append(chars("1234567890"))
            rows.append(chars("-/:;()$&@\""))
            rows.append([Key(.page(.symbols), units: 1.3, flex: true)] + chars(".,?!'")
                        + [Key(.backspace, units: 1.3, flex: true)])
        case .symbols:
            rows.append(chars("[]{}#%^*+="))
            rows.append(chars("_\\|~<>€£¥•"))
            rows.append([Key(.page(.numbers), units: 1.3, flex: true)] + chars(".,?!'")
                        + [Key(.backspace, units: 1.3, flex: true)])
        }

        var bottom: [Key] = [Key(.page(page == .letters ? .numbers : .letters), units: 1.3)]
        if showGlobe { bottom.append(Key(.globe, units: 1.1)) }
        if showMic { bottom.append(Key(.mic, units: 1.2)) }
        bottom.append(Key(.space, units: 2.5, flex: true))
        bottom.append(Key(.character(page == .letters ? "." : ","), units: 1))
        bottom.append(Key(.returnKey, units: 2))
        rows.append(bottom)
        return rows
    }

    /// Lays keys out edge to edge so every point of the keyboard belongs to a key.
    public static func frames(rows: [[Key]], in size: CGSize) -> [KeyFrame] {
        guard !rows.isEmpty, size.width > 0, size.height > 0 else { return [] }
        let unit = size.width / columns
        let rowHeight = size.height / CGFloat(rows.count)
        var result: [KeyFrame] = []
        for (r, row) in rows.enumerated() {
            let used = row.reduce(CGFloat(0)) { $0 + $1.units }
            let flexCount = CGFloat(row.filter { $0.flex }.count)
            let spare = max(0, columns - used)
            let extra = flexCount > 0 ? spare / flexCount : 0
            var x = flexCount > 0 ? 0 : spare / 2 * unit
            for key in row {
                let w = (key.units + (key.flex ? extra : 0)) * unit
                let frame = CGRect(x: x, y: CGFloat(r) * rowHeight, width: w, height: rowHeight)
                result.append(KeyFrame(key: key, frame: frame, hit: frame, row: r))
                x += w
            }
            // No dead zones: stretch the end keys' touch areas to the screen edges.
            if let first = result.indices.first(where: { result[$0].row == r }), let last = result.indices.last {
                let a = result[first].frame
                result[first].hit = CGRect(x: 0, y: a.minY, width: a.maxX, height: a.height)
                let b = result[last].frame
                let left = first == last ? 0 : b.minX
                result[last].hit = CGRect(x: left, y: b.minY, width: size.width - left, height: b.height)
            }
        }
        return result
    }

    public static func alternates(for character: String) -> [String] {
        switch character {
        case "a": return ["à", "á", "â", "ä", "æ", "ã", "å"]
        case "c": return ["ç"]
        case "e": return ["è", "é", "ê", "ë"]
        case "i": return ["ì", "í", "î", "ï"]
        case "n": return ["ñ"]
        case "o": return ["ò", "ó", "ô", "ö", "õ", "ø", "œ"]
        case "s": return ["ß"]
        case "u": return ["ù", "ú", "û", "ü"]
        case "y": return ["ÿ"]
        case ".": return [",", "?", "!", "'", "-"]
        case ",": return [".", "?", "!", "'"]
        case "$": return ["€", "£", "¥"]
        case "-": return ["–", "—", "_"]
        case "\"": return ["“", "”", "«", "»"]
        case "'": return ["‘", "’", "`"]
        default: return []
        }
    }
}
