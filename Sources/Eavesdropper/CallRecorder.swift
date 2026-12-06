import AVFoundation
import CoreAudio
import EavesdropperCore

enum RecorderError: Error, CustomStringConvertible {
    case coreAudio(String, OSStatus)
    var description: String {
        switch self { case let .coreAudio(step, status): "\(step) failed (OSStatus \(status))" }
    }
}

private func check(_ status: OSStatus, _ step: String) throws {
    guard status == noErr else { throw RecorderError.coreAudio(step, status) }
}

/// An uncompressed CAF file matching `format`. Unlike .m4a, CAF stays readable if the app is killed
/// mid-recording (a measured hard kill kept 2.8 of 3 s), so a crash or update never loses a call.
/// It's compressed to .m4a after transcription (compressRecording).
private func crashSafeFile(_ url: URL, _ format: AVAudioFormat) throws -> AVAudioFile {
    try AVAudioFile(
        forWriting: url,
        settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                   AVNumberOfChannelsKey: min(format.channelCount, 2),
                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false],
        commonFormat: format.commonFormat,
        interleaved: format.isInterleaved
    )
}

/// The first channel of `buffer` as a one-channel buffer (`buffer` itself when it already is one), so a mic
/// that shows up with several channels (a mic array, voice processing) still fits a mono file.
func firstChannel(_ buffer: AVAudioPCMBuffer, as mono: AVAudioFormat) -> AVAudioPCMBuffer? {
    if buffer.format.channelCount == 1, buffer.format.commonFormat == .pcmFormatFloat32, !buffer.format.isInterleaved { return buffer }
    guard let source = buffer.floatChannelData?[0], !buffer.format.isInterleaved,
          let copy = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
          let target = copy.floatChannelData?[0] else { return nil }
    target.update(from: source, count: Int(buffer.frameLength))
    copy.frameLength = buffer.frameLength
    return copy
}

/// An audio file kept on the wall clock: each buffer's host time says where it belongs, and frames the
/// device skipped are written as silence (silenceToInsert). Used from one audio thread at a time.
final class TimelineFile {
    private let file: AVAudioFile
    private let origin: UInt64
    private var written: Int64 = 0
    private(set) var silence: Int64 = 0

    init(_ file: AVAudioFile, origin: UInt64) {
        self.file = file
        self.origin = origin
    }

    var sampleRate: Double { file.processingFormat.sampleRate }

    func write(_ buffer: AVAudioPCMBuffer, hostTime: UInt64?) throws {
        if let hostTime, hostTime > origin {
            let elapsed = Double(AudioConvertHostTimeToNanos(hostTime - origin)) / 1e9
            let gap = silenceToInsert(written: written, elapsed: elapsed, sampleRate: sampleRate)
            if gap > 0 { try writeSilence(gap) }
        }
        try file.write(from: buffer)
        written += Int64(buffer.frameLength)
    }

    private func writeSilence(_ frames: Int64) throws {
        let chunk = AVAudioFrameCount(sampleRate) // one second at a time
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return }
        var left = frames
        while left > 0 {
            buffer.frameLength = AVAudioFrameCount(min(Int64(chunk), left))
            for channel in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                if let data = channel.mData { memset(data, 0, Int(channel.mDataByteSize)) }
            }
            try file.write(from: buffer)
            left -= Int64(buffer.frameLength)
        }
        written += frames
        silence += frames
    }
}

