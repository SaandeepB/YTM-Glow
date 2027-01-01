import CoreML
import Foundation

/// The bundled voice model (see Resources/SingerVoice-LICENSE.txt), run on this Mac.
/// Loaded on first use.
public actor VoiceModel: VoiceScoring {
    private let url: URL
    private var loading: Task<MLModel?, Never>?

    public init(url: URL) { self.url = url }

    /// From the app bundle, or Resources/ when run with `swift run`.
    public static var defaultURL: URL {
        let name = "SingerVoice.mlpackage"
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent(name), FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        return URL(fileURLWithPath: "Resources/\(name)")
    }

    public func score(_ samples: [Float]) async -> Double? {
        guard let model = await load(),
              let input = try? MLMultiArray(shape: [1, NSNumber(value: samples.count)], dataType: .float32) else { return nil }
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in _ = buffer.update(from: samples) }
        guard let features = try? MLDictionaryFeatureProvider(dictionary: ["audio": input]),
              let output = try? await model.prediction(from: features) else { return nil }
        return output.featureValue(for: "score")?.multiArrayValue?[0].doubleValue
    }

    private func load() async -> MLModel? {
        if let loading { return await loading.value }
        let task = Task { [url] () -> MLModel? in
            do {
                let compiled = try await MLModel.compileModel(at: url)
                defer { try? FileManager.default.removeItem(at: compiled) }
                let configuration = MLModelConfiguration()
                configuration.computeUnits = .cpuAndGPU
                return try await MLModel.load(contentsOf: compiled, configuration: configuration)
            } catch {
                Log.player.error("Voice model unavailable: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        loading = task
        return await task.value
    }
}
