import Foundation

/// One downloadable on-device speech model.
struct LocalModel: Identifiable, Equatable {
    enum Family: String {
        case parakeet = "Parakeet"
        case whisper = "Whisper"
    }

    /// "parakeet:<version>" or "whisper:<folder name on Hugging Face>".
    let id: String
    let family: Family
    let name: String
    let sizeMB: Int
    /// True when the library does not publish a size and this is an estimate.
    var sizeEstimated = false
    let languages: String
    /// 1 (rough) to 5 (best); nil when there are no published numbers to judge by.
    let accuracy: Int?
    /// 1 (slow) to 5 (near instant).
    let speed: Int
    let goodFor: String
    let badFor: String
    var needsIOS18 = false
    var recommended = false

    /// The part of `id` after the family prefix.
    var key: String { String(id.split(separator: ":", maxSplits: 1).last ?? "") }

    var sizeText: String {
        let text = sizeMB >= 1000 ? String(format: "%.1f GB", Double(sizeMB) / 1000) : "\(sizeMB) MB"
        return sizeEstimated ? "about " + text : text
    }

    var isSupportedHere: Bool {
        if needsIOS18 {
            if #available(iOS 18, *) { return true }
            return false
        }
        return true
    }
}

enum ModelCatalog {
    static let defaultID = "parakeet:v3"

    static func model(_ id: String) -> LocalModel? { all.first { $0.id == id } }

