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

func firstChannel(_ buffer: AVAudioPCMBuffer, as mono: AVAudioFormat) -> AVAudioPCMBuffer? {
    if buffer.format.channelCount == 1, buffer.format.commonFormat == .pcmFormatFloat32, !buffer.format.isInterleaved { return buffer }
    guard let source = buffer.floatChannelData?[0], !buffer.format.isInterleaved,
          let copy = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
          let target = copy.floatChannelData?[0] else { return nil }
    target.update(from: source, count: Int(buffer.frameLength))
    copy.frameLength = buffer.frameLength
    return copy
}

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
        let chunk = AVAudioFrameCount(sampleRate)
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

final class MicRecorder {
    private let engine = AVAudioEngine()
    private var file: TimelineFile?

    init(folder: URL, origin: UInt64, voiceProcessing: Bool) throws {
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
        self.file = file
        log("mic: \(format.channelCount) ch at \(Int(format.sampleRate)) Hz\(voiceProcessing ? ", voice processing" : ""); recording channel 1")
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, when in
            guard let first = firstChannel(buffer, as: mono) else { return }
            do { try file.write(first, hostTime: when.isHostTimeValid ? when.hostTime : nil) } catch { log("mic write: \(error)") }
        }
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let file, file.silence > 0 { log("mic: filled \(String(format: "%.1f", Double(file.silence) / file.sampleRate)) s the device skipped") }
        file = nil
    }
}

final class MicHelper {
    private let process = Process()

    init(folder: URL, origin: UInt64) throws {
        guard let binary = Bundle.main.executableURL else { throw RecorderError.coreAudio("mic helper path", -1) }
        process.executableURL = binary
        process.arguments = ["--mic-helper", folder.path, String(origin)]
        process.environment = ProcessInfo.processInfo.environment.merging(["EAVESDROPPER_OWN_PERMISSIONS": "1"]) { $1 }
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let ready = DispatchSemaphore(value: 0)
        let reader = output.fileHandleForReading
        Thread.detachNewThread {
            var seen = ""
            while !seen.contains("\n") {
                let data = reader.availableData
                if data.isEmpty { break }
                seen += String(decoding: data, as: UTF8.self)
            }
            ready.signal()
        }
        if ready.wait(timeout: .now() + 5) == .timedOut { log("mic helper: not ready after 5 s, going on") }
    }

    func stop() {
        guard process.isRunning else {
            log("mic helper: had exited (status \(process.terminationStatus))")
            return
        }
        process.terminate()
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}

final class CallRecorder {
    let folder: URL
    private let origin = AudioGetCurrentHostTime()
    private var screen: Task<ScreenRecorder?, Never>?
    private(set) var videoWritten: Task<Void, Never>?
    private var mic: MicRecorder?
    private var micHelper: MicHelper?
    private var callFile: TimelineFile?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "eavesdropper.call-audio")

    init(call: Call, folder: URL, video: [String]? = nil, audio: Bool = true, voiceProcessing: Bool? = nil) throws {
        let voiceProcessing = voiceProcessing ?? (call.app == .whatsapp)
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
        guard audio else { return }
        if voiceProcessing {
            do { micHelper = try MicHelper(folder: folder, origin: origin) } catch { log("mic not recorded: \(error)") }
        }
        do {
            try startCallAudio(call)
        } catch {
            log("call audio not recorded: \(error)")
        }
        if !voiceProcessing {
            do { mic = try MicRecorder(folder: folder, origin: origin, voiceProcessing: false) } catch { log("mic not recorded: \(error)") }
        }
    }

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
        mic?.stop()
        mic = nil
        micHelper?.stop()
        micHelper = nil
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        queue.sync {}
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        if let callFile, callFile.silence > 0 { log("call: filled \(String(format: "%.1f", Double(callFile.silence) / callFile.sampleRate)) s the device skipped") }
        callFile = nil
        if let screen {
            videoWritten = Task.detached { await screen.value?.stop() }
            self.screen = nil
        }
    }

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
