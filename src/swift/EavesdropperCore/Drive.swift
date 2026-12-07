import Foundation

public extension CallApp {
    var driveFolder: String {
        switch self {
        case .whatsapp: "WhatsApp"
        case .meet: "Meet"
        case .zoom: "Zoom"
        case .manual: "Start Listening"
        }
    }
}

public func myDrive(home: URL, accounts: [String]) -> URL? {
    accounts.filter { $0.hasPrefix("GoogleDrive-") }.sorted().first.map {
        home.appendingPathComponent("Library/CloudStorage/\($0)/My Drive", isDirectory: true)
    }
}

public func driveFolder(for meeting: Meeting, in myDrive: URL) -> URL {
    myDrive.appendingPathComponent("Eavesdropper", isDirectory: true)
        .appendingPathComponent(meeting.app.driveFolder, isDirectory: true)
        .appendingPathComponent(meeting.id, isDirectory: true)
}

public let driveFiles = ["notes.md", "video.mov", "audio.m4a", "mic.m4a", "call.m4a", "meeting.json"]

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
