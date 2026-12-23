import ScreenCaptureKit
import AVFoundation

enum AudioSource: String, CaseIterable {
    case system = "System audio", microphone = "Microphone", both = "Both"
}

final class AudioCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    var onAudio: (Data, [[Float]]) -> Void = { _, _ in }
    var onError: (String) -> Void = { _ in }
    private var samples = [[Float]]()
    private var firstFrame: Int64 = 0

    static func pcm(_ samples: [Float]) -> Data {
        samples.map { Int16(max(-1, min(1, $0)) * 32767) }.withUnsafeBytes { Data($0) }
    }

    @MainActor func start(_ source: AudioSource) async throws {
        samples = source == .both ? [[], []] : [[]]
        if source != .microphone { try await startSystem() }
        try Task.checkCancellation()
        if source != .system { try startMic() }
    }

    @MainActor private func startSystem() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard let display = content.displays.first else { throw CocoaError(.featureUnsupported) }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = 2
        config.height = 2
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.channelCount = 1
        config.sampleRate = 16000
        let source = SCStream(filter: filter, configuration: config, delegate: self)
        try source.addStreamOutput(self, type: .audio, sampleHandlerQueue: .main)
        stream = source
        try await source.startCapture()
    }

    private var mic: AVCaptureSession?
    private static let micQueue = DispatchQueue(label: "FastCaptions.microphone")

    private func startMic() throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return onError("Allow microphone access for Imp") }
        guard let device = AVCaptureDevice.default(for: .audio) else { return onError("No microphone") }
        let session = AVCaptureSession(), output = AVCaptureAudioDataOutput()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { return onError("Microphone unavailable") }
        session.addInput(input)
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        output.setSampleBufferDelegate(self, queue: .main)
        guard session.canAddOutput(output) else { return onError("Microphone unavailable") }
        session.addOutput(output)
        mic = session
        NotificationCenter.default.addObserver(self, selector: #selector(micFailed), name: AVCaptureSession.runtimeErrorNotification, object: session)
        Self.micQueue.async { session.startRunning() }
    }

    @objc private func micFailed(_ note: Notification) {
        let message = (note.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription ?? "Microphone unavailable"
        DispatchQueue.main.async { if self.mic != nil { self.onError(message) } }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let clock = mic?.synchronizationClock else { return }
        receive(sample, channel: 1, clock: clock)
    }

    func stop() {
        if let session = mic { Self.micQueue.async { session.stopRunning() } }
        mic = nil
        stream?.stopCapture(completionHandler: nil)
        stream = nil
    }

    func stream(_ source: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { if source === self.stream { self.onError(error.localizedDescription) } }
    }

    func stream(_ source: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard source === stream else { return }
        receive(sample)
    }

    private func receive(_ sample: CMSampleBuffer, channel: Int = 0, clock: CMClock = .hostTimeClock) {
        guard sample.isValid, sample.numSamples > 0 else { return }
        guard let format = sample.formatDescription?.audioStreamBasicDescription,
              format.mSampleRate == 16000, format.mChannelsPerFrame == 1,
              format.mBitsPerChannel == 32, format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        else { return onError("Unexpected audio format") }
        let mixing = samples.count == 2
        do {
            try sample.withAudioBufferList { buffers, _ in
                let input = UnsafeBufferPointer<Float>(buffers[0])
                guard mixing else { samples[0].append(contentsOf: input); return }
                let time = clock.convertTime(sample.presentationTimeStamp, to: CMClock.hostTimeClock)
                guard time.isNumeric else { return }
                let frame = time.convertScale(16000, method: .default).value
                if firstFrame == 0 || frame > firstFrame + 16000 {
                    firstFrame = frame
                    samples = [[], []]
                }
                let offset = Int(frame - firstFrame)
                let extra = offset + input.count - samples[0].count
                if extra > 0 {
                    for i in samples.indices { samples[i].append(contentsOf: repeatElement(0, count: extra)) }
                }
                for i in input.indices where offset + i >= 0 { samples[channel][offset + i] += input[i] }
            }
            // Hold one 100 ms block for the other input. Either source can advance the clock.
            while samples[0].count >= (mixing ? 3200 : 1600) {
                let tracks = samples.map { Array($0.prefix(1600)) }
                let mix = mixing ? zip(tracks[0], tracks[1]).map(+) : tracks[0]
                onAudio(Self.pcm(mix), tracks)
                for i in samples.indices { samples[i].removeFirst(1600) }
                firstFrame += 1600
            }
        } catch { onError(error.localizedDescription) }
    }
}
