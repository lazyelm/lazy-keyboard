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
    /// The closest other word, offered even when the dictionary accepts what was
    /// typed, so the keyboard can use it if the system spell checker disagrees.
    public var alternative: String?
    /// True when the dictionary has the word exactly as typed.
    public var typedIsKnown: Bool
    /// The replacement differs only where a tap landed near the border between
    /// two keys, or by a doubled letter: very likely what was meant.
    public var confident: Bool

    public init(autocorrect: String? = nil, suggestions: [String] = [], alternative: String? = nil,
                typedIsKnown: Bool = false, confident: Bool = false) {
        self.confident = confident
        self.autocorrect = autocorrect
        self.suggestions = suggestions
        self.alternative = alternative
        self.typedIsKnown = typedIsKnown
    }
}

public final class Autocorrector: @unchecked Sendable {
    public let lexicon: Lexicon
    /// Optional: how often words follow each other.
    public var bigrams: BigramModel?
    /// How much the previous word counts against plain word frequency.
    private let contextWeight = 0.7
    /// Weights when the two previous words were seen together: triple, pair, word.
    private let tripleWeights = (triple: 0.4, pair: 0.4)

    /// The words before the one being corrected, resolved against the tables.
    private struct Context {
        var previous: Int
        var triple: BigramModel.TripleContext?
    }

    private let insertCost: Float = 0.9
    private let deleteCost: Float = 0.9
    /// A stray extra tap on a key next to the one before or after it.
    private let neighbourDeleteCost: Float = 0.55
    private let transposeCost: Float = 0.7
    /// How many log-frequency points one full edit is worth.
    private let editWeight: Double = 5.0
    private static let alwaysCapital: Set<String> = ["i", "i'm", "i'll", "i've", "i'd"]

    public init(lexicon: Lexicon) {
        self.lexicon = lexicon
    }

    /// `touches` holds where each character was tapped (nil when unknown).
    /// `previous` is the word before this one, or `Autocorrector.sentenceStart`.
    public static let sentenceStart = "<s>"

    private func wordIndex(_ word: String?) -> Int? {
        guard let word, !word.isEmpty else { return nil }
        return word == Autocorrector.sentenceStart ? BigramModel.sentenceStart : lexicon.index(of: word)
    }

    private func context(previous: String?, twoBack: String?) -> Context? {
        guard let bigrams, let p = wordIndex(previous) else { return nil }
        let triple = wordIndex(twoBack).flatMap { bigrams.tripleContext(twoBack: $0, previous: p) }
        guard triple != nil || bigrams.knows(previous: p) else { return nil }
        return Context(previous: p, triple: triple)
    }

    /// Log probability of word `i`, given the words before it when they are known.
    private func logProbability(_ i: Int, after context: Context?) -> Double {
        let plain = lexicon.counts[i] / lexicon.total
        guard let context, let bigrams else { return log(plain) }
        let pair = bigrams.probability(previous: context.previous, next: i)
        if let triple = context.triple {
            let w = tripleWeights
            return log(w.triple * bigrams.probability(triple, next: i) + w.pair * pair
                       + (1 - w.triple - w.pair) * plain)
        }
        return log(contextWeight * pair + (1 - contextWeight) * plain)
    }

    /// Words likely to come next, for the suggestion bar before anything is typed.
    public func predictions(after previous: String?, twoBack: String? = nil, limit: Int = 3) -> [String] {
        guard let bigrams, let context = self.context(previous: previous, twoBack: twoBack) else { return [] }
        var out: [Int] = []
        if let triple = context.triple { out = bigrams.successors(of: triple, limit: limit) }
        for w in bigrams.successors(of: context.previous, limit: limit) where out.count < limit && !out.contains(w) {
            out.append(w)
        }
        return out.filter { $0 < lexicon.words.count }.map(string)
    }

