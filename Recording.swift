import AVFoundation

final class AudioWriter {
    private var file: ExtAudioFileRef?
    private(set) var frames = 0

    private func check(_ status: OSStatus) throws {
        if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    init(_ url: URL) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        // Apple's mono AAC encoder accepts 64 kbps at 24 kHz, but not at the 16 kHz capture rate.
        let compressed = url.pathExtension == "m4a"
        let output = compressed ? AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 24000, AVNumberOfChannelsKey: 1])! : format
        try check(ExtAudioFileCreateWithURL(url as CFURL, compressed ? kAudioFileM4AType : kAudioFileWAVEType,
                                           output.streamDescription, nil, 0, &file))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        guard compressed, let file else { return }
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                         UInt32(MemoryLayout<AudioStreamBasicDescription>.size), format.streamDescription))
        var converter: AudioConverterRef?
        var size = UInt32(MemoryLayout.size(ofValue: converter))
        try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &size, &converter))
        guard let converter else { throw CocoaError(.fileWriteUnknown) }
        var rate: UInt32 = 64000
        try check(AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, 4, &rate))
        var config: UnsafeRawPointer?
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ConverterConfig, size, &config))
    }

    func write(_ data: Data) throws {
        guard let file else { throw CocoaError(.fileWriteUnknown) }
        let count = UInt32(data.count / 2)
        try data.withUnsafeBytes { bytes in
            let buffer = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count),
                                     mData: UnsafeMutableRawPointer(mutating: bytes.baseAddress))
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
            try check(ExtAudioFileWrite(file, count, &list))
        }
        frames += Int(count)
    }

    func close() throws {
        guard let file else { return }
        self.file = nil
        try check(ExtAudioFileDispose(file))
    }

    deinit { try? close() }
}

final class Recording {
    let audio: AudioWriter
    private let start: Double
    private let base: URL
    private let text: FileHandle
    private var cues: [(start: Int, end: Int, speaker: Speaker?, line: String)] = []
    private var confirmed = 0

    func beginUpdate() { cues.removeSubrange(confirmed...) }
    func commit() { confirmed = cues.count }

    private static func available(_ path: URL) -> URL {
        var candidate = path, n = 1
        while ["m4a", "srt"].contains(where: { FileManager.default.fileExists(atPath: candidate.appendingPathExtension($0).path) }) {
            n += 1
            candidate = URL(filePath: path.path + "-\(n)")
        }
        return candidate
    }

    init(start: Double, directory: URL = .musicDirectory.appending(path: "recordings")) throws {
        self.start = start
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        base = Self.available(directory.appending(path: stamp.string(from: Date())))
        audio = try AudioWriter(base.appendingPathExtension("m4a"))
        let fd = open(base.appendingPathExtension("srt").path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        text = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func append(_ words: ArraySlice<Scribe.Event.Word>, speaker: Speaker?) {
        func ms(_ time: Double) -> Int { Int(((time - start) * 1000).rounded()) }
        var rest = words.drop { ($0.start ?? -1) < start }
        while let time = rest.first?.start {
            let part = rest.prefix(12).prefix { ($0.start ?? time) < time + 6 }
            let end = part.last?.end ?? (part.last?.start ?? time) + 0.3
            cues.append((ms(time), ms(end), speaker, part.map(\.text).joined(separator: " ")))
            rest = rest.dropFirst(part.count)
        }
    }

    private func timestamp(_ ms: Int) -> String {
        String(format: "%02d:%02d:%02d,%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }

    func finish() throws {
        try audio.close()
        let duration = audio.frames / 16
        let sorted = cues.filter { $0.start < duration }.sorted { $0.start < $1.start }
        for (i, cue) in sorted.enumerated() {
            let end = min(duration, max(cue.start + 1, cue.end))
            let line = "\(cue.speaker?.label ?? "?"): \(cue.line)"
            let block = "\(i + 1)\n\(timestamp(cue.start)) --> \(timestamp(end))\n\(line)\n\n"
            try text.write(contentsOf: Data(block.utf8))
        }
        try text.close()
        let seconds = audio.frames / 16000
        let target = Self.available(URL(filePath: base.path + "_\(seconds / 60)m\(seconds % 60)s"))
        let fm = FileManager.default
        let source = base.appendingPathExtension("m4a"), dest = target.appendingPathExtension("m4a")
        try fm.moveItem(at: source, to: dest)
        do { try fm.moveItem(at: base.appendingPathExtension("srt"), to: target.appendingPathExtension("srt")) }
        catch { try fm.moveItem(at: dest, to: source); throw error }
    }
}