    static let all: [LocalModel] = [
        // MARK: Parakeet (NVIDIA, via FluidAudio) — fast, punctuated, European languages
        LocalModel(
            id: "parakeet:ultra", family: .parakeet, name: "Parakeet Ultra", sizeMB: 595,
            languages: "25 European languages", accuracy: 5, speed: 5,
            goodFor: "Best all-round choice: the most accurate Parakeet, with punctuation and capitals, and it finishes almost as soon as you stop talking.",
            badFor: "No Asian, Arabic or Indic languages. Large download.",
            recommended: true),
        LocalModel(
            id: "parakeet:v3", family: .parakeet, name: "Parakeet TDT v3", sizeMB: 480,
            languages: "25 European languages", accuracy: 4, speed: 5,
            goodFor: "Everyday dictation in English or another European language; a little smaller than Ultra.",
            badFor: "Slightly more mistakes than Ultra, mostly outside English. No Asian languages."),
        LocalModel(
            id: "parakeet:v2", family: .parakeet, name: "Parakeet TDT v2", sizeMB: 480, sizeEstimated: true,
            languages: "English only", accuracy: 4, speed: 5,
            goodFor: "English-only dictation when you never switch language.",
            badFor: "Understands English only; other languages come out as nonsense."),
        LocalModel(
            id: "parakeet:redux", family: .parakeet, name: "Parakeet Redux", sizeMB: 220,
            languages: "25 European languages", accuracy: 4, speed: 5,
            goodFor: "Most of v3's quality in under half the space; good when storage is tight.",
            badFor: "A touch weaker than v3 on English. Needs iOS 18.",
            needsIOS18: true),
        LocalModel(
            id: "parakeet:tdtCtc110m", family: .parakeet, name: "Parakeet 110M", sizeMB: 130, sizeEstimated: true,
            languages: "English only", accuracy: 3, speed: 5,
            goodFor: "Smallest Parakeet: quick notes and short messages, light on memory so iOS is least likely to drop it.",
            badFor: "More slips on names, jargon and long sentences."),
        LocalModel(
            id: "parakeet:tdtJa", family: .parakeet, name: "Parakeet Japanese", sizeMB: 480, sizeEstimated: true,
            languages: "Japanese only", accuracy: 4, speed: 5,
            goodFor: "Japanese dictation.",
            badFor: "Japanese only."),
        LocalModel(
            id: "parakeet:phonon25", family: .parakeet, name: "Phonon 2.5", sizeMB: 358,
            languages: "25 European languages", accuracy: nil, speed: 5,
            goodFor: "A mid-sized multilingual alternative to try against Parakeet v3.",
            badFor: "No published accuracy figures to compare, so judge it on your own voice. Needs iOS 18.",
            needsIOS18: true),
        LocalModel(
            id: "parakeet:phonon2", family: .parakeet, name: "Phonon 2", sizeMB: 321,
            languages: "English only", accuracy: nil, speed: 5,
            goodFor: "A mid-sized English alternative to try against Parakeet v2.",
            badFor: "No published accuracy figures to compare. English only. Needs iOS 18.",
            needsIOS18: true),
        LocalModel(
            id: "parakeet:bark3", family: .parakeet, name: "Bark 3.0", sizeMB: 399,
            languages: "English only", accuracy: nil, speed: 5,
            goodFor: "Another English model to compare if Parakeet mishears you.",
            badFor: "No published accuracy figures to compare. English only. Needs iOS 18.",
            needsIOS18: true),

        // MARK: Whisper (OpenAI, via WhisperKit) — slower, ~100 languages
        LocalModel(
            id: "whisper:openai_whisper-large-v3_947MB", family: .whisper, name: "Whisper Large v3", sizeMB: 947,
            languages: "About 100 languages", accuracy: 5, speed: 1,
            goodFor: "Strong accents, mixed languages, noisy rooms, and languages Parakeet does not cover.",
            badFor: "Slow (several seconds per sentence) and heavy on memory, so iOS may unload it in the background. iPhone 14 or newer."),
        LocalModel(
            id: "whisper:openai_whisper-large-v3-v20240930_626MB", family: .whisper, name: "Whisper Large v3 Turbo", sizeMB: 626,
            languages: "About 100 languages", accuracy: 4, speed: 2,
            goodFor: "Best Whisper balance: near Large v3 quality at a fraction of the wait. The pick for non-European languages.",
            badFor: "Still slower than any Parakeet. Can invent words during long silences. iPhone 14 or newer."),
        LocalModel(
            id: "whisper:distil-whisper_distil-large-v3_594MB", family: .whisper, name: "Distil-Whisper Large v3", sizeMB: 594,
            languages: "English only", accuracy: 4, speed: 3,
            goodFor: "Long English dictation with Whisper's tolerance for accents and background noise.",
            badFor: "English only, and Parakeet is faster at similar accuracy. iPhone 14 or newer."),
        LocalModel(
            id: "whisper:openai_whisper-small_216MB", family: .whisper, name: "Whisper Small", sizeMB: 216,
            languages: "About 100 languages", accuracy: 3, speed: 3,
            goodFor: "Multilingual dictation on older phones or when storage is tight.",
            badFor: "Noticeably more errors than the large models, especially outside major languages."),
        LocalModel(
            id: "whisper:openai_whisper-small.en_217MB", family: .whisper, name: "Whisper Small (English)", sizeMB: 217,
            languages: "English only", accuracy: 3, speed: 3,
            goodFor: "Decent English on older phones.",
            badFor: "Parakeet 110M is smaller and faster for similar results."),
        LocalModel(
            id: "whisper:openai_whisper-base", family: .whisper, name: "Whisper Base", sizeMB: 145, sizeEstimated: true,
            languages: "About 100 languages", accuracy: 2, speed: 4,
            goodFor: "Short, clearly spoken phrases in many languages on any iPhone.",
            badFor: "Frequent mistakes on names, numbers and fast speech."),
        LocalModel(
            id: "whisper:openai_whisper-base.en", family: .whisper, name: "Whisper Base (English)", sizeMB: 145, sizeEstimated: true,
            languages: "English only", accuracy: 2, speed: 4,
            goodFor: "Short English phrases on any iPhone.",
            badFor: "Frequent mistakes on names, numbers and fast speech."),
        LocalModel(
            id: "whisper:openai_whisper-tiny", family: .whisper, name: "Whisper Tiny", sizeMB: 75, sizeEstimated: true,
            languages: "About 100 languages", accuracy: 1, speed: 5,
            goodFor: "Testing that local dictation works; the smallest download.",
            badFor: "Too error-prone for real writing."),
        LocalModel(
            id: "whisper:openai_whisper-tiny.en", family: .whisper, name: "Whisper Tiny (English)", sizeMB: 75, sizeEstimated: true,
            languages: "English only", accuracy: 1, speed: 5,
            goodFor: "Testing that local dictation works; the smallest download.",
            badFor: "Too error-prone for real writing."),
    ]
}
