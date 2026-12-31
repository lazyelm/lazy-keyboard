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

    func testSuggestionsIncludeCompletions() {
        let corrector = Autocorrector(lexicon: lexicon)
        let result = corrector.evaluate(typed: "wor", touches: [], geometry: KeyGeometry(frames: frames))
        XCTAssertTrue(result.suggestions.contains("work"))
        XCTAssertLessThanOrEqual(result.suggestions.count, 3)
    }
}