/// Records one call into a folder: `mic.caf` (your microphone) and `call.caf`
/// (the meeting app's sound, or everything the Mac plays for a manual recording), and with video on,
/// `screen.mov` (the call's windows, or the whole screen). All start at the same host time and stay
/// on the wall clock, so the sides and the picture line up.
final class CallRecorder {
    let folder: URL
    private let engine = AVAudioEngine()
    private let origin = AudioGetCurrentHostTime()
    private var screen: Task<ScreenRecorder?, Never>?
    /// Finishes when the video is written, after `stop()`; nil without video.
    private(set) var videoWritten: Task<Void, Never>?
    private var micFile: TimelineFile?
    private var callFile: TimelineFile?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "eavesdropper.call-audio")

    /// `video`: the apps whose windows to film (`capturedApps`; empty films the whole screen), or nil for no video.
    init(call: Call, folder: URL, video: [String]? = nil) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let video {
            let file = folder.appendingPathComponent("screen.mov")
            screen = Task.detached { [origin] in
                do {
                    return try await ScreenRecorder.start(apps: video, file: file, origin: origin)
                } catch {
                    log("video not recorded: \(error)")
                    return nil
                }
            }
        }
        do {
            try startCallAudio(call)
        } catch {
            log("call audio not recorded: \(error)")
        }
        do {
            try startMic(voiceProcessing: call.app == .whatsapp)
        } catch {
            log("mic not recorded: \(error)")
        }
    }

    /// Your mic, one channel. During a WhatsApp call macOS puts the built-in mic into its raw multi-mic mode
    /// (3 channels, nearly silent to other apps); Apple voice processing (`voiceProcessing`) gets your voice back,
    /// echo-cancelled, with other apps' sound ducked as little as macOS allows.
    private func startMic(voiceProcessing: Bool) throws {
        let input = engine.inputNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = input.outputFormat(forBus: 0)
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else {
            throw RecorderError.coreAudio("mic format", -1)
        }
        let file = TimelineFile(try crashSafeFile(folder.appendingPathComponent("mic.caf"), mono), origin: origin)
        micFile = file
        log("mic: \(format.channelCount) ch at \(Int(format.sampleRate)) Hz\(voiceProcessing ? ", voice processing" : ""); recording channel 1")
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, when in
            guard let first = firstChannel(buffer, as: mono) else { return }
            do { try file.write(first, hostTime: when.isHostTimeValid ? when.hostTime : nil) } catch { log("mic write: \(error)") }
        }
        try engine.start()
    }

    /// A call app's own sound, or for a manual recording everything the Mac plays (minus Eavesdropper).
    private func startCallAudio(_ call: Call) throws {
        let description: CATapDescription
        if call.app == .manual {
            let ownProcess = audioProcesses().filter { $0.pid == getpid() }.map(\.objectID)
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: ownProcess)
        } else {
            description = CATapDescription(stereoMixdownOfProcesses: call.processObjectIDs)
        }
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        try check(AudioHardwareCreateProcessTap(description, &tapID), "create process tap")

        var asbd = audioProperty(tapID, kAudioTapPropertyFormat, default: AudioStreamBasicDescription())
        guard let format = AVAudioFormat(streamDescription: &asbd) else { throw RecorderError.coreAudio("tap format", -1) }

        let outputDevice = audioProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, default: AudioObjectID(kAudioObjectUnknown))
        guard let outputUID = audioStringProperty(outputDevice, kAudioDevicePropertyDeviceUID) else { throw RecorderError.coreAudio("output device UID", -1) }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Eavesdropper Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "create aggregate device")

        let file = TimelineFile(try crashSafeFile(folder.appendingPathComponent("call.caf"), format), origin: origin)
        callFile = file
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue) { _, input, inputTime, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
            let time = inputTime.pointee
            let hostTime = time.mFlags.contains(.hostTimeValid) ? time.mHostTime : nil
            do { try file.write(buffer, hostTime: hostTime) } catch { log("call write: \(error)") }
        }, "create IO proc")
        try check(AudioDeviceStart(aggregateID, ioProcID), "start aggregate device")
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        queue.sync {} // drain pending writes before closing the file
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        for (name, file) in [("mic", micFile), ("call", callFile)] {
            if let file, file.silence > 0 { log("\(name): filled \(String(format: "%.1f", Double(file.silence) / file.sampleRate)) s the device skipped") }
        }
        micFile = nil // AVAudioFile finalizes on release
        callFile = nil
        if let screen {
            videoWritten = Task.detached { await screen.value?.stop() }
            self.screen = nil
        }
    }

    /// Blocks until the video is written or `timeout` passes, for quitting mid-call
    /// (the fragmented movie keeps all but its last seconds if it isn't).
    func waitForVideo(timeout: Double) {
        guard let videoWritten else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await videoWritten.value
            done.signal()
        }
        _ = done.wait(timeout: .now() + timeout)
    }
}
