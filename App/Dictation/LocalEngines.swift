import CoreML
import FluidAudio
import Foundation

/// Runs whichever on-device model is selected in the catalog.
enum LocalEngine {
    private static let preparedKey = "preparedModels"

    /// Models that have been downloaded and loaded at least once on this phone.
    static var prepared: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: preparedKey) ?? [])
    }

    /// Downloads the model if needed and loads it into memory.
    static func prepare(_ id: String) async throws {
        guard let model = ModelCatalog.model(id) else {
            throw DictationError.message("Unknown model. Pick one in Local models.")
        }
        guard model.isSupportedHere else {
            throw DictationError.message("\(model.name) needs iOS 18 or later")
        }
        switch model.family {
        case .parakeet:
            await WhisperEngine.shared.unload()
            try await ParakeetEngine.shared.load(model.key)
        case .whisper:
            await ParakeetEngine.shared.unload()
            try await WhisperEngine.shared.load(model.key)
        }
        var done = prepared
        done.insert(id)
        UserDefaults.standard.set(Array(done), forKey: preparedKey)
    }

    static func transcribe(_ samples: [Float], id: String, language: String) async throws -> String {
        try await prepare(id)
        guard let model = ModelCatalog.model(id) else { return "" }
        switch model.family {
        case .parakeet:
            return try await ParakeetEngine.shared.transcribe(samples)
        case .whisper:
            return try await WhisperEngine.shared.transcribe(samples, model: model.key, language: language)
        }
    }

    /// Frees model memory; the model reloads on the next dictation.
    static func unloadAll() async {
        await ParakeetEngine.shared.unload()
        await WhisperEngine.shared.unload()
    }
}

/// NVIDIA Parakeet family through FluidAudio (Core ML).
actor ParakeetEngine {
    static let shared = ParakeetEngine()

    private var manager: AsrManager?
    private var loadedKey: String?

    private static func version(_ key: String) -> AsrModelVersion? {
        switch key {
        case "v2": return .v2
        case "v3": return .v3
        case "ultra": return .ultra
        case "redux": return .redux
        case "phonon2": return .phonon2
        case "phonon25": return .phonon25
        case "bark3": return .bark3
        case "tdtCtc110m": return .tdtCtc110m
        case "tdtJa": return .tdtJa
        default: return nil
        }
    }

    func load(_ key: String) async throws {
        if loadedKey == key, manager != nil { return }
        guard let version = ParakeetEngine.version(key) else {
            throw DictationError.message("Unknown Parakeet model")
        }
        await unload()
        // Neural Engine, not GPU: iOS forbids GPU work while the app is in the background.
        let models = try await AsrModels.downloadAndLoad(version: version, encoderComputeUnits: .cpuAndNeuralEngine)
        let asr = AsrManager(config: .default)
        try await asr.loadModels(models)
        manager = asr
        loadedKey = key
    }

    func unload() async {
        await manager?.cleanup()
        manager = nil
        loadedKey = nil
    }

    func transcribe(_ samples: [Float]) async throws -> String {
        guard let manager else { throw DictationError.message("Parakeet model is not loaded") }
        let layers = await manager.decoderLayerCount
        var state = TdtDecoderState.make(decoderLayers: layers)
        let result = try await manager.transcribe(samples, decoderState: &state)
        return result.text
    }
}
