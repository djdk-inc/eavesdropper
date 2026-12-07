import AVFoundation
import EavesdropperCore

func recordingFile(_ folder: URL, _ side: String) -> URL {
    let caf = folder.appendingPathComponent("\(side).caf")
    return FileManager.default.fileExists(atPath: caf.path) ? caf : folder.appendingPathComponent("\(side).m4a")
}

func compressRecording(_ folder: URL, _ side: String) throws {
    let caf = folder.appendingPathComponent("\(side).caf")
    let m4a = folder.appendingPathComponent("\(side).m4a")
    let partial = folder.appendingPathComponent("\(side).partial.m4a")
    guard FileManager.default.fileExists(atPath: caf.path) else { return }
    defer { try? FileManager.default.removeItem(at: partial) }
    let input = try AVAudioFile(forReading: caf)
    let format = input.processingFormat
    do {
        let output = try AVAudioFile(
            forWriting: partial,
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount],
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { return }
        while input.framePosition < input.length {
            try input.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
        }
    }
    let written = try AVAudioFile(forReading: partial)
    let seconds = { (f: AVAudioFile) in Double(f.length) / f.fileFormat.sampleRate }
    guard abs(seconds(written) - seconds(input)) < 1 else {
        throw RecorderError.coreAudio("compressing \(side) (\(seconds(written)) s of \(seconds(input)) s)", -1)
    }
    try? FileManager.default.removeItem(at: m4a)
    try FileManager.default.moveItem(at: partial, to: m4a)
    try FileManager.default.removeItem(at: caf)
}

func loudness(_ file: URL) -> Double? {
    guard let audio = try? AVAudioFile(forReading: file),
          let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 65_536) else { return nil }
    var squares = 0.0, frames = 0
    while audio.framePosition < audio.length, (try? audio.read(into: buffer)) != nil, buffer.frameLength > 0 {
        guard let data = buffer.floatChannelData?[0] else { return nil }
        for f in 0..<Int(buffer.frameLength) { squares += Double(data[f] * data[f]) }
        frames += Int(buffer.frameLength)
    }
    return frames > 0 ? 10 * log10(squares / Double(frames)) : nil
}

func lastWritten(_ folder: URL) -> Date? {
    (["mic", "call"].map { recordingFile(folder, $0) } + [folder.appendingPathComponent("screen.mov")]).compactMap { file in
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }.max()
}

func videoFile(_ folder: URL) -> URL? {
    ["video.mov", "screen.mov"].map { folder.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
}

func finishVideo(_ folder: URL) async throws {
    let screen = folder.appendingPathComponent("screen.mov")
    let video = folder.appendingPathComponent("video.mov")
    guard FileManager.default.fileExists(atPath: screen.path) else { return }
    let picture = AVURLAsset(url: screen)
    guard let pictureTrack = try await picture.loadTracks(withMediaType: .video).first else {
        throw RecorderError.coreAudio("video has no picture", -1)
    }
    let composition = AVMutableComposition()
    let pictureLength = try await picture.load(.duration)
    let pictureTarget = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    try pictureTarget?.insertTimeRange(CMTimeRange(start: .zero, duration: pictureLength), of: pictureTrack, at: .zero)
    for side in ["mic", "call"] {
        let file = recordingFile(folder, side)
        guard FileManager.default.fileExists(atPath: file.path) else { continue }
        let sound = AVURLAsset(url: file)
        guard let track = try await sound.loadTracks(withMediaType: .audio).first else { continue }
        let length = try await sound.load(.duration)
        let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        try target?.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: track, at: .zero)
    }
    let partial = folder.appendingPathComponent("video.partial.mov")
    try? FileManager.default.removeItem(at: partial)
    guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
        throw RecorderError.coreAudio("no video exporter", -1)
    }
    try await export.export(to: partial, as: .mov)
    let merged = try await AVURLAsset(url: partial).load(.duration)
    guard abs(merged.seconds - composition.duration.seconds) < 1 else {
        throw RecorderError.coreAudio("merging video (\(merged.seconds) s of \(composition.duration.seconds) s)", -1)
    }
    try? FileManager.default.removeItem(at: video)
    try FileManager.default.moveItem(at: partial, to: video)
    try FileManager.default.removeItem(at: screen)
}
