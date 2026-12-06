import Foundation

/// Finished meetings are copied into Google Drive for desktop's local folder, and the Drive app uploads them.
/// The recorder itself never touches the network: it only writes files.
public extension CallApp {
    /// The lane's folder under `My Drive/Eavesdropper/`.
    var driveFolder: String {
        switch self {
        case .whatsapp: "WhatsApp"
        case .meet: "Meet"
        case .zoom: "Zoom"
        case .manual: "Start Listening"
        }
    }
}

/// `My Drive` inside the first Google Drive account under `<home>/Library/CloudStorage`, or nil when
/// Drive for desktop isn't set up. `accounts` are that folder's entries (`GoogleDrive-<email>`, `Dropbox`, ...).
public func myDrive(home: URL, accounts: [String]) -> URL? {
    accounts.filter { $0.hasPrefix("GoogleDrive-") }.sorted().first.map {
        home.appendingPathComponent("Library/CloudStorage/\($0)/My Drive", isDirectory: true)
    }
}

/// Where a meeting goes: `My Drive/Eavesdropper/<lane>/<meeting id>/`.
public func driveFolder(for meeting: Meeting, in myDrive: URL) -> URL {
    myDrive.appendingPathComponent("Eavesdropper", isDirectory: true)
        .appendingPathComponent(meeting.app.driveFolder, isDirectory: true)
        .appendingPathComponent(meeting.id, isDirectory: true)
}

/// The files of a meeting folder that go to Drive, in this order; missing ones are skipped.
public let driveFiles = ["notes.md", "video.mov", "audio.m4a", "mic.m4a", "call.m4a", "meeting.json"]

/// The meeting as one readable page: title, when and how long, the notes, then the whole transcript.
public func notesMarkdown(_ meeting: Meeting) -> String {
    var page = "# \(meeting.title)\n\n"
    let length = meeting.endedAt.map { Int($0.timeIntervalSince(meeting.startedAt) / 60) }
    page += "\(meeting.app.rawValue) · \(meeting.startedAt.formatted(date: .abbreviated, time: .shortened))"
        + (length.map { " · \($0) min" } ?? "") + "\n\n"
    if let summary = meeting.summary { page += summary.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" }
    page += "## Transcript\n\n"
    page += meeting.transcript.isEmpty ? "(nothing was said)\n" : transcriptText(meeting.transcript) + "\n"
    return page
}
