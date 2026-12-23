import AVFoundation
import FluidAudio

// One timeline per input. Nemotron returns eight probabilities every 10 ms.
private final class Track {
    let recognizer = StreamingUnifiedAsrManager(config: UnifiedConfig(chunkFrames: 7, rightFrames: 7),
                                                encoderPrecision: .fp16, decoding: .beamSearch)
    let diarizer: Nemotron3Diarizer
    let channel: Int
    var tokens = [TokenTiming]()
    var samples = [Float]()
    var frames = [(speaker: String?, clean: Bool)]()
    var offset = 0

    init(_ channel: Int, models: Nemotron3Models) {
        self.channel = channel
        diarizer = Nemotron3Diarizer(config: .low, models: models)
    }

    func recognize(_ audio: [Float]) async throws -> [TokenTiming] {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(audio.count))!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(from: audio, count: audio.count)
        try await recognizer.appendAudio(buffer)
        try await recognizer.processBufferedAudio()
        return await recognizer.consumeTokenTimings()
    }

    func diarize(_ audio: [Float]) async throws -> [Nemotron3ChunkResult] {
        diarizer.appendAudio(audio)
        return try diarizer.processBufferedAudio()
    }

    func append(_ chunk: Nemotron3ChunkResult) {
        let n = chunk.numSpeakers
        for i in stride(from: 0, to: chunk.probabilities.count, by: n) {
            let p = chunk.probabilities[i..<(i + n)]
            let best = p.indices.max { p[$0] < p[$1] }!
            let key = p[best] >= 0.5 ? "\(channel):\(best - i)" : nil
            let clean = p[best] >= 0.8 && !p.indices.contains { $0 != best && p[$0] > 0.2 }
            frames.append((key, clean))
        }
        if frames.count > 6000 {
            frames.removeFirst(1000)
            samples.removeFirst(160000)
            offset += 1000
        }
    }

    func range(_ start: Double, _ end: Double) -> Range<Int> {
        let lo = Int(start * 100) - offset
        return (lo..<max(lo, Int(end * 100) - offset)).clamped(to: frames.indices)
    }

    func word(_ timing: WordTiming) -> Scribe.Event.Word {
        let window = range(timing.startTime - 0.12, timing.endTime + 0.08)
        let speakers = frames[window].compactMap(\.speaker)
        let votes = Dictionary(grouping: speakers, by: { $0 })
        let id = votes.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }?.key
        return .init(text: timing.word, speaker_id: id, start: timing.startTime, end: timing.endTime)
    }

    func collect(_ speaker: String, from start: Double, to end: Double) -> [Float] {
        var audio = [Float]()
        for i in range(start, end) where frames[i].clean && frames[i].speaker == speaker {
            audio.append(contentsOf: samples[(i * 160)..<(i * 160 + 160)])
        }
        return audio
    }
}

final class Local {
    private var tracks = [Track]()

    @MainActor func run(_ input: AudioCapture, in scribe: Scribe) async throws {
        try await load(scribe.source)
        try Task.checkCancellation()
        let (stream, queue) = AsyncStream<[[Float]]>.makeStream(bufferingPolicy: .bufferingOldest(50))
        input.onAudio = { [weak scribe] mix, tracks in
            guard let scribe, scribe.live else { return }
            if case .dropped = queue.yield(tracks) { return scribe.stop("Local transcription fell behind") }
            scribe.buffer(mix)
        }
        try await input.start(scribe.source)
        try Task.checkCancellation()
        scribe.live = true
        for await tracks in stream { try await process(tracks, in: scribe) }
    }

    func load(_ source: AudioSource) async throws {
        let models = try await Nemotron3Models.loadFromHuggingFace(config: .low)
        for i in 0..<(source == .both ? 2 : 1) {
            try Task.checkCancellation()
            let track = Track(i, models: models)
            try await track.recognizer.loadModels()
            tracks.append(track)
        }
    }

    func sample(_ turn: Turn) -> Data {
        guard let key = turn.words.first?.speaker_id, let start = turn.start, let end = turn.end else { return Data() }
        return AudioCapture.pcm(tracks.flatMap { $0.collect(key, from: start, to: end) })
    }

    @MainActor func process(_ audio: [[Float]], in scribe: Scribe) async throws {
        var changed = false
        for (track, samples) in zip(tracks, audio) {
            async let activity = track.diarize(samples)
            let tokens = try await track.recognize(samples)
            let chunks = try await activity
            try Task.checkCancellation()
            track.samples += samples
            chunks.forEach(track.append)
            track.tokens += tokens
            if !tokens.isEmpty || !chunks.isEmpty { changed = true }
        }
        let active = tracks.filter { !$0.tokens.isEmpty }
        guard changed, !active.isEmpty else { return }

        // Keep simultaneous sentences together rather than interleaving their words.
        var preview = [Scribe.Event.Word]()
        for track in active.sorted(by: { $0.tokens[0].startTime < $1.tokens[0].startTime }) {
            let tokens = track.tokens
            var cut = 0, count = 0
            for (i, token) in tokens.enumerated() {
                if isWordBoundary(token.token) {
                    if count >= 15 { cut = i; count = 0 }
                    count += 1
                }
                if count > 1, let last = token.token.last, ".?!".contains(last) { cut = i + 1; count = 0 }
            }
            if cut > 0 {
                scribe.commit(buildWordTimings(from: Array(tokens.prefix(cut))).map(track.word))
                track.tokens.removeFirst(cut)
            }
            preview += buildWordTimings(from: track.tokens).map(track.word)
        }
        scribe.captions.preview(preview.map(\.text), through: max(0, preview.count - 1),
                                turns: scribe.turns(for: preview, learn: false))
    }
}
