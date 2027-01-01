import Foundation
import CoreGraphics

/// Where this person's taps really land on each letter key, learned from words
/// that came out right. Offsets are in fractions of a key (x right, y down).
public struct AimModel: Codable, Sendable, Equatable {
    /// Letter -> [sum of dx, sum of dy, number of taps].
    public var sums: [String: [Double]]

    public init(sums: [String: [Double]] = [:]) {
        self.sums = sums
    }

    /// Starting point: a right thumb reaching for the top corner falls short,
    /// so P and O are hit low and to the left. Real taps soon outweigh this.
    public static let seed = AimModel(sums: ["p": [-3.5, 1.5, 10], "o": [-1.2, 1.0, 10]])

    /// Records one tap meant for `letter`. Returns false if it was too far away
    /// to be a slip of aim.
    @discardableResult
    public mutating func add(_ letter: Character, dx: Double, dy: Double) -> Bool {
        guard abs(dx) < 1.1, abs(dy) < 1.1 else { return false }
        let key = String(letter)
        var v = sums[key] ?? [0, 0, 0]
        if v.count != 3 { v = [0, 0, 0] }
        v[0] += dx
        v[1] += dy
        v[2] += 1
        // Old habits fade: keep roughly the last hundred taps.
        if v[2] > 100 { v = v.map { $0 * 0.5 } }
        sums[key] = v
        return true
    }

    /// The shift to apply to each key's centre. Nothing until a key has a few
    /// taps, and never more than about a third of a key.
    public var offsets: [Character: CGPoint] {
        var out: [Character: CGPoint] = [:]
        for (key, v) in sums {
            guard v.count == 3, v[2] >= 6, let c = key.first else { continue }
            let x = max(-0.4, min(0.4, v[0] / (v[2] + 4)))
            let y = max(-0.35, min(0.35, v[1] / (v[2] + 4)))
            if abs(x) < 0.04, abs(y) < 0.04 { continue }
            out[c] = CGPoint(x: x, y: y)
        }
        return out
    }

    /// Short form for the diagnostics report, in percent of a key.
    public var summary: String {
        offsets.sorted { $0.key < $1.key }
            .map { "\($0.key)\(Int(($0.value.x * 100).rounded())),\(Int(($0.value.y * 100).rounded()))" }
            .joined(separator: " ")
    }

    private static let storeKey = "aimModel1"

    public static func load() -> AimModel {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let model = try? JSONDecoder().decode(AimModel.self, from: data) else { return seed }
        return model
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: AimModel.storeKey)
        }
    }
}
