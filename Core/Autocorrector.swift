import Foundation
import CoreGraphics

/// Where each letter key sits, so corrections can weigh how far a touch was from
/// the key that was meant.
public struct KeyGeometry: Sendable {
    /// Lowercase ASCII letter -> key centre.
    public var centers: [UInt8: CGPoint]
    public var keyWidth: CGFloat
    public var keyHeight: CGFloat

    public init(centers: [UInt8: CGPoint], keyWidth: CGFloat, keyHeight: CGFloat) {
        self.centers = centers
        self.keyWidth = keyWidth
        self.keyHeight = keyHeight
    }

    public init?(frames: [KeyFrame]) {
        var centers: [UInt8: CGPoint] = [:]
        var width: CGFloat = 0
        var height: CGFloat = 0
        for f in frames {
            guard let s = f.key.character, s.utf8.count == 1, let b = s.utf8.first,
                  b >= 97, b <= 122 else { continue }
            centers[b] = f.center
            width = f.frame.width
            height = f.frame.height
        }
        guard centers.count >= 20, width > 0, height > 0 else { return nil }
        self.init(centers: centers, keyWidth: width, keyHeight: height)
    }
}

public struct CorrectionResult: Sendable, Equatable {
    /// Replacement to apply when the word is committed, if the typed word looks wrong.
    public var autocorrect: String?
    /// Up to three candidates for the suggestion bar, best first.
    public var suggestions: [String]

    public init(autocorrect: String? = nil, suggestions: [String] = []) {
        self.autocorrect = autocorrect
        self.suggestions = suggestions
    }
}

public final class Autocorrector: @unchecked Sendable {
    public let lexicon: Lexicon

    private let insertCost: Float = 0.9
    private let deleteCost: Float = 0.9
    private let transposeCost: Float = 0.7
    /// How many log-frequency points one full edit is worth.
    private let editWeight: Double = 5.0
    private static let alwaysCapital: Set<String> = ["i", "i'm", "i'll", "i've", "i'd"]

    public init(lexicon: Lexicon) {
        self.lexicon = lexicon
    }

    /// `touches` holds where each character was tapped (nil when unknown).
    public func evaluate(typed: String, touches: [CGPoint?], geometry: KeyGeometry?) -> CorrectionResult {
        let lower = typed.lowercased()
        let t = Array(lower.utf8)
        let n = t.count
        guard n > 0, n <= 24, t.allSatisfy({ ($0 >= 97 && $0 <= 122) || $0 == 39 }) else {
            return CorrectionResult()
        }
        let inner = typed.dropFirst()
        let mixedCase = inner.contains { $0.isUppercase } && inner.contains { $0.isLowercase }

        let sub = substitutionCosts(t, touches: touches, geometry: geometry)
        let budget: Float = n == 1 ? 0 : (n == 2 ? 0.5 : min(2.4, 0.3 * Float(n) + 0.3))
        let reach = n >= 7 ? 2 : 1

        var prev2 = [Float](repeating: 0, count: 32)
        var prev = [Float](repeating: 0, count: 32)
        var cur = [Float](repeating: 0, count: 32)
        var top: [(index: Int, score: Double, cost: Float)] = []

        if budget > 0 {
            for (i, w) in lexicon.words.enumerated() {
                let m = w.count
                if m < n - reach || m > n + reach || m > 30 { continue }
                let first = Autocorrector.slot(w[0])
                if first >= 0, sub[first] > 0.75, !(n > 1 && w[0] == t[1]) { continue }
                let cost = distance(t, w, sub: sub, budget: budget, &prev2, &prev, &cur)
                if cost > budget { continue }
                let score = lexicon.logProbability(at: i) - Double(cost) * editWeight
                if top.count < 4 {
                    top.append((i, score, cost))
                    top.sort { $0.score > $1.score }
                } else if score > top[3].score {
                    top[3] = (i, score, cost)
                    top.sort { $0.score > $1.score }
                }
            }
        }

        let typedIndex = lexicon.index(of: lower)
        var autocorrect: String?
        if !mixedCase, let best = top.first {
            let word = string(best.index)
            if word != lower {
                if let ti = typedIndex {
                    // A real word is only replaced by a far more common near-identical one.
                    if best.cost < 0.5, best.score > lexicon.logProbability(at: ti) + 7 {
                        autocorrect = word
                    }
                } else {
                    autocorrect = word
                }
            }
        }
        if typedIndex != nil, Autocorrector.alwaysCapital.contains(lower), typed != applyCase(typed, to: lower) {
            autocorrect = lower
        }

        var ordered: [String] = []
        func add(_ w: String) {
            if w != lower, !ordered.contains(w) { ordered.append(w) }
        }
        if let a = autocorrect { add(a) }
        let completions = lexicon.completions(prefix: lower, limit: 3)
        if typedIndex != nil || top.isEmpty {
            completions.forEach(add)
            top.forEach { add(string($0.index)) }
        } else {
            if let best = top.first { add(string(best.index)) }
            if let c = completions.first { add(c) }
            top.dropFirst().forEach { add(string($0.index)) }
            completions.dropFirst().forEach(add)
        }

        return CorrectionResult(
            autocorrect: autocorrect.map { applyCase(typed, to: $0) },
            suggestions: ordered.prefix(3).map { applyCase(typed, to: $0) }
        )
    }

