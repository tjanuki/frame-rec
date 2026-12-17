import AppKit
import AVFoundation
import ScreenCaptureKit

enum RecorderError: LocalizedError {
    case noScreen
    case displayNotFound

    var errorDescription: String? {
        switch self {
        case .noScreen: return "The selected area is not on a connected display."
        case .displayNotFound: return "Could not find the display to record."
        }
    }
}

/// Records one rectangle of one display to a .mov file using ScreenCaptureKit's SCRecordingOutput.
final class Recorder: NSObject, SCStreamDelegate, SCStreamOutput, SCRecordingOutputDelegate {
    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var outputURL: URL?
    private var finished = false
    private let sampleQueue = DispatchQueue(label: "local.moviecapture.samples")

    /// Called on the main queue when a recording ends (URL of the movie, or an error).
    var onFinish: ((URL?, Error?) -> Void)?

    var isRecording: Bool { stream != nil }

    /// `rect` is in global Cocoa coordinates (origin bottom-left of the main display).
    func start(rect: CGRect, showsCursor: Bool, url: URL) async throws {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) && $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }),
              let displayID = screen.displayID else { throw RecorderError.noScreen }
        let area = rect.intersection(screen.frame)

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw RecorderError.displayNotFound
        }
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])

        // sourceRect is in display-local points with a top-left origin.
        let local = CGRect(x: area.minX - screen.frame.minX,
                           y: screen.frame.maxY - area.maxY,
                           width: area.width, height: area.height)
        let scale = screen.backingScaleFactor
        let width = Self.even(area.width * scale)
        let height = Self.even(area.height * scale)

        let config = SCStreamConfiguration()
        config.sourceRect = local
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = showsCursor
        config.queueDepth = 6
        config.capturesAudio = false

        let recordingConfig = SCRecordingOutputConfiguration()
        recordingConfig.outputURL = url
        recordingConfig.outputFileType = .mov
        // H.264 tops out around 4K; use HEVC for very large areas.
        let wantsHEVC = width > 4096 || height > 2304
        let codec: AVVideoCodecType = wantsHEVC ? .hevc : .h264
        if recordingConfig.availableVideoCodecTypes.contains(codec) {
            recordingConfig.videoCodecType = codec
        }

        let recordingOutput = SCRecordingOutput(configuration: recordingConfig, delegate: self)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try stream.addRecordingOutput(recordingOutput)

        finished = false
        self.stream = stream
        self.recordingOutput = recordingOutput
        self.outputURL = url
        do {
            try await stream.startCapture()
        } catch {
            self.stream = nil
            self.recordingOutput = nil
            self.outputURL = nil
            throw error
        }
    }

    func stop() {
        guard let stream else { return }
        Task {
            do {
                try await stream.stopCapture()
            } catch {
                await MainActor.run { self.complete(error: error) }
                return
            }
            // recordingOutputDidFinishRecording normally fires; this is a safety net.
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            await MainActor.run { self.complete(error: nil) }
        }
    }

    private func complete(error: Error?) {
        guard !finished, stream != nil else { return }
        finished = true
        let url = outputURL
        stream = nil
        recordingOutput = nil
        outputURL = nil
        let fileExists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        onFinish?(fileExists ? url : nil, error)
    }

    private static func even(_ value: CGFloat) -> Int {
        let v = Int(value.rounded())
        return max(2, v - v % 2)
    }

    // MARK: SCStreamOutput (frames go to SCRecordingOutput; nothing to do here)

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {}

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // e.g. stopped from the system's screen-recording indicator.
        DispatchQueue.main.async { self.complete(error: nil) }
    }

    // MARK: SCRecordingOutputDelegate

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        DispatchQueue.main.async { self.complete(error: error) }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        DispatchQueue.main.async { self.complete(error: nil) }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
