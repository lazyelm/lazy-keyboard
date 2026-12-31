import Foundation

/// How often each dictionary word follows the one or two words before it. Lets
/// autocorrect weigh a candidate by its context ("long tine" -> "long time").
public final class BigramModel: @unchecked Sendable {
    /// Stands for "start of a sentence" as the previous word.
    public static let sentenceStart = 0xFFFF

    /// previous << 16 | next, sorted.
    private let keys: [UInt32]
    private let counts: [Float]
    /// Sum of the counts of everything seen after each previous word.
    private let rowTotals: [UInt32: Float]

    /// Three-word sequences, sorted by (context, next); context = twoBack << 16 | previous.
    private let tripleContexts: [UInt32]
    private let tripleNexts: [UInt16]
    private let tripleCounts: [Float]

    /// The slice of the triple table that follows one two-word context.
    public struct TripleContext: Sendable {
        let range: Range<Int>
        let total: Float
    }

    public init(pairs: [(previous: Int, next: Int, count: Double)],
                triples: [(twoBack: Int, previous: Int, next: Int, count: Double)] = []) {
        let sorted = pairs
            .map { (UInt32($0.previous) << 16 | UInt32($0.next), Float($0.count)) }
            .sorted { $0.0 < $1.0 }
        keys = sorted.map { $0.0 }
        counts = sorted.map { $0.1 }
        rowTotals = BigramModel.totals(keys, counts)
        let t = triples
            .map { (UInt32($0.twoBack) << 16 | UInt32($0.previous), UInt16($0.next), Float($0.count)) }
            .sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        tripleContexts = t.map { $0.0 }
        tripleNexts = t.map { $0.1 }
        tripleCounts = t.map { $0.2 }
    }

    /// Reads the table written by Scripts/build_bigrams.py. Fails if it was built
    /// for a dictionary of a different size.
    public init?(data: Data, wordCount: Int) {
        // Read in place: copying the file first would double the memory needed
        // while loading, and keyboards get very little.
        var k: [UInt32] = []
        var c: [Float] = []
        var tc: [UInt32] = []
        var tn: [UInt16] = []
        var tv: [Float] = []
        let ok: Bool = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            func u8(_ at: Int) -> UInt8 { raw[at] }
            func u32(_ at: Int) -> UInt32 {
                UInt32(raw[at]) | UInt32(raw[at + 1]) << 8 | UInt32(raw[at + 2]) << 16 | UInt32(raw[at + 3]) << 24
            }
            // "LKB2"
            guard raw.count >= 16, u8(0) == 76, u8(1) == 75, u8(2) == 66, u8(3) == 50,
                  Int(u32(4)) == wordCount else { return false }
            let n = Int(u32(8))
            let m = Int(u32(12))
            guard n > 0, raw.count >= 16 + n * 5 + m * 7 else { return false }
            var scale = [Float](repeating: 0, count: 256)
            for q in 0..<256 { scale[q] = Float(exp(Double(q) / 8)) }
            k = [UInt32](repeating: 0, count: n)
            c = [Float](repeating: 0, count: n)
            for i in 0..<n {
                k[i] = u32(16 + i * 4)
                c[i] = scale[Int(u8(16 + n * 4 + i))]
            }
            let base = 16 + n * 5
            tc = [UInt32](repeating: 0, count: m)
            tn = [UInt16](repeating: 0, count: m)
            tv = [Float](repeating: 0, count: m)
            for i in 0..<m {
                tc[i] = u32(base + i * 4)
                let at = base + m * 4 + i * 2
                tn[i] = UInt16(u8(at)) | UInt16(u8(at + 1)) << 8
                tv[i] = scale[Int(u8(base + m * 6 + i))]
            }
            return true
        }
        guard ok else { return nil }
        keys = k
        counts = c
        rowTotals = BigramModel.totals(k, c)
        tripleContexts = tc
        tripleNexts = tn
        tripleCounts = tv
    }

    /// The sequences seen after these two words, or nil when there are none.
    public func tripleContext(twoBack: Int, previous: Int) -> TripleContext? {
        let key = UInt32(twoBack) << 16 | UInt32(previous)
        var lo = 0
        var hi = tripleContexts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tripleContexts[mid] < key { lo = mid + 1 } else { hi = mid }
        }
        var end = lo
        var total: Float = 0
        while end < tripleContexts.count, tripleContexts[end] == key {
            total += tripleCounts[end]
            end += 1
        }
        return end > lo ? TripleContext(range: lo..<end, total: total) : nil
    }

    /// Share of the times this two-word context was followed by `next`.
    public func probability(_ context: TripleContext, next: Int) -> Double {
        var lo = context.range.lowerBound
        var hi = context.range.upperBound
        while lo < hi {
            let mid = (lo + hi) / 2
            if Int(tripleNexts[mid]) < next { lo = mid + 1 } else { hi = mid }
        }
        guard lo < context.range.upperBound, Int(tripleNexts[lo]) == next, context.total > 0 else { return 0 }
        return Double(tripleCounts[lo] / context.total)
    }

    /// The words most often seen after this two-word context, most common first.
    public func successors(of context: TripleContext, limit: Int) -> [Int] {
        context.range
            .sorted { tripleCounts[$0] > tripleCounts[$1] }
            .prefix(limit)
            .map { Int(tripleNexts[$0]) }
    }

    private static func totals(_ keys: [UInt32], _ counts: [Float]) -> [UInt32: Float] {
        var out: [UInt32: Float] = [:]
        for (i, key) in keys.enumerated() {
            out[key >> 16, default: 0] += counts[i]
        }
        return out
    }

    /// True when anything at all was seen after `previous`.
    public func knows(previous: Int) -> Bool {
        rowTotals[UInt32(previous)] != nil
    }

    /// Share of the times `previous` was followed by `next`; 0 when never seen.
    public func probability(previous: Int, next: Int) -> Double {
        guard let total = rowTotals[UInt32(previous)], total > 0,
              let i = find(UInt32(previous) << 16 | UInt32(next)) else { return 0 }
        return Double(counts[i] / total)
    }

    /// The words most often seen after `previous`, most common first.
    public func successors(of previous: Int, limit: Int) -> [Int] {
        let start = lowerBound(UInt32(previous) << 16)
        var top: [(word: Int, count: Float)] = []
        var i = start
        while i < keys.count, keys[i] >> 16 == UInt32(previous) {
            let c = counts[i]
            if top.count < limit {
                top.append((Int(keys[i] & 0xFFFF), c))
                top.sort { $0.count > $1.count }
            } else if let last = top.last, c > last.count {
                top[top.count - 1] = (Int(keys[i] & 0xFFFF), c)
                top.sort { $0.count > $1.count }
            }
            i += 1
        }
        return top.map { $0.word }
    }

    private func find(_ key: UInt32) -> Int? {
        let i = lowerBound(key)
        return i < keys.count && keys[i] == key ? i : nil
    }

    private func lowerBound(_ key: UInt32) -> Int {
        var lo = 0
        var hi = keys.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if keys[mid] < key { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}
