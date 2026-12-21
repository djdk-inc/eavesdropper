import AppKit
import EavesdropperCore
import SwiftUI
import Translation

@MainActor
final class MeetingList: ObservableObject {
    @Published var expanded = Set<String>()
    @Published var meetings: [Meeting] = []
    @Published var selection: Meeting.ID?
    @Published var copied: Meeting.ID?
    @Published var summarizing: Set<Meeting.ID> = []
    @Published var summaryErrors: [Meeting.ID: String] = [:]
    @Published var glosses: [String: String] = loadCache("glosses.json") ?? [:]
    @Published var lineGlosses: [String: [String]] = loadCache("line-glosses-2.json") ?? [:]
    @Published var glossByLine = true
    @Published var missingPack: GlossTarget?
    @Published var glossRemaining = 0
    let store: MeetingStore

    init(store: MeetingStore) {
        self.store = store
        reload()
    }

    func reload() { meetings = store.all() }

    func summarize(_ meeting: Meeting) {
        summarizing.insert(meeting.id)
        summaryErrors[meeting.id] = nil
        Task {
            do {
                let summary = try await Eavesdropper.summarize(store.load(meeting.id) ?? meeting)
                try store.update(meeting.id) { $0.summary = summary }
            } catch {
                summaryErrors[meeting.id] = "\(error)"
            }
            summarizing.remove(meeting.id)
            reload()
        }
    }

    func gloss(_ transcript: [TranscriptLine], target: GlossTarget) async {
        guard await glossPackInstalled(target) else {
            missingPack = target
            return
        }
        missingPack = nil
        glossByLine = lineGlossModelReady()
        if glossByLine { await glossLines(transcript, target: target) } else { await glossEachWord(transcript, target: target) }
    }

    private func glossLines(_ transcript: [TranscriptLine], target: GlossTarget) async {
        let todo = transcript.filter { !foreignWords($0, target: target).isEmpty && lineGlosses[lineGlossKey($0, target)] == nil }
        guard !todo.isEmpty else { return }
        glossRemaining = todo.count
        defer {
            glossRemaining = 0
            saveCache(lineGlosses, "line-glosses-2.json")
        }
        let languages = glossLanguages(target)
        let translator = TranslationSession(installedSource: languages.from, target: languages.to)
        var next = Task { await translateLine(todo[0].text, with: translator) }
        for (index, line) in todo.enumerated() {
            let translation = await next.value
            if index + 1 < todo.count {
                let following = todo[index + 1].text
                next = Task { await translateLine(following, with: translator) }
            }
            if Task.isCancelled { return }
            if let aligned = await alignLine(line, translation: translation, target: target) {
                lineGlosses[lineGlossKey(line, target)] = aligned
            }
            glossRemaining = todo.count - index - 1
            if index % 10 == 9 { saveCache(lineGlosses, "line-glosses-2.json") }
        }
    }

    private func glossEachWord(_ transcript: [TranscriptLine], target: GlossTarget) async {
        let keys = glossKeys(transcript, target: target).filter { glosses["\(target.rawValue):\($0)"] == nil }
        guard !keys.isEmpty else { return }
        glossRemaining = keys.count
        var pending = [String: String]()
        var done = 0
        let flush = { [self] in
            glosses.merge(pending) { $1 }
            pending = [:]
            glossRemaining = max(0, keys.count - done)
        }
        await translateWords(keys, target: target) { word, gloss in
            pending["\(target.rawValue):\(word)"] = gloss
            done += 1
            if pending.count >= 10 { flush() }
        }
        flush()
        glossRemaining = 0
        saveCache(glosses, "glosses.json")
    }

    func video(of meeting: Meeting) -> URL? { videoFile(store.folder(for: meeting.id)) }

    func playVideo(of meeting: Meeting) {
        if let file = video(of: meeting) { NSWorkspace.shared.open(file) }
    }

    func showFiles(of meeting: Meeting) {
        let folder = store.folder(for: meeting.id)
        NSWorkspace.shared.activateFileViewerSelecting([video(of: meeting) ?? folder])
    }

    func copyTranscript(of meeting: Meeting) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transcriptText(meeting.transcript), forType: .string)
        copied = meeting.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if self?.copied == meeting.id { self?.copied = nil }
        }
    }
}

struct LaneSection: View {
    let app: CallApp
    @ObservedObject var list: MeetingList

    private var isOpen: Binding<Bool> {
        Binding(
            get: { list.expanded.contains(app.menuName) },
            set: { if $0 { list.expanded.insert(app.menuName) } else { list.expanded.remove(app.menuName) } }
        )
    }

    var body: some View {
        let meetings = list.meetings.filter { $0.app == app }
        if !meetings.isEmpty {
            Section(app.menuName, isExpanded: isOpen) {
                ForEach(meetings) { meeting in
                    MeetingRow(meeting: meeting, hasVideo: list.video(of: meeting) != nil).tag(meeting.id)
                }
            }
        }
    }
}

struct MeetingRow: View {
    let meeting: Meeting
    let hasVideo: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title).lineLimit(1)
                Text(meeting.startedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if hasVideo {
                Spacer()
                Image(systemName: "video").foregroundStyle(.secondary).help("Has video")
            }
        }
    }
}

struct TranscriptsView: View {
    @ObservedObject var list: MeetingList

