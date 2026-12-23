import Foundation
import Combine

@MainActor final class Scribe: ObservableObject {
    @Published var status = "Connecting…"
    @Published var live = false
    @Published var captions = Captions()

    enum Engine: String, CaseIterable {
        case elevenLabs = "ElevenLabs", soniox = "Soniox", parakeet = "Parakeet (Local)"
        var key: String? { ProcessInfo.processInfo.environment[self == .soniox ? "SONIOX_API_KEY" : "ELEVENLABS_API_KEY"] }
        func save() { UserDefaults.standard.set(rawValue, forKey: "transcriber") }
    }

    @Published var engine = Engine(rawValue: UserDefaults.standard.string(forKey: "transcriber") ?? "")
        ?? .soniox {
        didSet { if oldValue != engine { start() } }
    }
    @Published var defaultInput: AudioSource {
        didSet { UserDefaults.standard.set(defaultInput.rawValue, forKey: "defaultInput") }
    }
    @Published var source: AudioSource {
        didSet { if oldValue != source { start() } }
    }

    init() {
        let input = AudioSource(rawValue: UserDefaults.standard.string(forKey: "defaultInput") ?? "") ?? .system
        defaultInput = input
        source = CommandLine.arguments.contains("--microphone") ? .microphone : input
    }
    private var socket: URLSessionWebSocketTask?
    private var audio: AudioCapture?
    private var local: Local?
    private var session: Task<Void, Never>?
    private var pending = 0
    let profiles = Profiles()
    @Published var speakers: [String: Speaker] = [:]
    private let model = VoiceModel()
    private lazy var nextID = profiles.nextNumber
    private var pcm = Data()
    private var sent = 0
    private var streamID = UUID()
    @Published var correctionError: String?
    @Published var recording: Recording?
    @Published var recordingError: String?

    private func writeRecording(_ operation: () throws -> Void) {
        do { try operation() }
        catch {
            recording = nil
            recordingError = "Recording stopped: \(error.localizedDescription)"
        }
    }

    func toggleRecording() {
        recordingError = nil
        writeRecording {
            if let recording {
                self.recording = nil
                try recording.finish()
            } else if live { recording = try Recording(start: Double(sent) / 32000) }
        }
    }

    private func elevenLabsRequest(_ key: String) -> URLRequest {
        let url = "wss://api.elevenlabs.io/v1/speech-to-text/realtime?model_id=scribe_v3_live"
            + "&language_code=en&audio_format=pcm_16000&commit_strategy=turn_prediction&vad_silence_threshold_secs=0.6"
            + "&diarize=true"
        var req = URLRequest(url: URL(string: url)!, timeoutInterval: 12)
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        return req
    }

