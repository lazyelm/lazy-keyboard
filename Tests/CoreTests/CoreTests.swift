import XCTest
import CoreGraphics
@testable import LazyKeyboardCore

final class CoreTests: XCTestCase {
    private let lexicon = Lexicon(entries: [
        ("the", 5000), ("they", 900), ("then", 800), ("there", 700), ("hello", 400),
        ("help", 300), ("don't", 600), ("i", 4000), ("i'm", 900), ("quick", 100),
        ("world", 350), ("word", 300), ("work", 500), ("that", 2000), ("than", 600),
        ("ten", 150), ("tea", 120), ("was", 1500), ("saw", 300), ("you", 3000),
    ])

    private var frames: [KeyFrame] {
        let rows = LayoutEngine.rows(layout: .qwerty, page: .letters, numberRow: false,
                                     showGlobe: false, showMic: true)
        return LayoutEngine.frames(rows: rows, in: CGSize(width: 400, height: 200))
    }

    private func center(_ c: String) -> CGPoint {
        frames.first { $0.key.character == c }!.center
    }

    func testLayoutFillsWidthWithoutGaps() {
        for row in 0..<4 {
            let keys = frames.filter { $0.row == row }
            XCTAssertFalse(keys.isEmpty)
            for (a, b) in zip(keys, keys.dropFirst()) {
                XCTAssertEqual(a.frame.maxX, b.frame.minX, accuracy: 0.001)
            }
        }
        let bottom = frames.filter { $0.row == 3 }
        XCTAssertEqual(bottom.first!.frame.minX, 0, accuracy: 0.001)
        XCTAssertEqual(bottom.last!.frame.maxX, 400, accuracy: 0.001)
    }

    func testAllLayoutsHaveEveryLetter() {
        for layout in LayoutID.allCases {
            let rows = LayoutEngine.rows(layout: layout, page: .letters, numberRow: true,
                                         showGlobe: true, showMic: true)
            let letters = Set(rows.joined().compactMap { $0.character }.filter { $0.first!.isLetter })
            XCTAssertEqual(letters.count, 26, "\(layout)")
            let f = LayoutEngine.frames(rows: rows, in: CGSize(width: 390, height: 260))
            XCTAssertTrue(f.allSatisfy { $0.frame.minX >= -0.001 && $0.frame.maxX <= 390.001 })
        }
    }

    func testLexiconLookup() {
        XCTAssertTrue(lexicon.contains("Hello"))
        XCTAssertFalse(lexicon.contains("helo"))
        XCTAssertEqual(lexicon.completions(prefix: "th", limit: 2), ["the", "that"])
        let priors = lexicon.nextLetterPriors(prefix: "th")
        XCTAssertGreaterThan(priors["e"]!, priors["a"]!)
        XCTAssertEqual(priors.values.reduce(0, +), 1, accuracy: 0.0001)
        XCTAssertTrue(lexicon.nextLetterPriors(prefix: "zzz").isEmpty)
    }

    func testCoreOfKeyAlwaysWins() {
        let resolver = TouchResolver()
        let priors: [Character: Double] = ["e": 0.99, "w": 0.0001]
        let i = resolver.resolve(point: center("w"), frames: frames, priors: priors)!
        XCTAssertEqual(frames[i].key.character, "w")
    }

    func testEdgeTouchGoesToLikelyLetter() {
        let resolver = TouchResolver()
        let w = frames.first { $0.key.character == "w" }!
        // Just inside the right edge of "w", next to "e".
        let p = CGPoint(x: w.frame.maxX - 2, y: w.frame.midY + resolver.verticalBias * w.frame.height)
        let likelyE = resolver.resolve(point: p, frames: frames, priors: ["e": 0.9, "w": 0.01])!
        XCTAssertEqual(frames[likelyE].key.character, "e")
        let neutral = resolver.resolve(point: p, frames: frames, priors: [:])!
        XCTAssertEqual(frames[neutral].key.character, "w")
    }

    func testSpecialKeysAreNotStolen() {
        let resolver = TouchResolver()
        let shift = frames.first { $0.key.kind == .shift }!
        let i = resolver.resolve(point: CGPoint(x: shift.frame.maxX - 1, y: shift.frame.midY),
                                 frames: frames, priors: ["z": 1])!
        XCTAssertEqual(frames[i].key.kind, .shift)
    }