    public func evaluate(typed: String, touches: [CGPoint?], geometry: KeyGeometry?,
                         previous: String? = nil, twoBack: String? = nil) -> CorrectionResult {
        let context = self.context(previous: previous, twoBack: twoBack)
        let lower = typed.lowercased()
        let t = Array(lower.utf8)
        let n = t.count
        guard n > 0, n <= 24, t.allSatisfy({ ($0 >= 97 && $0 <= 122) || $0 == 39 }) else {
            return CorrectionResult()
        }
        let inner = typed.dropFirst()
        let mixedCase = inner.contains { $0.isUppercase } && inner.contains { $0.isLowercase }

        let sub = substitutionCosts(t, touches: touches, geometry: geometry)
        let dels = deletionCosts(t, geometry: geometry)
        let budget: Float = n == 1 ? 0 : (n == 2 ? 0.8 : min(3.4, 0.35 * Float(n) + 0.3))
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
                let cost = distance(t, w, sub: sub, dels: dels, budget: budget, &prev2, &prev, &cur)
                if cost > budget { continue }
                let score = logProbability(i, after: context) - Double(cost) * editWeight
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
                    // A real word is only replaced when the touches say the finger was
                    // close to the other word's keys and that word is much more common.
                    let own = logProbability(ti, after: context)
                    if best.cost < 0.7, best.score > own + 3 {
                        autocorrect = word
                    } else if let context, let bigrams, best.cost < 1.0, best.score > own + 6,
                              bigrams.probability(previous: context.previous, next: best.index) > 0 {
                        // The previous word makes the other reading far more likely
                        // ("long tine" -> "long time").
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
        // A missing space ("alot", "thequick") or a space-bar miss that typed a
        // bottom-row letter instead ("thenquick").
        if typedIndex == nil, !mixedCase, n >= 4, let split = bestSplit(t, after: context) {
            if top.first.map({ split.score > $0.score }) ?? true {
                autocorrect = split.text
            }
        }
        var other: (index: Int, score: Double, cost: Float)?
        if !mixedCase, let ti = typedIndex {
            let floor = lexicon.logProbability(at: ti) + 1
            other = top.first { string($0.index) != lower && $0.cost < 1.0 && lexicon.logProbability(at: $0.index) > floor }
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
            suggestions: ordered.prefix(3).map { applyCase(typed, to: $0) },
            alternative: other.map { applyCase(typed, to: string($0.index)) },
            typedIsKnown: typedIndex != nil,
            confident: autocorrect != nil && top.first.map { string($0.index) == autocorrect && $0.cost < 0.5 } ?? false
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

    /// Best way to read the typed letters as two common words.
    private func bestSplit(_ t: [UInt8], after context: Context?) -> (text: String, score: Double)? {
        let n = t.count
        let spaceNeighbours: Set<UInt8> = [99, 118, 98, 110, 109] // c v b n m
        var best: (text: String, score: Double)?
        func common(_ bytes: ArraySlice<UInt8>) -> Int? {
            guard let i = lexicon.index(ofBytes: Array(bytes)),
                  lexicon.counts[i] / lexicon.total >= 2e-5 else { return nil }
            return i
        }
        for cut in 1..<n {
            // Single letters are only words on the left, and only "a".
            if cut == 1, t[0] != 97 { continue }
            guard let left = common(t[0..<cut]) else { continue }
            var rights: [(start: Int, penalty: Double)] = [(cut, 0)]
            if spaceNeighbours.contains(t[cut]) { rights.append((cut + 1, 1.5)) }
            for r in rights where n - r.start >= 2 {
                guard let right = common(t[r.start..<n]) else { continue }
                let score = logProbability(left, after: context) + logProbability(right, after: between(left)) + 2 - r.penalty
                if best == nil || score > best!.score {
                    best = (string(left) + " " + string(right), score)
                }
            }
        }
        return best
    }

    /// Context for the second half of a split word: just the first half.
    private func between(_ left: Int) -> Context? {
        guard let bigrams, bigrams.knows(previous: left) else { return nil }
        return Context(previous: left, triple: nil)
    }

    private func string(_ index: Int) -> String {
        String(bytes: lexicon.words[index], encoding: .utf8) ?? ""
    }

    /// a-z -> 0...25, apostrophe -> 26, anything else -> -1.
    private static func slot(_ b: UInt8) -> Int {
        if b >= 97, b <= 122 { return Int(b - 97) }
        return b == 39 ? 26 : -1
    }

    /// Cost of dropping each typed character: cheap for a repeat or for a key
    /// right next to its neighbour in the word (a finger clipping two keys).
    private func deletionCosts(_ t: [UInt8], geometry: KeyGeometry?) -> [Float] {
        var out = [Float](repeating: deleteCost, count: t.count)
        for i in t.indices {
            if i > 0, t[i] == t[i - 1] {
                out[i] = 0.6
                continue
            }
            guard let g = geometry, let c = g.centers[t[i]] else { continue }
            for j in [i - 1, i + 1] where j >= 0 && j < t.count {
                guard let o = g.centers[t[j]] else { continue }
                let dx = (c.x - o.x) / g.keyWidth
                let dy = (c.y - o.y) / g.keyHeight
                if dx * dx + dy * dy < 1.69 { out[i] = neighbourDeleteCost }
            }
        }
        return out
    }

    /// Cost of reading typed character `i` as each letter. It grows with how much
    /// further the finger was from that key than from the key it registered as, so
    /// a touch on the border between two keys reads as either almost for free.
    private func substitutionCosts(_ t: [UInt8], touches: [CGPoint?], geometry: KeyGeometry?) -> [Float] {
        var sub = [Float](repeating: 1, count: t.count * 27)
        for (i, b) in t.enumerated() {
            let own = Autocorrector.slot(b)
            if let g = geometry, own >= 0, own < 26 {
                let touch = (i < touches.count ? touches[i] : nil) ?? g.centers[b]
                if let p = touch {
                    var down: Float = 0
                    if let c = g.centers[b] {
                        let dx = (p.x - c.x) / g.keyWidth
                        let dy = (p.y - c.y) / g.keyHeight
                        down = Float(dx * dx + dy * dy)
                    }
                    for k in 0..<26 {
                        guard let c = g.centers[UInt8(97 + k)] else { continue }
                        let dx = (p.x - c.x) / g.keyWidth
                        let dy = (p.y - c.y) / g.keyHeight
                        let d = Float(dx * dx + dy * dy)
                        sub[i * 27 + k] = min(1, max(0.05, (d - down) / 1.6 + 0.1))
                    }
                }
            }
            if own >= 0 { sub[i * 27 + own] = 0 }
        }
        return sub
    }

    /// Weighted optimal-string-alignment distance; returns +inf once over budget.
    private func distance(_ t: [UInt8], _ w: [UInt8], sub: [Float], dels: [Float], budget: Float,
                          _ prev2: inout [Float], _ prev: inout [Float], _ cur: inout [Float]) -> Float {
        let n = t.count
        let m = w.count
        prev[0] = 0
        for j in 1...m { prev[j] = prev[j - 1] + insertionCost(w, j) }
        for i in 1...n {
            let del = dels[i - 1]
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
