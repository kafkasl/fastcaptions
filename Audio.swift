import ScreenCaptureKit
import Foundation

final class SystemAudio: NSObject, SCStreamOutput, SCStreamDelegate {
    var stream: SCStream?
    var onAudio: (Data) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    private var pcm = Data()

    @MainActor func start() async throws {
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

    func stop() {
        stream?.stopCapture(completionHandler: nil)
        stream = nil
    }

    func stream(_ source: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { if source === self.stream { self.onError(error.localizedDescription) } }
    }

    func stream(_ source: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard source === stream, sample.isValid, sample.numSamples > 0 else { return }
        guard let format = sample.formatDescription?.audioStreamBasicDescription,
              format.mSampleRate == 16000, format.mChannelsPerFrame == 1,
              format.mBitsPerChannel == 32, format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        else { return onError("Unexpected system audio format") }
        do {
            try sample.withAudioBufferList { buffers, _ in
                let samples = UnsafeBufferPointer<Float>(buffers[0])
                let chunk = samples.map { Int16(clamping: Int($0 * 32767)) }
                chunk.withUnsafeBytes { pcm.append(contentsOf: $0) }
            }
            if pcm.count >= 3200 {
                onAudio(pcm)
                pcm.removeAll(keepingCapacity: true)
            }
        } catch { onError(error.localizedDescription) }
    }
}
