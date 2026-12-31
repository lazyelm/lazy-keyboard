import Foundation

/// Word-frequency dictionary. Words are lowercase UTF-8, sorted bytewise, so
/// lookups and prefix scans are binary searches with no extra index in memory.
public final class Lexicon: @unchecked Sendable {
    public let words: [[UInt8]]
    public let counts: [Double]
    public let total: Double
    private let startPriors: [Character: Double]

    public init(entries: [(String, Double)]) {
        let sorted = entries
            .map { (Array($0.0.lowercased().utf8), $0.1) }
            .sorted { $0.0.lexicographicallyPrecedes($1.0) }
        let w = sorted.map { $0.0 }
        let c = sorted.map { $0.1 }
        words = w
        counts = c
        total = max(1, c.reduce(0, +))
        startPriors = Lexicon.priors(words: w, counts: c, range: 0..<w.count, offset: 0)
    }

    /// Reads "word count" lines.
    public convenience init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        var entries: [(String, Double)] = []
        entries.reserveCapacity(50_000)
        var word: [UInt8] = []
        var count: Double = 0
        var inCount = false
        func flush() {
            if !word.isEmpty, let s = String(bytes: word, encoding: .utf8) {
                entries.append((s, max(count, 1)))
            }
            word.removeAll(keepingCapacity: true)
            count = 0
            inCount = false
        }
        for byte in data {
            switch byte {
            case 10: flush()
            case 13: break
            case 32: inCount = true
            default:
                if inCount {
                    if byte >= 48, byte <= 57 { count = count * 10 + Double(byte - 48) }
                } else {
                    word.append(byte)
                }
            }
        }
        flush()
        guard !entries.isEmpty else { return nil }
        self.init(entries: entries)
    }

    public var isEmpty: Bool { words.isEmpty }

    private func lowerBound(_ key: [UInt8]) -> Int {
        var lo = 0
        var hi = words.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if words[mid].lexicographicallyPrecedes(key) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    public func index(of word: String) -> Int? {
        index(ofBytes: Array(word.lowercased().utf8))
    }

    public func index(ofBytes key: [UInt8]) -> Int? {
        let i = lowerBound(key)
        return i < words.count && words[i] == key ? i : nil
    }

    public func contains(_ word: String) -> Bool { index(of: word) != nil }

    /// Natural log of the word's relative frequency.
    public func logProbability(at index: Int) -> Double { log(counts[index] / total) }

    public func prefixRange(_ prefix: [UInt8]) -> Range<Int> {
        let start = lowerBound(prefix)
        var lo = start
        var hi = words.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if words[mid].starts(with: prefix) { lo = mid + 1 } else { hi = mid }
        }
        return start..<lo
    }

    /// Most frequent words that extend `prefix`.
    public func completions(prefix: String, limit: Int) -> [String] {
        let key = Array(prefix.lowercased().utf8)
        guard !key.isEmpty, limit > 0 else { return [] }
        var top: [(Int, Double)] = []
        for i in prefixRange(key) where words[i].count > key.count {
            let c = counts[i]
            if top.count < limit {
                top.append((i, c))
                top.sort { $0.1 > $1.1 }
            } else if let last = top.last, c > last.1 {
                top[top.count - 1] = (i, c)
                top.sort { $0.1 > $1.1 }
            }
        }
        return top.compactMap { String(bytes: words[$0.0], encoding: .utf8) }
    }

    /// Probability of each next letter given the word typed so far. Empty when no
    /// dictionary word starts with `prefix`.
    public func nextLetterPriors(prefix: String) -> [Character: Double] {
        let key = Array(prefix.lowercased().utf8)
        if key.isEmpty { return startPriors }
        // Thin evidence (a rare or mistyped prefix) is flattened towards "no opinion".
        return Lexicon.priors(words: words, counts: counts, range: prefixRange(key), offset: key.count,
                              smoothing: total * 2e-6)
    }

    private static func priors(words: [[UInt8]], counts: [Double], range: Range<Int>,
                               offset: Int, smoothing: Double = 0) -> [Character: Double] {
        var sums = [Double](repeating: 0, count: 26)
        var sum = 0.0
        for i in range where words[i].count > offset {
            let b = words[i][offset]
            guard b >= 97, b <= 122 else { continue }
            sums[Int(b - 97)] += counts[i]
            sum += counts[i]
        }
        guard sum > 0 else { return [:] }
        var result: [Character: Double] = [:]
        for k in 0..<26 {
            result[Character(UnicodeScalar(UInt8(97 + k)))] = (sums[k] + smoothing / 26) / (sum + smoothing)
        }
        return result
    }
}