    var body: some View {
        NavigationSplitView {
            List(selection: $list.selection) {
                ForEach(CallApp.lanes, id: \.self) { app in
                    LaneSection(app: app, list: list)
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            if let meeting = list.meetings.first(where: { $0.id == list.selection }) {
                MeetingDetail(meeting: meeting, list: list)
            } else {
                Text(list.meetings.isEmpty ? "No meetings yet" : "Select a meeting").foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 760, minHeight: 480)
    }
}

struct MeetingDetail: View {
    let meeting: Meeting
    @ObservedObject var list: MeetingList
    @AppStorage("glossTarget") private var glossChoice = GlossChoice.english.rawValue

    var body: some View {
        ScrollView { page }
    }

    var page: some View {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text(meeting.title).font(.title2.bold()).textSelection(.enabled)
                    Spacer()
                    if list.video(of: meeting) != nil {
                        Button("Play Video", systemImage: "play.rectangle") { list.playVideo(of: meeting) }
                    }
                    Button("Show Files", systemImage: "folder") { list.showFiles(of: meeting) }
                    Button(list.copied == meeting.id ? "Copied" : "Copy Transcript", systemImage: list.copied == meeting.id ? "checkmark" : "doc.on.doc") {
                        list.copyTranscript(of: meeting)
                    }
                    .disabled(meeting.transcript.isEmpty)
                }
                metadata
                Divider()
                summary
                Divider()
                transcript
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var summary: some View {
        let busy = list.summarizing.contains(meeting.id)
        HStack {
            Text("Summary").font(.headline)
            Spacer()
            if busy {
                ProgressView().controlSize(.small)
                Text("Summarizing on this Mac…").foregroundStyle(.secondary)
            } else {
                Button(meeting.summary == nil ? "Summarize" : "Summarize Again", systemImage: "text.badge.star") {
                    list.summarize(meeting)
                }
                .disabled(meeting.status != .done || meeting.transcript.isEmpty)
            }
        }
        if let error = list.summaryErrors[meeting.id] {
            Text(error).foregroundStyle(.red).textSelection(.enabled)
        }
        if let summary = meeting.summary {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(noteBlocks(summary.text).enumerated()), id: \.offset) { _, block in
                    switch block {
                    case let .heading(title):
                        Text(title).font(.subheadline.bold()).padding(.top, 8)
                    case let .line(text):
                        Text((try? AttributedString(markdown: text)) ?? AttributedString(text))
                    }
                }
            }
            .textSelection(.enabled)
            Text("Written on this Mac by Apple's on-device model, \(summary.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var metadata: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            row("App", meeting.app.rawValue)
            row("Recorded", list.video(of: meeting) == nil ? "Sound" : "Sound and video")
            row("Started", meeting.startedAt.formatted(date: .complete, time: .shortened))
            if let end = meeting.endedAt {
                row("Duration", Duration.seconds(end.timeIntervalSince(meeting.startedAt)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
            }
            row("Link", meeting.meetingURL ?? meeting.event?.conferenceURL)
            if let event = meeting.event {
                row("Scheduled", event.start.map { s in "\(s.formatted(date: .omitted, time: .shortened)) – \(event.end?.formatted(date: .omitted, time: .shortened) ?? "")" })
                row("Organizer", event.organizer)
                row("Attendees", event.attendees.isEmpty ? nil : event.attendees.joined(separator: "\n"))
                row("Location", event.location)
                row("Description", event.details)
            } else {
                row("Calendar", "No matching invite")
            }
            row("Status", meeting.status == .failed ? "failed: \(meeting.error ?? "")" : meeting.status.rawValue)
        }
        .font(.callout)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow(alignment: .top) {
                Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                Text(value)
            }
        }
    }

    private var mixedLanguages: Bool {
        let text = meeting.transcript.map(\.text).joined(separator: " ")
        return hasHangul(text) && hasLatin(text)
    }

    private var choice: GlossChoice { glossEnabled() ? GlossChoice(rawValue: glossChoice) ?? .english : .off }

    @ViewBuilder
    private var transcript: some View {
        HStack {
            Text("Transcript").font(.headline)
            Spacer()
            if glossEnabled(), mixedLanguages {
                Picker("Gloss", selection: $glossChoice) {
                    ForEach(GlossChoice.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.menu).fixedSize()
                .help("Show a translation above each word that is not in this language")
            }
        }
        switch meeting.status {
        case .recording: Text("Recording…").foregroundStyle(.secondary)
        case .transcribing: Text("Transcribing…").foregroundStyle(.secondary)
        case .done, .failed:
            if meeting.transcript.isEmpty {
                Text("No speech found").foregroundStyle(.secondary)
            } else {
                if list.glossRemaining > 0, choice.target != nil {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Glossing \(list.glossRemaining) \(list.glossByLine ? "lines" : "words") on this Mac…").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let missing = list.missingPack, missing == choice.target {
                    Text("Install Korean and English in System Settings › General › Language & Region › Translation Languages to see glosses.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !list.glossByLine, choice.target != nil {
                    Text("Glosses are word by word: the on-device model is not available for sentences.").font(.caption).foregroundStyle(.secondary)
                }
                if meeting.transcript.contains(where: { !($0.unsure ?? []).isEmpty }) {
                    Text("Dotted words are ones the model was unsure of.").font(.caption).foregroundStyle(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(meeting.transcript.enumerated()), id: \.offset) { _, line in
                        TranscriptRow(line: line, target: choice.target, glosses: list.glosses, lineGloss: choice.target.flatMap { list.lineGlosses[lineGlossKey(line, $0)] })
                    }
                }
                .textSelection(.enabled)
                .task(id: "\(meeting.id) \(meeting.transcript.count) \(glossChoice)") {
                    if let target = choice.target { await list.gloss(meeting.transcript, target: target) }
                }
            }
        }
    }
}
