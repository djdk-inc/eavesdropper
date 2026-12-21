import Foundation

public struct TranscriptLine: Codable, Equatable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval?
    public var speaker: String
    public var text: String
    public var unsure: [String]?

    public init(start: TimeInterval, end: TimeInterval? = nil, speaker: String, text: String, unsure: [String]? = nil) {
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
        self.unsure = unsure
    }
}

public struct Meeting: Codable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case recording, transcribing, done, failed }

    public var id: String
    public var app: CallApp
    public var startedAt: Date
    public var endedAt: Date?
    public var meetingURL: String?
    public var event: CalendarEvent?
    public var status: Status
    public var error: String?
    public var transcript: [TranscriptLine] = []
    public var summary: Summary?
    public var drivePath: String?

    public init(id: String, app: CallApp, startedAt: Date, meetingURL: String?) {
        self.id = id
        self.app = app
        self.startedAt = startedAt
        self.meetingURL = meetingURL
        self.status = .recording
    }

    public var title: String {
        if let t = event?.title, !t.isEmpty { return t }
        let name = app == .manual ? app.rawValue : "\(app.rawValue) call"
        return "\(name) – \(startedAt.formatted(date: .abbreviated, time: .shortened))"
    }
}

public func transcriptStamp(_ line: TranscriptLine) -> String {
    let t = Int(line.start)
    let stamp = t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
    return "[\(stamp)] \(line.speaker):"
}

public func transcriptText(_ transcript: [TranscriptLine]) -> String {
    transcript.map { "\(transcriptStamp($0)) \($0.text)" }.joined(separator: "\n")
}

public struct SpeakerTurn: Equatable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var voice: String

    public init(start: TimeInterval, end: TimeInterval, voice: String) {
        self.start = start
        self.end = end
        self.voice = voice
    }
}

public func labelSpeakers(_ lines: [TranscriptLine], turns: [SpeakerTurn]) -> [TranscriptLine] {
    guard !turns.isEmpty else { return lines }
    var numbers = [String: Int]()
    return lines.map { line in
        let end = max(line.end ?? line.start + 1, line.start)
        let overlap = { (t: SpeakerTurn) in max(0, min(end, t.end) - max(line.start, t.start)) }
        let distance = { (t: SpeakerTurn) in t.end < line.start ? line.start - t.end : max(0, t.start - end) }
        var talk = [String: TimeInterval]()
        for t in turns { talk[t.voice, default: 0] += overlap(t) }
        let voice = talk.filter { $0.value > 0 }.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
            ?? turns.min { distance($0) < distance($1) }!.voice
        let number = numbers[voice] ?? (numbers.count + 1)
        numbers[voice] = number
        var labeled = line
        labeled.speaker = "Speaker \(number)"
        return labeled
    }
}

public func unfinishedMeetings(_ meetings: [Meeting], except current: String?) -> [Meeting] {
    meetings.filter { ($0.status == .recording || $0.status == .transcribing) && $0.id != current }
}

public func mergeTranscripts(you: [TranscriptLine], others: [TranscriptLine]) -> [TranscriptLine] {
    (you + others).sorted { $0.start < $1.start }
}

public struct MeetingStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public func folder(for id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public func save(_ meeting: Meeting) throws {
        let dir = folder(for: meeting.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("meeting.json")
        let temp = dir.appendingPathComponent(".meeting.json.\(UUID().uuidString)")
        try Self.encoder.encode(meeting).write(to: temp)
        guard rename(temp.path, file.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    public func load(_ id: String) -> Meeting? {
        (try? Data(contentsOf: folder(for: id).appendingPathComponent("meeting.json"))).flatMap { try? Self.decoder.decode(Meeting.self, from: $0) }
    }

    @discardableResult
    public func update(_ id: String, _ change: (inout Meeting) -> Void) throws -> Meeting? {
        guard var meeting = load(id) else { return nil }
        change(&meeting)
        try save(meeting)
        return meeting
    }

    public func all() -> [Meeting] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir in
            (try? Data(contentsOf: dir.appendingPathComponent("meeting.json"))).flatMap { try? Self.decoder.decode(Meeting.self, from: $0) }
        }.sorted { $0.startedAt > $1.startedAt }
    }
}

public func isUnspoken(_ meeting: Meeting) -> Bool {
    meeting.app != .manual && meeting.status == .done && meeting.transcript.allSatisfy {
        $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