    func testAutocorrect() {
        let corrector = Autocorrector(lexicon: lexicon)
        let geometry = KeyGeometry(frames: frames)
        XCTAssertNotNil(geometry)
        func fix(_ s: String) -> String? {
            corrector.evaluate(typed: s, touches: [], geometry: geometry).autocorrect
        }
        XCTAssertEqual(fix("teh"), "the")
        XCTAssertEqual(fix("helo"), "hello")
        XCTAssertEqual(fix("hrllo"), "hello")
        XCTAssertEqual(fix("dont"), "don't")
        XCTAssertEqual(fix("Wirld"), "World")
        XCTAssertEqual(fix("i"), "I")
        XCTAssertEqual(fix("im"), "I'm")
        XCTAssertNil(fix("hello"))
        XCTAssertNil(fix("was"))
        XCTAssertNil(fix("zzzzzz"))
        XCTAssertNil(fix("iPhone"))
    }

    func testTouchPointsDisambiguate() {
        let corrector = Autocorrector(lexicon: lexicon)
        let geometry = KeyGeometry(frames: frames)
        // "tej": the last tap landed between "n" and "m"... but nearer "n" -> "ten", not "tea".
        let n = center("n")
        let touches: [CGPoint?] = [center("t"), center("e"), CGPoint(x: n.x + 6, y: n.y - 20)]
        let result = corrector.evaluate(typed: "tej", touches: touches, geometry: geometry)
        XCTAssertEqual(result.autocorrect, "ten")
    }

    func testFatFingerErrors() {
        let corrector = Autocorrector(lexicon: lexicon)
        let geometry = KeyGeometry(frames: frames)
        func fix(_ s: String) -> String? {
            corrector.evaluate(typed: s, touches: [], geometry: geometry).autocorrect
        }
        // Missing space, and a space-bar miss that typed "n" instead.
        XCTAssertEqual(fix("thequick"), "the quick")
        XCTAssertEqual(fix("thenquick"), "the quick")
        // A stray tap on the key next door.
        XCTAssertEqual(fix("worlkd"), "world")
        // Two wrong neighbours in one word.
        XCTAssertEqual(fix("qyick"), "quick")
        XCTAssertEqual(fix("thwre"), "there")
    }

    func testRealWordIsReplacedOnlyWhenTheTouchSaysSo() {
        let corrector = Autocorrector(lexicon: lexicon)
        let geometry = KeyGeometry(frames: frames)
        let n = frames.first { $0.key.character == "n" }!
        // "tea" typed dead centre stays "tea".
        XCTAssertNil(corrector.evaluate(typed: "tea", touches: [], geometry: geometry).autocorrect)
        // "thab" with the last tap on the b/n border reads as the far more common "than".
        let border = CGPoint(x: n.frame.minX - 1, y: n.frame.midY)
        let touches: [CGPoint?] = [center("t"), center("h"), center("a"), border]
        XCTAssertEqual(corrector.evaluate(typed: "thab", touches: touches, geometry: geometry).autocorrect, "than")
    }

    func testDigitsNeedADeliberateHitMidWord() {
        let rows = LayoutEngine.rows(layout: .qwerty, page: .letters, numberRow: true,
                                     showGlobe: false, showMic: true)
        let f = LayoutEngine.frames(rows: rows, in: CGSize(width: 400, height: 250))
        let resolver = TouchResolver()
        let five = f.first { $0.key.character == "5" }!
        let t = f.first { $0.key.character == "t" }!
        let priors: [Character: Double] = ["t": 0.6, "r": 0.2, "y": 0.2]
        // Top edge of "t": the upward shift alone must not produce a "5".
        let edge = CGPoint(x: t.frame.midX, y: t.frame.minY + 1)
        XCTAssertEqual(f[resolver.resolve(point: edge, frames: f, priors: priors, midWord: true)!].key.character, "t")
        // Bottom of the "5" key mid-word is still most likely the letter below.
        let low = CGPoint(x: five.frame.midX, y: five.frame.maxY - 3)
        XCTAssertEqual(f[resolver.resolve(point: low, frames: f, priors: priors, midWord: true)!].key.character, "t")
        // So is the very bottom of it at the start of a word.
        let start = CGPoint(x: five.frame.midX, y: five.frame.maxY - 5)
        XCTAssertEqual(f[resolver.resolve(point: start, frames: f, priors: [:], midWord: false)!].key.character, "t")
        // A clear hit on the digit always works.
        let clear = CGPoint(x: five.frame.midX, y: five.frame.midY - 4)
        XCTAssertEqual(f[resolver.resolve(point: clear, frames: f, priors: priors, midWord: true)!].key.character, "5")
    }