    func start() {
        if session != nil { stop() }
        engine.save()
        status = engine == .parakeet ? "Loading local models…" : "Connecting…"
        session = Task {
            guard !Task.isCancelled else { return }
            let input = AudioCapture()
            input.onError = { [weak self] message in self?.stop(message) }
            audio = input
            if engine == .parakeet {
                let local = Local()
                self.local = local
                do { try await local.run(input, in: self) }
                catch { if !Task.isCancelled { stop(error.localizedDescription) } }
                return
            }
            guard let key = engine.key, !key.isEmpty else { return stop("Missing \(engine.rawValue) key") }
            input.onAudio = { [weak self] data, _ in self?.send(data) }
            do { try await input.start(source) }
            catch { if !Task.isCancelled { stop(error.localizedDescription) }; return }
            guard !Task.isCancelled else { return input.stop() }
            var delay = 1
            while !Task.isCancelled {
                let req = engine == .soniox ? Soniox.request(key) : elevenLabsRequest(key)
                let ws = URLSession.shared.webSocketTask(with: req)
                socket = ws
                pending = 0
                ws.resume()
                do {
                    var soniox = Soniox()
                    if engine == .soniox {
                        try await ws.send(Soniox.setup)
                        guard socket === ws else { return }
                        live = true
                    }
                    while !Task.isCancelled {
                        let message = try await ws.receive()
                        guard socket === ws else { return }
                        let data: Data
                        switch message {
                        case .data(let bytes): data = bytes
                        case .string(let text): data = Data(text.utf8)
                        @unknown default: continue
                        }
                        if engine == .soniox {
                            try soniox.receive(data, in: self)
                            delay = 1
                            continue
                        }
                        let event = try JSONDecoder().decode(Event.self, from: data)
                        switch event.message_type {
                        case "session_started":
                            live = true
                            delay = 1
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
                        return stop("\(engine.rawValue) refused connection (\(code))")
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
        let message: URLSessionWebSocketTask.Message = engine == .soniox ? .data(pcm) :
            .string(#"{"message_type":"input_audio_chunk","sample_rate":16000,"audio_base_64":"\#(pcm.base64EncodedString())"}"#)
        ws.send(message) { error in
            DispatchQueue.main.async {
                guard self.socket === ws else { return }
                self.pending -= 1
                if error != nil { ws.cancel() }
            }
        }
    }

    private func disconnect() {
        if recording != nil { toggleRecording() }
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        local = nil
        live = false
        captions.finish()
        pcm = Data()
        sent = 0
        streamID = UUID()
        for speaker in speakers.values { speaker.collecting = Data() }
        speakers.removeAll()
    }

    func stop(_ message: String? = nil) {
        session?.cancel()
        session = nil
        audio?.stop()
        audio = nil
        disconnect()
        if let message { status = message }
    }

    struct Event: Decodable {
        struct Word: Decodable {
            var text: String
            let speaker_id: String?
            let start: Double?
            var end: Double?
        }
        let message_type: String
        let text, error, from_speaker_id, to_speaker_id: String?
        let words: [Word]?
        let segment_index: Int?
    }

    func turns(for words: [Event.Word], learn: Bool) -> [Turn?] {
        var result = [Turn?](repeating: nil, count: words.count)
        if !words.isEmpty { recording?.beginUpdate() }
        var first = 0
        while first < words.count {
            let key = words[first].speaker_id
            let end = words[first...].firstIndex { $0.speaker_id != key } ?? words.count
            if let key {
                let speaker = speakers[key] ?? Speaker(nextID)
                if speakers[key] == nil { speakers[key] = speaker; nextID += 1 }
                let turn = Turn(speaker: speaker, words: words[first..<end], stream: streamID,
                                provider: engine.rawValue, source: source.rawValue)
                for i in first..<end { result[i] = turn }
                if learn { collect(turn) }
            }
            recording?.append(words[first..<end], speaker: result[first]?.speaker)
            first = end
        }
        if learn { recording?.commit() }
        return result
    }

    func commit(_ words: [Event.Word]) {
        captions.preview(words.map(\.text), through: words.count, turns: turns(for: words, learn: true))
        captions.finish()
    }
    func handle(_ event: Event) {
        if let from = event.from_speaker_id, let to = event.to_speaker_id, let old = speakers.removeValue(forKey: from) {
            guard let target = speakers[to] else { speakers[to] = old; return }
            if old.identified && !target.identified && (target.alias.isEmpty || old.alias.isEmpty || old.alias == target.alias) {
                target.number = old.number
                target.identified = true
                target.provisional = old.provisional
                target.match = old.match
                if !target.alias.isEmpty { profiles.rename(target, target.alias) }
            }
            if target.alias.isEmpty && !old.alias.isEmpty { profiles.rename(target, old.alias) }
            if old.forgotten { target.forgotten = true }
            captions.replace(old, with: target)
            return
        }
        let words = (event.words ?? []).filter { !$0.text.allSatisfy(\.isWhitespace) }
        if event.message_type == "diarized_transcript" {
            guard let index = event.segment_index, let i = captions.recent.lastIndex(where: { $0.index == index }) else { return }
            captions.recent[i].turns = turns(for: words, learn: true)
        } else {
            captions.update(event.text ?? "", final: event.message_type == "committed_transcript",
                            index: event.segment_index, turns: turns(for: words, learn: false))
        }
    }

    func buffer(_ data: Data) {
        writeRecording { try recording?.audio.write(data) }
        pcm.append(data)
        sent += data.count
        if pcm.count > 32_000 * 60 { pcm.removeFirst(32_000 * 10) }
    }

    private func audioRange(_ turn: Turn) -> Range<Int>? {
        guard turn.stream == streamID, let a = turn.start, let b = turn.end,
              a >= 0, a < b, b <= Double(sent) / 32000 + 0.2 else { return nil }
        let base = pcm.endIndex - sent
        return (base + Int(a * 16000) * 2)..<(base + Int(b * 16000) * 2)
    }

    private func speech(_ turn: Turn, in range: Range<Int>) -> Data {
        if let local { return local.sample(turn).prefix(192000) }
        return pcm[range.clamped(to: pcm.indices)].prefix(192000)
    }
    private func collect(_ turn: Turn) {
        let speaker = turn.speaker
        guard !speaker.analyzing, speaker.needsMatch, let range = audioRange(turn) else { return }
        let sample = speech(turn, in: range)
        guard sample.count >= 6400 else { return }
        speaker.collecting.append(sample)
        analyze(speaker)
    }

    func edit(_ turn: Turn, renameIdentity: Bool = false) -> SpeakerEdit {
        let speaker = turn.speaker
        var edit = SpeakerEdit(turn: turn, name: speaker.alias, number: speaker.number,
                               match: speaker.match, renameIdentity: renameIdentity)
        guard !renameIdentity, let range = audioRange(turn), pcm.indices.contains(range.lowerBound) else { return edit }
        edit.sample = speech(turn, in: range)
        guard SpeakerEdit.saveCorrections else { return edit }
        let lo = max(pcm.startIndex, range.lowerBound - 16000)
        let hi = min(pcm.endIndex, range.upperBound + 16000)
        edit.audio = pcm.subdata(in: lo..<hi)
        edit.clipStart = Double(sent - (pcm.endIndex - lo)) / 32000
        return edit
    }

    func apply(_ edit: SpeakerEdit, _ name: String) {
        guard name != edit.name else { return }
        let old = edit.turn.speaker
        if edit.renameIdentity {
            profiles.rename(old, name, wholeGroup: true)
            for peer in speakers.values where peer.alias == edit.name { peer.alias = name }
            return
        }
        if SpeakerEdit.saveCorrections {
            do { try edit.save(as: name, in: profiles.examples); correctionError = nil }
            catch { correctionError = "Could not save correction: \(error.localizedDescription)" }
        }
        var speaker = old
        if !old.alias.isEmpty {
            speaker = Speaker(nextID)
            nextID += 1
            // An unfinished turn will be collected once the provider confirms it.
            let pending = captions.current.turns.contains { $0?.speaker === old && $0?.start == edit.turn.start }
            if !pending { speaker.collecting = edit.sample }
            if let key = speakers.first(where: { $0.value === old })?.key { speakers[key] = speaker }
            captions.replace(old, with: speaker, from: edit.turn.start)
        }
        profiles.rename(speaker, name)
        analyze(speaker)
    }

    private func analyze(_ speaker: Speaker) {
        guard speaker.needsMatch, !speaker.analyzing, speaker.collecting.count >= 160000 else { return }
        let audio = speaker.collecting.prefix(160000)
        speaker.collecting = Data()
        speaker.analyzing = true
        Task {
            defer { speaker.analyzing = false }
            do {
                let sample = try await model.profile(audio)
                guard speaker.needsMatch, speakers.values.contains(where: { $0 === speaker }) else { return }
                speaker.problem = nil
                let reserved = local == nil ? [] : speakers.values.map(\.alias)
                profiles.identify(speaker, sample: sample, reserved: reserved)
            } catch { speaker.problem = error.localizedDescription }
        }
    }
}
