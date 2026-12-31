import Foundation
import CoreGraphics

/// Decides which key a touch means. Each key has a protected core; touches near an
/// edge go to the key that is both close and likely given the word typed so far.
public struct TouchResolver: Sendable {
    /// Spread of a touch around its intended key, in key widths.
    public var sigma: CGFloat = 0.42
    /// How strongly the language model can pull an edge touch.
    public var priorWeight: CGFloat = 0.25
    /// Half-size of the protected core, as a fraction of the key.
    public var coreX: CGFloat = 0.28
    public var coreY: CGFloat = 0.34
    /// Thumbs land low: shift touches up by this fraction of a key height.
    public var verticalBias: CGFloat = 0.06

    public init() {}

    /// `midWord`: a word is being typed, so digits and symbols are unlikely and
    /// must be hit deliberately.
    public func resolve(point: CGPoint, frames: [KeyFrame], priors: [Character: Double],
                        midWord: Bool = false) -> Int? {
        guard let hit = nearest(point, frames) else { return nil }
        guard frames[hit].key.character != nil else { return hit }

        var p = point
        p.y -= verticalBias * frames[hit].frame.height
        var home = hit
        if let moved = nearest(p, frames), frames[moved].key.character != nil { home = moved }
        // Mid-word, the upward shift alone never turns a letter into a digit.
        var contested = false
        if midWord, !TouchResolver.isLetter(frames[home].key) {
            if TouchResolver.isLetter(frames[hit].key) { home = hit } else { contested = true }
        }

        let hf = frames[home].frame
        if abs(p.x - hf.midX) < coreX * hf.width, abs(p.y - hf.midY) < coreY * hf.height,
           !contested || p.y < hf.midY {
            return home
        }
        if priors.isEmpty { return home }

        let neutral = 1.0 / 26.0
        var best = home
        var bestScore = -CGFloat.infinity
        for (i, f) in frames.enumerated() {
            guard let s = f.key.character else { continue }
            let dx = (p.x - f.frame.midX) / hf.width
            let dy = (p.y - f.frame.midY) / hf.height
            let d2 = dx * dx + dy * dy
            if d2 > 1.6 { continue }
            var prior = neutral
            if s.count == 1, let c = s.first, c.isLetter {
                prior = max(priors[c] ?? 0, 0.002)
            } else if midWord, s != "'" {
                prior = 0.004
            }
            let score = -d2 / (2 * sigma * sigma) + priorWeight * CGFloat(log(prior))
            if score > bestScore {
                bestScore = score
                best = i
            }
        }
        return best
    }

    private static func isLetter(_ key: Key) -> Bool {
        guard let s = key.character, s.count == 1, let c = s.first else { return false }
        return c.isLetter
    }

    private func nearest(_ p: CGPoint, _ frames: [KeyFrame]) -> Int? {
        var best: Int?
        var bestDistance = CGFloat.infinity
        for (i, f) in frames.enumerated() {
            if f.frame.contains(p) { return i }
            let dx = max(f.frame.minX - p.x, 0, p.x - f.frame.maxX)
            let dy = max(f.frame.minY - p.y, 0, p.y - f.frame.maxY)
            let d = dx * dx + dy * dy
            if d < bestDistance {
                bestDistance = d
                best = i
            }
        }
        return best
    }
}
