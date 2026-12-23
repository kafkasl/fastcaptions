import AVFoundation

struct Turn {
    var speaker: Speaker
    let words: ArraySlice<Scribe.Event.Word>
    let stream: UUID
    let provider, source: String
    var start: Double? { words.first?.start }
    var end: Double? { words.last?.end }
}

struct VoiceMatch: Encodable {
    let embedding: [Float]
    let scores: [Int: Float]
}

struct SpeakerEdit: Identifiable {
    static let saveCorrections = UserDefaults.standard.bool(forKey: "saveCorrections")
    let id = UUID()
    let turn: Turn
    let name: String
    let number: Int
    let match: VoiceMatch?
    let renameIdentity: Bool
    var sample = Data()
    var audio: Data?
    var clipStart: Double?

    private struct Entry: Encodable {
        let timestamp: Date
        let stream: UUID
        let provider, source: String
        let speakerID: String?
        let number: Int
        let original, corrected: String
        let start, end, clipStart: Double?
        let clip: String?
        let match: VoiceMatch?
    }

    func save(as corrected: String, in dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let clip = audio.map { _ in dir.appending(path: "\(id).wav") }
        let entry = Entry(timestamp: Date(), stream: turn.stream, provider: turn.provider, source: turn.source,
                          speakerID: turn.words.first?.speaker_id, number: number,
                          original: name.isEmpty ? String(number) : name, corrected: corrected,
                          start: turn.start, end: turn.end, clipStart: clipStart, clip: clip?.lastPathComponent, match: match)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let line = try encoder.encode(entry) + Data([10])
        let fd = open(dir.appending(path: "corrections.jsonl").path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let log = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            if let clip, let audio { try AudioWriter(clip).write(audio) }
            try log.write(contentsOf: line)
        } catch {
            if let clip { try? fm.removeItem(at: clip) }
            throw error
        }
    }
}
