import Foundation

public struct Summary: Codable, Equatable, Sendable {
    public var text: String
    public var createdAt: Date

    public init(text: String, createdAt: Date) {
        self.text = text
        self.createdAt = createdAt
    }
}

public func transcriptChunks(_ transcript: [TranscriptLine], maxCharacters: Int) -> [String] {
    var chunks = [String]()
    var current = [String]()
    var size = 0
    for line in transcriptText(transcript).split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
        if !current.isEmpty, size + line.count + 1 > maxCharacters {
            chunks.append(current.joined(separator: "\n"))
            current = []
            size = 0
        }
        current.append(line)
        size += line.count + 1
    }
    if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }
    return chunks
}

public func speakerLabels(_ transcript: [TranscriptLine]) -> [String] {
    var seen = [String]()
    for line in transcript where !seen.contains(line.speaker) { seen.append(line.speaker) }
    return seen
}

public func cleanNotes(_ notes: String) -> String {
    var sections = [[String]]()
    for line in notes.components(separatedBy: "\n") {
        if line.hasPrefix("## ") || sections.isEmpty { sections.append([line]) } else { sections[sections.count - 1].append(line) }
    }
    let empties: Set<String> = ["", "none", "none.", "n/a", "- none", "- none.", "* none", "* none.", "no open questions.", "no open questions raised."]
    return sections.filter { section in
        guard let head = section.first, head.hasPrefix("## ") else { return true }
        let body = section.dropFirst().map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        return !body.isEmpty && !body.allSatisfy { empties.contains($0) }
    }.map { $0.joined(separator: "\n") }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}

public enum NoteBlock: Equatable, Sendable {
    case heading(String)
    case line(String)
}

public func noteBlocks(_ notes: String) -> [NoteBlock] {
    var blocks = [NoteBlock]()
    for raw in notes.components(separatedBy: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { continue }
        if line.hasPrefix("#") {
            let title = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            if blocks.isEmpty, title.lowercased() == "summary" { continue }
            blocks.append(.heading(title))
        } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
            blocks.append(.line("• " + line.dropFirst(2)))
        } else {
            blocks.append(.line(line))
        }
    }
    return blocks
}
