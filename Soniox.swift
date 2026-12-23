import Foundation

struct Soniox {
    static func request(_ key: String) -> URLRequest {
        var req = URLRequest(url: URL(string: "wss://stt-rt.soniox.com/transcribe-websocket")!, timeoutInterval: 12)
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        return req
    }

    static let setup = URLSessionWebSocketTask.Message.string("""
        {"model":"stt-rt-v6","audio_format":"pcm_s16le","num_channels":1,"sample_rate":16000,
         "language_hints":["en"],"enable_speaker_diarization":true,"enable_endpoint_detection":false}
        """)

    private struct Token: Decodable {
        let text: String, speaker: String?, is_final: Bool
        let start_ms, end_ms: Double?
    }

    private struct Reply: Decodable {
        let tokens: [Token]?
        let final_audio_proc_ms: Double?
        let error_code: Int?
        let finished: Bool?
    }

    private var words: [Scribe.Event.Word] = []
    private var boundary = true

    @MainActor mutating func receive(_ data: Data, in scribe: Scribe) throws {
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        if let code = reply.error_code { return scribe.stop("Soniox error \(code)") }
        let tokens = reply.tokens ?? []
        let fixed = tokens.prefix(while: \.is_final)
        var cut = append(fixed)
        if reply.finished == true || (fixed.count == tokens.count &&
            (reply.final_audio_proc_ms ?? 0) / 1000 >= (words.last?.end ?? .infinity) + 0.6) {
            cut = words.count
            boundary = true
        }

        if cut > 0 {
            scribe.commit(Array(words.prefix(cut)))
            words.removeFirst(cut)
        }

        // Only the last confirmed word can still be a fragment, e.g. "Py" in "PyTorch".
        let complete = boundary ? words.count : words.count - 1
        var preview = self
        _ = preview.append(tokens.dropFirst(fixed.count))
        scribe.captions.preview(preview.words.map(\.text), through: complete, turns: scribe.turns(for: words, learn: false))
        if reply.finished == true { throw URLError(.networkConnectionLost) }
    }

    private mutating func append(_ tokens: ArraySlice<Token>) -> Int {
        var cut = 0
        for token in tokens {
            if token.text == "<end>" || token.text == "<fin>" {
                cut = words.count
                boundary = true
                continue
            }
            for c in token.text {
                if c.isWhitespace { boundary = true; continue }
                if boundary {
                    if let last = words.last, last.speaker_id != token.speaker || words.count - cut >= 15 ||
                        last.text.last.map({ ".?!".contains($0) }) == true {
                        cut = words.count
                    }
                    words.append(.init(text: "", speaker_id: token.speaker, start: token.start_ms.map { $0 / 1000 }, end: nil))
                    boundary = false
                }
                words[words.count - 1].text.append(c)
                if let end = token.end_ms { words[words.count - 1].end = end / 1000 }
            }
        }
        return cut
    }
}