    public func applyCase(_ typed: String, to word: String) -> String {
        if typed.count > 1, typed == typed.uppercased(), typed != typed.lowercased() {
            return word.uppercased()
        }
        if Autocorrector.alwaysCapital.contains(word) || typed.first?.isUppercase == true {
            return word.prefix(1).uppercased() + word.dropFirst()
        }
        return word
    }

    private func string(_ index: Int) -> String {
        String(bytes: lexicon.words[index], encoding: .utf8) ?? ""
    }

    /// a-z -> 0...25, apostrophe -> 26, anything else -> -1.
    private static func slot(_ b: UInt8) -> Int {
        if b >= 97, b <= 122 { return Int(b - 97) }
        return b == 39 ? 26 : -1
    }

    /// Cost of reading typed character `i` as each letter: cheap for keys next to
    /// where the finger actually landed, 1 for keys far away.
    private func substitutionCosts(_ t: [UInt8], touches: [CGPoint?], geometry: KeyGeometry?) -> [Float] {
        var sub = [Float](repeating: 1, count: t.count * 27)
        for (i, b) in t.enumerated() {
            let own = Autocorrector.slot(b)
            if let g = geometry, own >= 0, own < 26 {
                let touch = (i < touches.count ? touches[i] : nil) ?? g.centers[b]
                if let p = touch {
                    for k in 0..<26 {
                        guard let c = g.centers[UInt8(97 + k)] else { continue }
                        let dx = (p.x - c.x) / g.keyWidth
                        let dy = (p.y - c.y) / g.keyHeight
                        let d = Float((dx * dx + dy * dy).squareRoot())
                        sub[i * 27 + k] = min(1, max(0.12, (d - 0.2) / 1.3))
                    }
                }
            }
            if own >= 0 { sub[i * 27 + own] = 0 }
        }
        return sub
    }

    /// Weighted optimal-string-alignment distance; returns +inf once over budget.
    private func distance(_ t: [UInt8], _ w: [UInt8], sub: [Float], budget: Float,
                          _ prev2: inout [Float], _ prev: inout [Float], _ cur: inout [Float]) -> Float {
        let n = t.count
        let m = w.count
        prev[0] = 0
        for j in 1...m { prev[j] = prev[j - 1] + insertionCost(w, j) }
        for i in 1...n {
            let del: Float = (i > 1 && t[i - 1] == t[i - 2]) ? 0.6 : deleteCost
            cur[0] = prev[0] + del
            var rowMin = cur[0]
            for j in 1...m {
                let k = Autocorrector.slot(w[j - 1])
                let s: Float = k >= 0 ? sub[(i - 1) * 27 + k] : (t[i - 1] == w[j - 1] ? 0 : 1)
                var v = prev[j - 1] + s
                v = min(v, prev[j] + del)
                v = min(v, cur[j - 1] + insertionCost(w, j))
                if i > 1, j > 1, t[i - 1] == w[j - 2], t[i - 2] == w[j - 1], t[i - 1] != t[i - 2] {
                    v = min(v, prev2[j - 2] + transposeCost)
                }
                cur[j] = v
                if v < rowMin { rowMin = v }
            }
            if rowMin > budget { return .infinity }
            swap(&prev2, &prev)
            swap(&prev, &cur)
        }
        return prev[m]
    }

    /// Cost of a character the user skipped: apostrophes are nearly free, doubled
    /// letters are cheap.
    private func insertionCost(_ w: [UInt8], _ j: Int) -> Float {
        if w[j - 1] == 39 { return 0.1 }
        if j > 1, w[j - 1] == w[j - 2] { return 0.5 }
        return insertCost
    }
}
