import Foundation
import Combine

@MainActor final class Scribe: ObservableObject {
    @Published var status = "Connecting…"
    @Published var running = false
    @Published var live = false
    @Published var captions = Captions()
    @Published var source: AudioSource = CommandLine.arguments.contains("--microphone") ? .microphone : .system {
        didSet { if oldValue != source && running { stop(); start() } }
    }
    private var socket: URLSessionWebSocketTask?
    private var audio: AudioCapture?
    private var session: Task<Void, Never>?
    private var pending = 0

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
                        case "partial_transcript", "committed_transcript":
                            let final = event.message_type == "committed_transcript"
                            captions.update(event.text ?? "", final: final)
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

    private struct Event: Decodable {
        let message_type: String
        let text, error: String?
    }
}