    func testPreviousWordChangesTheCorrection() {
        let corrector = Autocorrector(lexicon: lexicon)
        let geometry = KeyGeometry(frames: frames)
        func index(_ w: String) -> Int { lexicon.index(of: w)! }
        corrector.bigrams = BigramModel(pairs: [
            (index("you"), index("saw"), 900), (index("you"), index("work"), 100),
            (index("i"), index("was"), 1000),
            (index("hello"), index("world"), 500),
        ], triples: [
            (index("i"), index("was"), index("there"), 50), (index("i"), index("was"), index("ten"), 20),
            (index("i"), index("was"), index("quick"), 5),
        ])
        XCTAssertEqual(corrector.predictions(after: "was", twoBack: "i"), ["there", "ten", "quick"])
        // "tes" is nearest to "tea"; two words of context make it "ten".
        let noContext = corrector.evaluate(typed: "tes", touches: [], geometry: geometry).autocorrect
        let inContext = corrector.evaluate(typed: "tes", touches: [], geometry: geometry,
                                           previous: "was", twoBack: "i").autocorrect
        XCTAssertEqual(noContext, "tea")
        XCTAssertEqual(inContext, "ten")
        func fix(_ s: String, after previous: String?) -> String? {
            corrector.evaluate(typed: s, touches: [], geometry: geometry, previous: previous).autocorrect
        }
        XCTAssertEqual(fix("wirld", after: "hello"), "world")
        // A real word typed dead centre is kept without context...
        XCTAssertNil(fix("ten", after: nil))
        // ...and an unknown previous word changes nothing.
        XCTAssertNil(fix("was", after: "quick"))
        XCTAssertEqual(corrector.predictions(after: "you"), ["saw", "work"])
        XCTAssertEqual(corrector.predictions(after: "zzz"), [])
    }

    func testBigramTableRoundTrip() {
        // Header "LKB2", 20 words, 2 pairs: (1 -> 2) and (1 -> 3), 1 triple: (4, 1 -> 3).
        var bytes: [UInt8] = [76, 75, 66, 50, 20, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0]
        bytes += [2, 0, 1, 0, 3, 0, 1, 0]
        bytes += [80, 72]
        bytes += [1, 0, 4, 0]
        bytes += [3, 0]
        bytes += [40]
        let model = BigramModel(data: Data(bytes), wordCount: 20)
        XCTAssertNotNil(model)
        XCTAssertTrue(model!.knows(previous: 1))
        XCTAssertFalse(model!.knows(previous: 2))
        XCTAssertGreaterThan(model!.probability(previous: 1, next: 2), model!.probability(previous: 1, next: 3))
        XCTAssertEqual(model!.successors(of: 1, limit: 3), [2, 3])
        let context = model!.tripleContext(twoBack: 4, previous: 1)
        XCTAssertNotNil(context)
        XCTAssertEqual(model!.probability(context!, next: 3), 1, accuracy: 0.0001)
        XCTAssertEqual(model!.probability(context!, next: 2), 0)
        XCTAssertNil(model!.tripleContext(twoBack: 1, previous: 4))
        XCTAssertNil(BigramModel(data: Data(bytes), wordCount: 21))
    }

    func testNoDeadZoneBesideTheMiddleRow() {
        let resolver = TouchResolver()
        let a = frames.first { $0.key.character == "a" }!
        let l = frames.first { $0.key.character == "l" }!
        XCTAssertGreaterThan(a.frame.minX, 5)
        for y in [a.frame.midY - 8, a.frame.midY, a.frame.maxY - 2] {
            let left = resolver.resolve(point: CGPoint(x: 2, y: y), frames: frames, priors: [:])!
            XCTAssertEqual(frames[left].key.character, "a")
            let right = resolver.resolve(point: CGPoint(x: 398, y: y), frames: frames, priors: [:])!
            XCTAssertEqual(frames[right].key.character, "l")
        }
        XCTAssertEqual(l.hit.maxX, 400, accuracy: 0.001)
    }

