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
    /// Shifts touches up by this fraction of a key height. Off: real typing on
    /// this keyboard showed touches landing high, not low.
    public var verticalBias: CGFloat = 0
    /// How far down a digit key a touch may land and still type the digit; lower
    /// than this it types the letter underneath. Stricter while a word is being typed.
    public var digitDepth: CGFloat = 0.75
    public var digitDepthMidWord: CGFloat = 0.45
    /// Share of the "." key, from its left edge, that types a space.
    public var spaceReach: CGFloat = 0.25
    /// Share of the letter beside delete, from its right edge, that deletes.
    public var deleteReach: CGFloat = 0.1
    public var deleteReachUnlikely: CGFloat = 0.25
    /// A letter beside or above delete that is likely to come next takes the near
    /// part of the delete key: this share of its width, or of its height.
    public var letterReach: CGFloat = 0.3
    public var letterReachAbove: CGFloat = 0.25
    public var letterReachPrior: Double = 0.15
    /// After a finished word, a letter above the space bar that would not carry
    /// the word on is a space-bar miss: below this share of its prior it types a
    /// space, when the touch is lower on the key than `spaceLetterDepth`.
    public var spaceLetterPrior: Double = 0.02
    public var spaceLetterDepth: CGFloat = 0.4
    /// Where this person really lands on each letter, as a shift of the key's
    /// centre in fractions of a key. Empty: keys are aimed at their middles.
    public var aim: [Character: CGPoint] = [:]

    /// No adjustments at all: the key under the finger, or the nearest one.
    public var plain = false

    public init() {}

    /// `midWord`: a word is being typed, so digits and symbols are unlikely and
    /// must be hit deliberately.
    /// `wordComplete`: what has been typed so far is already a common word.
    public func resolve(point: CGPoint, frames: [KeyFrame], priors: [Character: Double],
                        midWord: Bool = false, wordComplete: Bool = false) -> Int? {
        guard let hit = nearest(point, frames) else { return nil }
        if plain { return hit }
        if let neighbour = favoured(over: hit, at: point, frames: frames, priors: priors,
                                    wordComplete: wordComplete) { return neighbour }
        guard frames[hit].key.character != nil else { return hit }

        // Reaching for the top letter row and landing on the number row is far
        // more common than wanting a digit from the bottom of its key.
        if TouchResolver.isDigit(frames[hit].key) {
            let f = frames[hit].frame
            let depth = (point.y - f.minY) / f.height
            if depth > (midWord ? digitDepthMidWord : digitDepth),
               let below = nearest(CGPoint(x: point.x, y: f.maxY + 1), frames),
               TouchResolver.isLetter(frames[below].key) {
                return below
            }
        }

        var p = point
        p.y -= verticalBias * frames[hit].frame.height
        var home = hit
        if let moved = nearest(p, frames), frames[moved].key.character != nil { home = moved }
        // Mid-word, the upward shift alone never turns a letter into a digit.
        var contested = false
        if midWord, !TouchResolver.isLetter(frames[home].key) {
            if TouchResolver.isLetter(frames[hit].key) { home = hit } else { contested = true }
        }

        // With learned aim, the key whose usual landing spot is closest is home,
        // even when the touch is just over the line on its neighbour.
        if !aim.isEmpty, TouchResolver.isLetter(frames[home].key) {
            var closest = CGFloat.infinity
            for (i, f) in frames.enumerated() where TouchResolver.isLetter(f.key) {
                let c = centre(f)
                let dx = (p.x - c.x) / f.frame.width
                let dy = (p.y - c.y) / f.frame.height
                let d = dx * dx + dy * dy
                if d < closest {
                    closest = d
                    home = i
                }
            }
        }

        let hf = frames[home].frame
        let hc = centre(frames[home])
        if abs(p.x - hc.x) < coreX * hf.width, abs(p.y - hc.y) < coreY * hf.height,
           !contested || p.y < hf.midY {
            return home
        }
        if priors.isEmpty { return home }

        let neutral = 1.0 / 26.0
        var best = home
        var bestScore = -CGFloat.infinity
        for (i, f) in frames.enumerated() {
            guard let s = f.key.character else { continue }
            let c = centre(f)
            let dx = (p.x - c.x) / hf.width
            let dy = (p.y - c.y) / hf.height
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

    /// Some keys sit next to one that is wanted far more often, and thumbs fall
    /// short of it. The common key takes the near part of its neighbour:
    ///  - space takes the left half of the "." (or ",") key beside it;
    ///  - delete takes the right edge of the letter beside it, and more of it
    ///    when that letter would not continue any word being typed;
    ///  - space takes the lower part of the letters above it (V, B, N...) when a
    ///    word has just been finished and that letter would not carry it on.
    private func favoured(over hit: Int, at p: CGPoint, frames: [KeyFrame],
                          priors: [Character: Double], wordComplete: Bool) -> Int? {
        let f = frames[hit]
        if f.key.kind == .backspace {
            // Delete hit by accident while reaching for the letter next to it or
            // above it, when the word so far is waiting for that letter.
            func likely(_ i: Int) -> Bool {
                guard let s = frames[i].key.character, s.count == 1, let c = s.lowercased().first,
                      c.isLetter else { return false }
                return (priors[c] ?? 0) >= letterReachPrior
            }
            if hit > 0, frames[hit - 1].row == f.row, likely(hit - 1),
               p.x < f.frame.minX + letterReach * f.frame.width {
                return hit - 1
            }
            if p.y < f.frame.minY + letterReachAbove * f.frame.height,
               let above = nearest(CGPoint(x: p.x, y: f.frame.minY - 1), frames), above != hit, likely(above) {
                return above
            }
            return nil
        }
        guard let s = f.key.character, s.count == 1, let c = s.first else { return nil }
        if c == "." || c == ",", hit > 0, frames[hit - 1].row == f.row, frames[hit - 1].key.kind == .space {
            return p.x < f.frame.minX + spaceReach * f.frame.width ? hit - 1 : nil
        }
        if c.isLetter, hit + 1 < frames.count, frames[hit + 1].row == f.row,
           frames[hit + 1].key.kind == .backspace {
            // With no word model to go on, the letter keeps nearly all of its key.
            let prior = priors[c] ?? 0
            let unlikely = !priors.isEmpty && prior < 0.03
            // A letter the word is waiting for keeps its whole key.
            let reach = unlikely ? deleteReachUnlikely : (prior >= letterReachPrior ? 0 : deleteReach)
            if p.x > f.frame.maxX - reach * f.frame.width { return hit + 1 }
        }
        if c.isLetter, wordComplete, (priors[s.lowercased().first ?? c] ?? 0) < spaceLetterPrior,
           p.y > f.frame.minY + spaceLetterDepth * f.frame.height,
           let below = nearest(CGPoint(x: p.x, y: f.frame.maxY + 1), frames),
           frames[below].key.kind == .space {
            return below
        }
        return nil
    }

    /// The middle of a key, moved to where this person tends to hit it.
    private func centre(_ f: KeyFrame) -> CGPoint {
        guard !aim.isEmpty, let s = f.key.character, s.count == 1,
              let c = s.lowercased().first, let a = aim[c] else { return f.center }
        return CGPoint(x: f.frame.midX + a.x * f.frame.width, y: f.frame.midY + a.y * f.frame.height)
    }

    private static func isDigit(_ key: Key) -> Bool {
        guard let s = key.character, s.count == 1, let c = s.first else { return false }
        return c.isNumber
    }

    private static func isLetter(_ key: Key) -> Bool {
        guard let s = key.character, s.count == 1, let c = s.first else { return false }
        return c.isLetter
    }

    private func nearest(_ p: CGPoint, _ frames: [KeyFrame]) -> Int? {
        var best: Int?
        var bestDistance = CGFloat.infinity
        for (i, f) in frames.enumerated() {
            if f.hit.contains(p) { return i }
            let dx = max(f.hit.minX - p.x, 0, p.x - f.hit.maxX)
            let dy = max(f.hit.minY - p.y, 0, p.y - f.hit.maxY)
            let d = dx * dx + dy * dy
            if d < bestDistance {
                bestDistance = d
                best = i
            }
        }
        return best
    }
}
