import AVFoundation
import CoreMedia
import EavesdropperCore
import ScreenCaptureKit

enum ScreenRecorderError: Error, CustomStringConvertible {
    case noDisplay, writer(String)
    var description: String {
        switch self {
        case .noDisplay: "no display to film"
        case let .writer(why): "video writer: \(why)"
        }
    }
}

/// Films a call's windows (or the whole screen, for Start Listening) into `screen.mov` with ScreenCaptureKit.
/// Video only: the sound is in mic.caf / call.caf, and `finishVideo` puts the three together after the call.
/// The movie is written in 10 s fragments, so a crash or forced quit keeps all but the last few seconds.
/// Its timeline starts at the audio files' origin, so picture and sound line up when merged.
/// Unchecked Sendable: after `start`, the writer is touched only on `queue`.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let file: URL
    private var stream: SCStream!
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let queue = DispatchQueue(label: "eavesdropper.screen")
    private var frames = 0
    private var lastTime = CMTime.zero
    private var finished = false

    static let framesPerSecond: Int32 = 15

    /// `apps`: bundle-ID prefixes whose windows are filmed (`capturedApps`); empty films the whole screen
    /// except Eavesdropper's own windows. `origin`: the host time the audio files start at.
    static func start(apps: [String], file: URL, origin: UInt64) async throws -> ScreenRecorder {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let filmed = content.applications.filter { app in apps.contains { app.bundleIdentifier.hasPrefix($0) } }
        let windows = content.windows.filter { window in
            window.isOnScreen && filmed.contains { $0.processID == window.owningApplication?.processID }
        }
        let area = { (display: SCDisplay) in
            windows.reduce(0.0) { sum, w in
                let overlap = w.frame.intersection(display.frame)
                return overlap.isNull ? sum : sum + overlap.width * overlap.height
            }
        }
        let main = content.displays.first { $0.displayID == CGMainDisplayID() } ?? content.displays.first
        guard let fallback = main else { throw ScreenRecorderError.noDisplay }
        let display = content.displays.max { area($0) < area($1) }.flatMap { area($0) > 0 ? $0 : nil } ?? fallback

        let filter: SCContentFilter
        if apps.isEmpty {
            let own = content.applications.filter { $0.processID == getpid() }
            filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: display, including: filmed, exceptingWindows: [])
        }

        let scale = Double(filter.pointPixelScale)
        let (width, height) = videoSize(width: Double(display.width) * scale, height: Double(display.height) * scale)
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.showsCursor = true
        config.capturesAudio = false
        config.queueDepth = 6

        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(Double(width * height) * Double(framesPerSecond) * 0.05),
                AVVideoExpectedSourceFrameRateKey: framesPerSecond,
            ] as [String: Any],
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw ScreenRecorderError.writer("cannot add video input") }
        writer.add(input)
        guard writer.startWriting() else { throw ScreenRecorderError.writer("\(writer.error.map { "\($0)" } ?? "cannot start")") }
        writer.startSession(atSourceTime: CMClockMakeHostTimeFromSystemUnits(origin))

        let recorder = ScreenRecorder(file: file, filter: filter, config: config, writer: writer, input: input)
        try recorder.stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: recorder.queue)
        try await recorder.stream.startCapture()
        log("filming \(apps.isEmpty ? "the screen" : apps.joined(separator: ", ")) on display \(display.displayID) at \(width)×\(height)")
        return recorder
    }

    private init(file: URL, filter: SCContentFilter, config: SCStreamConfiguration, writer: AVAssetWriter, input: AVAssetWriterInput) {
        self.file = file
        self.writer = writer
        self.input = input
        super.init()
        stream = SCStream(filter: filter, configuration: config, delegate: self)
    }

    func stream(_: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !finished, buffer.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              writer.status == .writing, input.isReadyForMoreMediaData else { return }
        let time = buffer.presentationTimeStamp
        guard time > lastTime else { return }
        if input.append(buffer) {
            frames += 1
            lastTime = time
        } else if let error = writer.error {
            log("video write: \(error)")
        }
    }

    func stream(_: SCStream, didStopWithError error: Error) {
        log("filming stopped: \(error)")
    }

    /// Stops filming and closes the movie. A recording that never got a frame is deleted.
    func stop() async {
        do { try await stream.stopCapture() } catch { log("stop filming: \(error)") }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { self.close { done.resume() } }
        }
    }

    private func close(_ done: @escaping () -> Void) {
        guard !finished else { return done() }
        finished = true
        guard frames > 0, writer.status == .writing else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: file)
            log("no video frames recorded")
            return done()
        }
        input.markAsFinished()
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        writer.endSession(atSourceTime: max(now, lastTime))
        let count = frames
        writer.finishWriting { [writer] in
            log(writer.status == .completed ? "video saved: \(count) frames" : "video not finalized: \(writer.error.map { "\($0)" } ?? "unknown")")
            done()
        }
    }
}
