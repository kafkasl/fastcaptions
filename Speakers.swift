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
    var examples: URL { file.deletingLastPathComponent().appending(path: "corrections") }
    private struct Profile: Codable {
        var name: String
        let voice: [Float]
        var others: [[Float]]?
        static let minimum: Float = 0.5

        var threshold: Float {
            guard let others, others.count == 2, others.allSatisfy({ $0.count == voice.count }) else { return 0.65 }
            let a = others[0], b = others[1]
            let weakest = min(vDSP.dot(voice, a), vDSP.dot(voice, b), vDSP.dot(a, b))
            return max(Self.minimum, weakest - 0.1)
        }
    }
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

    func identify(_ speaker: Speaker, sample: [Float], reserved: [String]) {
        guard speaker.needsMatch else { return }
        speaker.attempts += 1
        let scores = saved.mapValues { profile -> Float in
            let voices = [profile.voice] + (profile.others ?? [])
            let values = voices.filter { $0.count == sample.count }.map { vDSP.dot($0, sample) }.sorted(by: >)
            // A trained profile needs two agreeing examples; a legacy profile has only one.
            return values.count >= 2 ? values[1] : values.first ?? 0
        }
        if SpeakerEdit.saveCorrections { speaker.match = VoiceMatch(embedding: sample, scores: scores) }
        let ranked = scores.sorted { $0.value > $1.value }
        if !speaker.identified {
            if speaker.alias.isEmpty, let old = ranked.first(where: { saved[$0.key]?.name == "" }), old.value >= 0.65 {
                speaker.number = old.key
            } else {
                speaker.provisional = speaker.alias.isEmpty
                change(speaker.number, to: Profile(name: speaker.alias, voice: sample))
            }
            speaker.identified = true
        }

        if let training = speaker.training {
            let close = training.filter { vDSP.dot(sample, $0) >= Profile.minimum }
            for i in close.indices {
                let a = close[i]
                if let b = close.dropFirst(i + 1).first(where: { vDSP.dot(a, $0) >= Profile.minimum }) {
                    change(speaker.number, to: Profile(name: speaker.alias, voice: sample, others: [a, b]))
                    speaker.training = nil
                    return
                }
            }
            speaker.training?.append(sample)
            return
        }

        let named = ranked.filter { saved[$0.key]?.name.isEmpty == false }
        let last = speaker.candidate
        speaker.candidate = nil
        guard let best = named.first(where: { id, score in
            (speaker.alias.isEmpty || id == speaker.number) && score >= (saved[id]?.threshold ?? 0.65)
        }), let profile = saved[best.key] else { return }
        guard !speaker.alias.isEmpty || !reserved.contains(profile.name) else { return }
        let rival = named.first { saved[$0.key]?.name != profile.name }?.value ?? 0
        guard best.value - rival >= 0.1 else { return }
        speaker.candidate = profile.name
        guard last == profile.name else { return }
        if speaker.provisional, saved[speaker.number]?.name == "" { change(speaker.number, to: nil) }
        speaker.number = identity(best.key)
        speaker.alias = profile.name
        speaker.provisional = false
        speaker.confirmed = true
    }

    func rename(_ speaker: Speaker, _ name: String, wholeGroup: Bool = false) {
        speaker.alias = name
        if !wholeGroup {
            speaker.attempts = 0
            speaker.training = name.isEmpty ? nil : []
            speaker.candidate = nil
            speaker.confirmed = false
        }
        speaker.provisional = false
        guard var profile = saved[speaker.number], wholeGroup || profile.name.isEmpty else { return }
        profile.name = name
        change(speaker.number, to: profile)
    }

    func forget(_ speaker: Speaker) {
        speaker.forgotten = true
        speaker.match = nil
        speaker.alias = ""
        speaker.collecting = Data()
        if saved[speaker.number] != nil { change(speaker.number, to: nil) }
    }
}

@Observable final class Speaker: Identifiable {
    var number: Int
    var alias = ""
    var match: VoiceMatch?
    var label: String { alias.isEmpty ? String(number) : alias }
    var identified = false
    var provisional = false
    var attempts = 0
    var training: [[Float]]?
    var candidate: String?
    var confirmed = false
    var needsMatch: Bool { !forgotten && !confirmed && attempts < 32 }
    var forgotten = false
    var problem: String?
    var collecting = Data()
    var analyzing = false
    init(_ number: Int) { self.number = number }
}
