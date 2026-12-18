import Foundation
import Combine

@MainActor final class Scribe: ObservableObject {
    @Published var status = "Connecting…"
    @Published var running = false
    @Published var live = false
    @Published var captions = Captions()
    @Published var source: AudioSource = CommandLine.arguments.contains("--microphone") ? .microphone : .both {
        didSet { if oldValue != source && running { stop(); start() } }
    }
    private var socket: URLSessionWebSocketTask?
    private var audio: AudioCapture?
    private var session: Task<Void, Never>?
    private var pending = 0
    let profiles = Profiles()
    @Published var speakers: [String: Speaker] = [:]
    private let model = VoiceModel()
    private lazy var nextID = profiles.nextNumber
    private var pcm = Data()
    private var sent = 0

    func start() {
        guard let key = ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"], !key.isEmpty
        else { return stop("Missing ElevenLabs key") }
        status = "Connecting…"
        running = true
        session = Task {
            guard !Task.isCancelled else { return }
            let input = AudioCapture()
            input.onError = { [weak self] message in self?.stop(message) }
            input.onAudio = { [weak self] data in self?.send(data) }
            audio = input
            do { try await input.start(source) }
            catch { if !Task.isCancelled { stop(error.localizedDescription) }; return }
            guard !Task.isCancelled else { return input.stop() }
            var delay = 1
            while !Task.isCancelled {
                let url = "wss://api.elevenlabs.io/v1/speech-to-text/realtime?model_id=scribe_v3_live"
                    + "&language_code=en&audio_format=pcm_16000&commit_strategy=turn_prediction&vad_silence_threshold_secs=0.6"
                    + "&diarize=true"
                var req = URLRequest(url: URL(string: url)!, timeoutInterval: 12)
                req.setValue(key, forHTTPHeaderField: "xi-api-key")
                let ws = URLSession.shared.webSocketTask(with: req)
                socket = ws
                pending = 0
                ws.resume()
                do {
                    while !Task.isCancelled {
                        let message = try await ws.receive()
                        guard socket === ws else { return }
                        let data: Data
                        switch message {
                        case .data(let bytes): data = bytes
                        case .string(let text): data = Data(text.utf8)
                        @unknown default: continue
                        }
                        let event = try JSONDecoder().decode(Event.self, from: data)
                        switch event.message_type {
                        case "session_started":
                            live = true
                            delay = 1
                            speakers = [:]
                        case "partial_transcript", "committed_transcript", "diarized_transcript", "speakers_merged":
                            handle(event)
                        case "warning": break
                        default:
                            if let reason = event.error { return stop(reason) }
                        }
                    }
                } catch {
                    guard socket === ws else { return }
                    if let code = (ws.response as? HTTPURLResponse)?.statusCode, (400..<500).contains(code) {
                        return stop("ElevenLabs refused connection (\(code))")
                    }
                    disconnect()
                    if delay > 16 { return stop(error.localizedDescription) }
                    status = "Reconnecting in \(delay)s…"
                    try? await Task.sleep(for: .seconds(delay))
                    delay *= 2
                }
            }
        }
    }

    func send(_ pcm: Data) {
        guard live, let ws = socket else { return }
        guard pending < 20 else { return ws.cancel() }
        pending += 1
        buffer(pcm)
        let json = #"{"message_type":"input_audio_chunk","sample_rate":16000,"audio_base_64":"\#(pcm.base64EncodedString())"}"#
        ws.send(.string(json)) { error in
            DispatchQueue.main.async {
                guard self.socket === ws else { return }
                self.pending -= 1
                if error != nil { ws.cancel() }
            }
        }
    }

    private func disconnect() {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        live = false
        captions.finish()
        pcm = Data()
        sent = 0
        for speaker in speakers.values { speaker.collecting = Data() }
    }

    func stop(_ message: String = "Paused") {
        session?.cancel()
        session = nil
        audio?.stop()
        audio = nil
        disconnect()
        status = message
        running = false
    }

    struct Event: Decodable {
        struct Word: Decodable {
            let text: String
            let speaker_id: String?
            let start, end: Double?
        }
        let message_type: String
        let text, error, from_speaker_id, to_speaker_id: String?
        let words: [Word]?
        let segment_index: Int?
    }

    func handle(_ event: Event) {
        if let from = event.from_speaker_id, let to = event.to_speaker_id, let old = speakers.removeValue(forKey: from) {
            guard let target = speakers[to] else { speakers[to] = old; return }
            if old.identified && !target.identified {
                target.number = old.number
                target.identified = true
                target.provisional = old.provisional
                if !target.alias.isEmpty { profiles.rename(target, target.alias) }
            }
            if target.alias.isEmpty && !old.alias.isEmpty { profiles.rename(target, old.alias) }
            if old.forgotten { target.forgotten = true }
            for i in captions.recent.indices {
                captions.recent[i].speakers = captions.recent[i].speakers.map { $0 === old ? target : $0 }
            }
            captions.current.speakers = captions.current.speakers.map { $0 === old ? target : $0 }
            return
        }
        let words = (event.words ?? []).filter { !$0.text.allSatisfy(\.isWhitespace) }
        let labels = words.map { word -> Speaker? in
            guard let key = word.speaker_id else { return nil }
            if let known = speakers[key] { return known }
            let speaker = Speaker(nextID)
            nextID += 1
            speakers[key] = speaker
            return speaker
        }
        if event.message_type != "diarized_transcript" {
            captions.update(event.text ?? "", final: event.message_type == "committed_transcript",
                            index: event.segment_index, speakers: labels)
            return
        }
        guard let index = event.segment_index, let i = captions.recent.lastIndex(where: { $0.index == index }) else { return }
        captions.recent[i].speakers = labels
        var first = 0
        while first < words.count {
            let end = labels[first...].firstIndex { $0 !== labels[first] } ?? words.count
            if let speaker = labels[first] {
                speaker.quote = words[first..<end].map(\.text).joined(separator: " ")
                if let a = words[first].start, let b = words[end - 1].end { collect(speaker, a, b) }
            }
            first = end
        }
    }

    func buffer(_ data: Data) {
        pcm.append(data)
        sent += data.count
        if pcm.count > 32_000 * 60 { pcm.removeFirst(32_000 * 10) }
    }

    private func collect(_ speaker: Speaker, _ start: Double, _ end: Double) {
        guard !speaker.analyzing, speaker.needsMatch,
              0 <= start, start < end, end <= Double(sent)/32000 + 0.2 else { return }
        let base = pcm.endIndex - sent
        let lo = max(pcm.startIndex, base + Int(start * 16000) * 2)
        let hi = min(pcm.endIndex, base + Int(end * 16000) * 2, lo + 192000)
        guard hi - lo >= 6400 else { return }
        speaker.collecting.append(pcm[lo..<hi])
        analyze(speaker)
    }

    func rename(_ speaker: Speaker, _ name: String) {
        profiles.rename(speaker, name)
        analyze(speaker)
    }

    private func analyze(_ speaker: Speaker) {
        guard speaker.needsMatch, !speaker.analyzing,
              speaker.collecting.count >= (speaker.alias.isEmpty ? 96000 : 48000) else { return }
        let audio = speaker.collecting
        speaker.collecting = Data()
        speaker.analyzing = true
        Task {
            defer { speaker.analyzing = false }
            do {
                let sample = try await model.profile(audio)
                guard speaker.needsMatch, speakers.values.contains(where: { $0 === speaker }) else { return }
                speaker.problem = nil
                profiles.identify(speaker, sample: sample)
            } catch { speaker.problem = error.localizedDescription }
        }
    }
}