    func testSpaceAndDeleteWinTheirBorders() {
        let resolver = TouchResolver()
        let dot = frames.first { $0.key.character == "." }!
        func kind(_ p: CGPoint, _ priors: [Character: Double] = [:]) -> KeyKind {
            frames[resolver.resolve(point: p, frames: frames, priors: priors)!].key.kind
        }
        // Left part of "." is a space; a clear hit on its right side is still ".".
        XCTAssertEqual(kind(CGPoint(x: dot.frame.minX + 0.15 * dot.frame.width, y: dot.frame.midY)), .space)
        XCTAssertEqual(kind(CGPoint(x: dot.frame.maxX - 8, y: dot.frame.midY)), .character("."))
        // Right edge of "m" deletes; how much depends on whether "m" is plausible.
        let m = frames.first { $0.key.character == "m" }!
        let nearEdge = CGPoint(x: m.frame.maxX - 3, y: m.frame.midY)
        let third = CGPoint(x: m.frame.maxX - 0.2 * m.frame.width, y: m.frame.midY)
        XCTAssertEqual(kind(nearEdge, ["m": 0.05]), .backspace)
        XCTAssertEqual(kind(third, ["m": 0.05]), .character("m"))
        // A letter the word is waiting for keeps its whole key.
        XCTAssertEqual(kind(nearEdge, ["m": 0.5]), .character("m"))
        XCTAssertEqual(kind(third, ["m": 0.001]), .backspace)
        XCTAssertEqual(kind(CGPoint(x: m.frame.midX, y: m.frame.midY), ["m": 0.001]), .character("m"))
    }

    func testSpaceBarMissOnALetterAfterAFinishedWord() {
        let resolver = TouchResolver()
        let b = frames.first { $0.key.character == "b" }!
        let low = CGPoint(x: b.frame.midX, y: b.frame.minY + 0.8 * b.frame.height)
        let high = CGPoint(x: b.frame.midX, y: b.frame.minY + 0.2 * b.frame.height)
        func kind(_ p: CGPoint, _ prior: Double, done: Bool) -> KeyKind {
            frames[resolver.resolve(point: p, frames: frames, priors: ["b": prior], midWord: true,
                                    wordComplete: done)!].key.kind
        }
        // "quick" + a low tap on B, which no word continues with: a space.
        XCTAssertEqual(kind(low, 0.001, done: true), .space)
        // Not when B carries the word on, the word is unfinished, or the tap is high.
        XCTAssertEqual(kind(low, 0.3, done: true), .character("b"))
        XCTAssertEqual(kind(low, 0.001, done: false), .character("b"))
        XCTAssertEqual(kind(high, 0.001, done: true), .character("b"))
    }

    func testLikelyLetterBesideDeleteIsNotDeleted() {
        let resolver = TouchResolver()
        let del = frames.first { $0.key.kind == .backspace }!
        let nearM = CGPoint(x: del.frame.minX + 0.15 * del.frame.width, y: del.frame.midY)
        let middle = CGPoint(x: del.frame.midX, y: del.frame.midY)
        func kind(_ p: CGPoint, _ prior: Double) -> KeyKind {
            frames[resolver.resolve(point: p, frames: frames, priors: ["m": prior], midWord: true)!].key.kind
        }
        // The word is waiting for "m": the near part of delete types it.
        XCTAssertEqual(kind(nearM, 0.4), .character("m"))
        // Not when "m" is no more likely than anything else, or on a clear hit.
        XCTAssertEqual(kind(nearM, 0.02), .backspace)
        XCTAssertEqual(kind(middle, 0.4), .backspace)
    }

    func testLearnedAimMovesTheKey() {
        var resolver = TouchResolver()
        let o = frames.first { $0.key.character == "o" }!
        let edge = CGPoint(x: o.frame.maxX - 2, y: o.frame.midY)
        func letter() -> String? {
            frames[resolver.resolve(point: edge, frames: frames, priors: [:])!].key.character
        }
        XCTAssertEqual(letter(), "o")
        // Someone who always lands left of P means P here.
        resolver.aim = ["p": CGPoint(x: -0.35, y: 0)]
        XCTAssertEqual(letter(), "p")
    }

    func testSuggestionsIncludeCompletions() {
        let corrector = Autocorrector(lexicon: lexicon)
        let result = corrector.evaluate(typed: "wor", touches: [], geometry: KeyGeometry(frames: frames))
        XCTAssertTrue(result.suggestions.contains("work"))
        XCTAssertLessThanOrEqual(result.suggestions.count, 3)
    }
}
