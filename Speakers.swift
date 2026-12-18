import CoreML
import Accelerate
import Observation

actor VoiceModel {
    private var models: [String: MLModel] = [:]

    private func predict(_ name: String, _ key: String, _ input: MLMultiArray, _ output: String) throws -> MLMultiArray {
        if models[name] == nil {
            let dir = Bundle.main.executableURL!.deletingLastPathComponent()
            let config = MLModelConfiguration()
            config.computeUnits = .cpuOnly
            models[name] = try MLModel(contentsOf: dir.appending(path: "campplus-v2/CamPlus\(name)_v2.mlmodelc"), configuration: config)
        }
        let inputs = try MLDictionaryFeatureProvider(dictionary: [key: MLFeatureValue(multiArray: input)])
        let result = try models[name]!.prediction(from: inputs)
        guard let values = result.featureValue(for: output)?.multiArrayValue else { throw CocoaError(.coderInvalidValue) }
        return values
    }

    func profile(_ audio: Data) throws -> [Float] {
        let pcm = audio.withUnsafeBytes { $0.bindMemory(to: Int16.self).map(Float.init) }
        let wave = MLMultiArray(MLShapedArray(scalars: pcm, shape: [1, pcm.count]))
        let features = try predict("Preprocessor", "waveform", wave, "features")
        // CAM++ expects each frequency band centered across this utterance.
        let frames = features.shape[1].intValue
        features.withUnsafeMutableBytes { bytes, strides in
            let data = bytes.bindMemory(to: Float.self)
            for band in 0..<80 {
                let column = data.baseAddress! + band * strides[2]
                var mean: Float = 0
                vDSP_meanv(column, strides[1], &mean, vDSP_Length(frames))
                for i in 0..<frames { column[i * strides[1]] -= mean }
            }
        }
        let output = try predict("Plus", "feats", features, "embedding")
        let vector = MLShapedArray<Float>(converting: output).scalars
        let norm = sqrt(vDSP.sumOfSquares(vector))
        guard norm > 0, norm.isFinite else { throw CocoaError(.coderInvalidValue) }
        return vDSP.divide(vector, norm)
    }
}

@Observable final class Profiles {
    private let file: URL
    private struct Profile: Codable { var name: String; let voice: [Float] }
    private var saved: [Int: Profile] = [:]
    var nextNumber: Int { (saved.keys.max() ?? 0) + 1 }
    var error: String?

    init() {
        let path = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? ""
        let root = path.hasPrefix("/") ? URL(filePath: path) : URL.homeDirectory.appending(path: ".config")
        file = root.appending(path: "fastcaptions/speakers.json")
        do { saved = try JSONDecoder().decode([Int: Profile].self, from: Data(contentsOf: file)) }
        catch CocoaError.fileReadNoSuchFile {}
        catch { self.error = "Cannot read voice profiles: \(error.localizedDescription)" }
    }

    private func references(_ number: Int) -> [Int] {
        guard let name = saved[number]?.name, !name.isEmpty else { return [number] }
        return saved.compactMap { $0.value.name == name ? $0.key : nil }
    }

    private func identity(_ number: Int) -> Int { references(number).min() ?? number }

    private func change(_ number: Int, to profile: Profile?) {
        guard error == nil else { return }
        var next = saved
        next[number] = profile
        for id in references(number) where id != number {
            if let profile { next[id]?.name = profile.name }
            else { next[id] = nil }
        }
        do { try write(next); saved = next }
        catch { self.error = "Could not save voice profiles: \(error.localizedDescription)" }
    }

    private func write(_ next: [Int: Profile]) throws {
        let dir = file.deletingLastPathComponent(), fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = dir.appending(path: UUID().uuidString)
        let data = try JSONEncoder().encode(next)
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard Darwin.rename(tmp.path, file.path) == 0 else {
            try? fm.removeItem(at: tmp)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private func match(_ sample: [Float], for speaker: Speaker) -> Int? {
        let scores = saved.filter { $0.key != speaker.number && $0.value.voice.count == sample.count }
            .map { ($0.key, vDSP.dot($0.value.voice, sample)) }.sorted { $0.1 > $1.1 }
        guard let (id, score) = scores.first, score >= 0.65, let profile = saved[id] else { return nil }
        if speaker.identified && profile.name.isEmpty { return nil }
        if speaker.manuallyNamed && !profile.name.isEmpty && profile.name != speaker.alias { return nil }
        let sameSpeaker = Set(references(id))
        let rival = scores.first { !sameSpeaker.contains($0.0) }
        return score - (rival?.1 ?? 0) >= 0.1 ? id : nil
    }

    func identify(_ speaker: Speaker, sample: [Float]) {
        guard speaker.needsMatch else { return }
        if let id = match(sample, for: speaker), let profile = saved[id] {
            // A better sample can supersede the unnamed slot we just created, never a saved name.
            if speaker.provisional, saved[speaker.number]?.name == "" { change(speaker.number, to: nil) }
            speaker.number = id
            speaker.provisional = false
            if !speaker.manuallyNamed { speaker.alias = profile.name }
            else if profile.name != speaker.alias { rename(speaker, speaker.alias) }
        } else if !speaker.identified {
            speaker.provisional = speaker.alias.isEmpty
            change(speaker.number, to: Profile(name: speaker.alias, voice: sample))
        }
        speaker.number = identity(speaker.number)
        speaker.identified = true
    }

    func rename(_ speaker: Speaker, _ name: String) {
        speaker.alias = name
        speaker.manuallyNamed = true
        speaker.provisional = false
        guard var profile = saved[speaker.number] else { return }
        profile.name = name
        change(speaker.number, to: profile)
        speaker.number = identity(speaker.number)
    }

    func forget(_ speaker: Speaker) {
        speaker.forgotten = true
        speaker.alias = ""
        speaker.collecting = Data()
        if saved[speaker.number] != nil { change(speaker.number, to: nil) }
    }
}

@Observable final class Speaker: Identifiable {
    var number: Int
    var alias = ""
    var quote = ""
    var label: String { alias.isEmpty ? String(number) : alias }
    var identified = false
    var manuallyNamed = false
    var provisional = false
    var needsMatch: Bool { !forgotten && (!identified || (alias.isEmpty && !manuallyNamed)) }
    var forgotten = false
    var problem: String?
    var collecting = Data()
    var analyzing = false
    init(_ number: Int) { self.number = number }
}
