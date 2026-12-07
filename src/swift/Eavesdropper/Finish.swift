import AVFoundation
import EavesdropperCore
import Foundation

func finishMeeting(_ id: String) async {
    guard var meeting = store.load(id) else { return }
    let folder = store.folder(for: id)
    if isUnspoken(meeting) {
        do {
            try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
            log("nobody spoke in \(id); moved it to the Trash")
        } catch { log("nobody spoke in \(id), but it couldn't go to the Trash: \(error)") }
        return
    }
    do { try await mixAudio(folder) } catch { log("kept mic and call apart: \(error)") }
    if meeting.summary == nil, !meeting.transcript.isEmpty {
        do {
            let summary = try await summarize(meeting)
            meeting = (try? store.update(id) { $0.summary = summary }) ?? meeting
            log("summary: \(summary.text.count) characters")
        } catch { log("no summary: \(error)") }
    }
    do { try Data(notesMarkdown(meeting).utf8).write(to: folder.appendingPathComponent("notes.md"), options: .atomic) } catch {
        log("no notes.md: \(error)")
    }
    do {
        guard let copy = try saveToDrive(meeting) else { return log("Google Drive isn't set up; kept on this Mac only") }
        try store.update(id) { $0.drivePath = copy.path }
        log("saved to \(copy.path)")
    } catch { log("not saved to Google Drive: \(error)") }
}

func mixAudio(_ folder: URL) async throws {
    let audio = folder.appendingPathComponent("audio.m4a")
    guard !FileManager.default.fileExists(atPath: audio.path) else { return }
    let composition = AVMutableComposition()
    for side in ["mic", "call"] {
        let file = recordingFile(folder, side)
        guard FileManager.default.fileExists(atPath: file.path) else { continue }
        let sound = AVURLAsset(url: file)
        guard let track = try await sound.loadTracks(withMediaType: .audio).first else { continue }
        let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        try target?.insertTimeRange(CMTimeRange(start: .zero, duration: try await sound.load(.duration)), of: track, at: .zero)
    }
    guard !composition.tracks.isEmpty else { return }
    let partial = folder.appendingPathComponent("audio.partial.m4a")
    try? FileManager.default.removeItem(at: partial)
    guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
        throw RecorderError.coreAudio("no audio exporter", -1)
    }
    try await export.export(to: partial, as: .m4a)
    let mixed = try await AVURLAsset(url: partial).load(.duration)
    guard abs(mixed.seconds - composition.duration.seconds) < 1 else {
        throw RecorderError.coreAudio("mixing audio (\(mixed.seconds) s of \(composition.duration.seconds) s)", -1)
    }
    try FileManager.default.moveItem(at: partial, to: audio)
}

private var realHome: URL {
    URL(fileURLWithPath: String(cString: getpwuid(getuid()).pointee.pw_dir), isDirectory: true)
}

func myDriveFolder() -> URL? {
    if let path = UserDefaults.standard.string(forKey: "drive.folder") { return URL(fileURLWithPath: path, isDirectory: true) }
    let cloud = realHome.appendingPathComponent("Library/CloudStorage")
    return myDrive(home: realHome, accounts: (try? FileManager.default.contentsOfDirectory(atPath: cloud.path)) ?? [])
}

func saveToDrive(_ meeting: Meeting) throws -> URL? {
    guard let drive = myDriveFolder(), FileManager.default.fileExists(atPath: drive.path) else { return nil }
    let fm = FileManager.default
    let source = store.folder(for: meeting.id)
    let target = driveFolder(for: meeting, in: drive)
    let saving = target.deletingLastPathComponent().appendingPathComponent("\(meeting.id).saving", isDirectory: true)
    try? fm.removeItem(at: saving)
    try fm.createDirectory(at: saving, withIntermediateDirectories: true)
    for name in driveFiles where fm.fileExists(atPath: source.appendingPathComponent(name).path) {
        try fm.copyItem(at: source.appendingPathComponent(name), to: saving.appendingPathComponent(name))
    }
    try? fm.removeItem(at: target)
    try fm.moveItem(at: saving, to: target)
    return target
}
