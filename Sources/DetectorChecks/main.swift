// Checks for the call detector, one per route into a meeting.
// Run: swift run DetectorChecks   (exits 1 on any failure)
import EavesdropperCore
import Foundation

var failures = 0
func expect(_ ok: Bool, _ name: String, line: Int = #line) {
    print("\(ok ? "PASS" : "FAIL") \(name)")
    if !ok { failures += 1 }
}

func proc(_ id: UInt32, _ bundle: String, input: Bool = false, output: Bool = false) -> AudioProcess {
    AudioProcess(objectID: id, pid: Int32(id), bundleID: bundle, isRunningInput: input, isRunningOutput: output)
}

let meetTab = URL(string: "https://meet.google.com/abc-defg-hij?authuser=0")!
let zoomWebTab = URL(string: "https://app.zoom.us/wc/123456789/join?pwd=x")!
let noTabs: (Browser) -> [URL] = { _ in [] }

// URL shapes
expect(isMeetRoom(meetTab), "Meet room URL")
expect(!isMeetRoom(URL(string: "https://meet.google.com/landing")!), "Meet landing page is not a room")
expect(!isMeetRoom(URL(string: "https://meet.google.com/ABC-defg-hij")!), "Meet code must be lowercase")
expect(!isMeetRoom(URL(string: "https://example.com/abc-defg-hij")!), "Meet code on another host")
expect(isZoomWebMeeting(zoomWebTab), "Zoom web client URL")
expect(isZoomWebMeeting(URL(string: "https://us02web.zoom.us/wc/123456789/start")!), "Zoom web client on regional host")
expect(!isZoomWebMeeting(URL(string: "https://us02web.zoom.us/j/123456789")!), "Zoom launcher page is not a meeting")
expect(!isZoomWebMeeting(URL(string: "https://notzoom.us/wc/1/join")!), "look-alike host")

// Route 1: Calendar → Zoom link → Zoom app
expect(detectCall(processes: [proc(1, "us.zoom.xos", input: true, output: true), proc(2, "us.zoom.xos.helper"), proc(3, "com.spotify.client", output: true)], tabURLs: noTabs)
    == Call(app: .zoom, processObjectIDs: [1, 2]), "Zoom app in a meeting; Spotify ignored")
expect(detectCall(processes: [proc(1, "us.zoom.xos", output: true)], tabURLs: noTabs)?.app == .zoom, "Zoom app, muted (speakers only)")
expect(detectCall(processes: [proc(1, "us.zoom.xos")], tabURLs: noTabs) == nil, "Zoom app open, no meeting")

// Route 2: Calendar → Zoom link → Zoom in the browser
expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", input: true, output: true)]) { _ in [zoomWebTab] }
    == Call(app: .zoom, processObjectIDs: [2], meetingURL: zoomWebTab), "Zoom web client in Chrome")

// Route 3: Calendar → Meet link → Meet in the browser
expect(detectCall(processes: [proc(1, "com.google.Chrome"), proc(2, "com.google.Chrome.helper", input: true, output: true)]) {
    $0 == .chrome ? [URL(string: "https://calendar.google.com")!, meetTab] : []
} == Call(app: .meet, processObjectIDs: [1, 2], meetingURL: meetTab), "Meet in Chrome")
expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", output: true)]) { _ in [meetTab] }?.app == .meet, "Meet in Chrome, muted")
expect(detectCall(processes: [proc(5, "com.apple.WebKit.GPU", input: true)]) { $0 == .safari ? [meetTab] : [] }
    == Call(app: .meet, processObjectIDs: [5], meetingURL: meetTab), "Meet in Safari (audio via WebKit)")
expect(detectCall(processes: [proc(7, "company.thebrowser.Browser.helper", output: true)]) { $0 == .arc ? [meetTab] : [] }?.app == .meet, "Meet in Arc")

// Not meetings
expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", output: true)]) { _ in [URL(string: "https://youtube.com/watch?v=x")!] } == nil, "YouTube in Chrome")
expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", output: true)]) { _ in [URL(string: "https://us02web.zoom.us/j/123")!] } == nil, "Zoom launcher tab while it opens the app")
var queried: [Browser] = []
_ = detectCall(processes: [proc(2, "com.google.Chrome.helper")]) { queried.append($0); return [meetTab] }
expect(queried.isEmpty, "silent browser's tabs are never read")

// Start/end timing
let call = Call(app: .zoom, processObjectIDs: [1])
var d = CallDebouncer(startAfter: 2, stopAfter: 3)
expect(d.observe(call) == nil, "one hit doesn't start")
expect(d.observe(call) == .started(call), "two hits start")
expect(d.observe(nil) == nil && d.observe(call) == nil, "a short gap doesn't end")
expect(d.observe(nil) == nil && d.observe(nil) == nil && d.observe(nil) == .ended(call), "three misses end")

// Meeting keys: what an invite would contain
expect(meetingKey(meetTab) == "abc-defg-hij", "Meet code from room URL")
expect(meetingKey(URL(string: "https://us02web.zoom.us/j/81234567890?pwd=abc#success")!) == "81234567890", "Zoom ID from launcher tab (Zoom app route)")
expect(meetingKey(zoomWebTab) == "123456789", "Zoom ID from web client")
expect(meetingKey(URL(string: "https://app.zoom.us/wc/join/81234567890")!) == "81234567890", "Zoom ID from /wc/join/<id>")
expect(meetingKey(URL(string: "https://zoom.us/pricing")!) == nil, "Zoom marketing page has no key")

// Calendar feed parsing (Google's iCal shape: folded lines, TZID, escapes, nested VALARM)
let ics = """
BEGIN:VCALENDAR\r
BEGIN:VEVENT\r
DTSTART;TZID=America/Los_Angeles:20261125T100000\r
DTEND;TZID=America/Los_Angeles:20261125T110000\r
UID:one@google.com\r
SUMMARY:Design review\\, Q4\r
ORGANIZER;CN=Pat Lee:mailto:pat@example.com\r
ATTENDEE;CUTYPE=INDIVIDUAL;CN="Lee, Pat";PARTSTAT=ACCEPTED:mailto:pat@example.com\r
ATTENDEE;CN=sam@example.com:mailto:sam@example.com\r
X-GOOGLE-CONFERENCE:https://meet.google.com/abc-defg-hij\r
DESCRIPTION:Agenda:\\n1. Mocks\\n2. Launch date. Join: https://meet.google.com/abc\r
 -defg-hij\r
BEGIN:VALARM\r
DESCRIPTION:This is an event reminder\r
END:VALARM\r
END:VEVENT\r
BEGIN:VEVENT\r
DTSTART:20260105T170000Z\r
DTEND:20260105T173000Z\r
RRULE:FREQ=WEEKLY;BYDAY=MO,WE\r
UID:two@google.com\r
SUMMARY:Weekly sync\r
LOCATION:https://us02web.zoom.us/j/81234567890?pwd=abc\r
END:VEVENT\r
BEGIN:VEVENT\r
DTSTART:20261125T180000Z\r
DTEND:20261125T190000Z\r
UID:three@google.com\r
SUMMARY:Coffee chat\r
END:VEVENT\r
BEGIN:VEVENT\r
DTSTART;VALUE=DATE:20261125\r
DTEND;VALUE=DATE:20261126\r
UID:four@google.com\r
SUMMARY:Out of office\r
END:VEVENT\r
END:VCALENDAR\r
"""
let events = parseICS(ics)
expect(events.count == 4, "four events parsed")
let review = events[0]
expect(review.title == "Design review, Q4", "escaped comma in title")
expect(review.start == ISO8601DateFormatter().date(from: "2026-11-25T18:00:00Z"), "TZID time converted (10:00 PT = 18:00Z)")
expect(review.organizer == "Pat Lee <pat@example.com>", "organizer name + email")
expect(review.attendees == ["Lee, Pat <pat@example.com>", "sam@example.com"], "attendees incl. quoted CN with comma")
expect(review.details == "Agenda:\n1. Mocks\n2. Launch date. Join: https://meet.google.com/abc-defg-hij", "description unescaped and unfolded; VALARM ignored")
expect(events[1].isRecurring, "RRULE marks a series")
expect(events[3].isAllDay, "all-day event")

let at = { (iso: String) in ISO8601DateFormatter().date(from: iso)! }
// Meet route: matched by code
expect(findEvent(in: events, app: .meet, meetingKey: "abc-defg-hij", at: at("2026-11-25T18:05:00Z"))?.title == "Design review, Q4", "Meet call matched by code")
// Zoom route: recurring series matched by Zoom ID from months ago
expect(findEvent(in: events, app: .zoom, meetingKey: "81234567890", at: at("2026-11-25T17:02:00Z"))?.title == "Weekly sync", "recurring Zoom matched by ID")
// No key: fall back to a one-off happening now; never the all-day event
expect(findEvent(in: events, app: .zoom, meetingKey: nil, at: at("2026-11-25T18:30:00Z"))?.title == "Design review, Q4", "no key: event with a link happening now wins")
expect(findEvent(in: events, app: .zoom, meetingKey: nil, at: at("2026-11-25T18:45:00Z")).map(\.title) != "Out of office", "all-day never matched")
expect(findEvent(in: events, app: .meet, meetingKey: "zzz-zzzz-zzz", at: at("2026-11-25T23:00:00Z")) == nil, "nothing matches → nil")

// Manual recordings match whatever invite is happening now
expect(findEvent(in: events, app: .manual, meetingKey: nil, at: at("2026-11-25T18:30:00Z"))?.title == "Design review, Q4", "manual recording: invite happening now")
expect(Meeting(id: "m", app: .manual, startedAt: at("2026-11-25T18:00:00Z"), meetingURL: nil).title.hasPrefix("Manual recording – "), "manual recording timestamp title")

// Titles
var m = Meeting(id: "x", app: .zoom, startedAt: at("2026-11-25T18:00:00Z"), meetingURL: nil)
expect(m.title.hasPrefix("Zoom call – "), "no invite → timestamp title (\(m.title))")
m.event = review
expect(m.title == "Design review, Q4", "invite → invite title")

// Transcript merge
let merged = mergeTranscripts(you: [TranscriptLine(start: 1, speaker: "You", text: "hi"), TranscriptLine(start: 9, speaker: "You", text: "bye")],
                              others: [TranscriptLine(start: 4, speaker: "Others", text: "hello")])
expect(merged.map(\.text) == ["hi", "hello", "bye"], "both sides interleaved by time")

// Copied transcript text
expect(transcriptText(merged) == "[00:01] You: hi\n[00:04] Others: hello\n[00:09] You: bye", "copy text: one stamped line each")
expect(transcriptText([TranscriptLine(start: 3725, speaker: "Others", text: "late")]) == "[1:02:05] Others: late", "copy text past the hour")
expect(transcriptText([]) == "", "empty transcript copies nothing")

// Speaker labels on the call's lines
let callLines = [
    TranscriptLine(start: 0, end: 2.5, speaker: "Others", text: "can we ship monday"),
    TranscriptLine(start: 3, end: 5, speaker: "Others", text: "not without the fix"),
    TranscriptLine(start: 5.5, end: 8, speaker: "Others", text: "then tuesday"),
    TranscriptLine(start: 20, end: 21, speaker: "Others", text: "ok"),
]
let turns = [SpeakerTurn(start: 0.1, end: 2.6, voice: "S2"), SpeakerTurn(start: 2.9, end: 5.2, voice: "S1"),
             SpeakerTurn(start: 5.4, end: 6.0, voice: "S1"), SpeakerTurn(start: 6.0, end: 8.0, voice: "S2"),
             SpeakerTurn(start: 18, end: 19, voice: "S1")]
let labeled = labelSpeakers(callLines, turns: turns)
expect(labeled.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1", "Speaker 2"],
       "voices numbered by first appearance; most-overlap wins; no overlap → nearest turn (\(labeled.map(\.speaker)))")
expect(labelSpeakers(callLines, turns: []) == callLines, "no turns → lines unchanged")
expect(labeled.map(\.text) == callLines.map(\.text), "text untouched")

// Calendar snapshot hand-off
let snapNow = at("2026-11-25T18:00:00Z")
var farOneOff = CalendarEvent(); farOneOff.title = "Old one-off"; farOneOff.start = at("2026-10-01T18:00:00Z"); farOneOff.end = at("2026-10-01T19:00:00Z")
var cancelled = review; cancelled.status = "CANCELLED"
let relevant = CalendarSnapshot.relevant(events + [farOneOff, cancelled], around: snapNow)
expect(relevant.map(\.title).contains("Weekly sync"), "snapshot keeps recurring series")
expect(relevant.map(\.title).contains("Coffee chat"), "snapshot keeps one-offs within two days")
expect(!relevant.map(\.title).contains("Old one-off"), "snapshot drops old one-offs")
expect(relevant.filter { $0.status == "CANCELLED" }.isEmpty, "snapshot drops cancelled events")
let snap = CalendarSnapshot(fetchedAt: snapNow, events: relevant)
expect((try? CalendarSnapshot.decode(snap.encoded())) == snap, "snapshot JSON round trip")
expect(calendarSnapshotURL.path.hasSuffix("Library/Application Support/Eavesdropper Calendar/calendar.json"), "snapshot path under real home")

// Transcript chunks for the on-device model
let many = (0..<50).map { TranscriptLine(start: Double($0 * 10), speaker: "Speaker 1", text: String(repeating: "word ", count: 20)) }
let chunks = transcriptChunks(many, maxCharacters: 1000)
expect(chunks.count > 1 && chunks.allSatisfy { $0.count <= 1000 }, "long transcript split under the limit (\(chunks.count) chunks)")
expect(chunks.joined(separator: "\n") == transcriptText(many), "chunks rejoin to the full transcript, nothing lost")
expect(transcriptChunks(merged, maxCharacters: 1000) == [transcriptText(merged)], "short transcript is one chunk")
expect(transcriptChunks([], maxCharacters: 1000).isEmpty, "empty transcript, no chunks")
let huge = [TranscriptLine(start: 0, speaker: "You", text: String(repeating: "x", count: 2000))]
expect(transcriptChunks(huge, maxCharacters: 1000).count == 1, "an over-long line still gets a chunk")

// Notes cleanup
let raw = "## Summary\nShip Wednesday.\n\n## Decisions\n- Wednesday.\n\n## Action items\n\n## Open questions\nNone"
expect(cleanNotes(raw) == "## Summary\nShip Wednesday.\n\n## Decisions\n- Wednesday.", "empty and None sections dropped (\(cleanNotes(raw).debugDescription))")
expect(speakerLabels(merged) == ["You", "Others"], "speaker labels in first-appearance order")

// Notes display blocks
expect(noteBlocks("## Summary\nShip Wednesday.\n\n## Action items\n- Karen: fix\n### Extra") ==
       [.line("Ship Wednesday."), .heading("Action items"), .line("• Karen: fix"), .heading("Extra")],
       "headings parsed, leading Summary heading dropped, blanks skipped")

// Interrupted meetings to recover
var rec = Meeting(id: "a", app: .meet, startedAt: at("2026-11-25T18:00:00Z"), meetingURL: nil)
var tra = rec; tra.id = "b"; tra.status = .transcribing
var don = rec; don.id = "c"; don.status = .done
var cur = rec; cur.id = "d"
expect(unfinishedMeetings([rec, tra, don, cur], except: "d").map(\.id) == ["a", "b"], "recover recording/transcribing meetings, not done or the current one")

// Store round trip
// $TMPDIR first: a sandboxed process's temporaryDirectory is /var/folders/.../T, which the gate's sandbox denies.
let tmp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
let dir = tmp.appendingPathComponent("eavesdropper-checks-\(UUID().uuidString)")
let s2 = MeetingStore(root: dir)
m.transcript = merged
m.summary = Summary(text: "## Summary\nShip Wednesday.", createdAt: at("2026-11-25T19:00:00Z"))
try! s2.save(m)
expect(s2.all().first?.event == review && s2.all().first?.transcript == merged && s2.all().first?.summary == m.summary, "meeting.json round trip (incl. summary)")
// Field updates don't clobber each other (the bug that left meetings stuck "recording")
let racing = Meeting(id: "race", app: .meet, startedAt: at("2026-11-25T18:00:00Z"), meetingURL: nil)
try! s2.save(racing)
try! s2.update("race") { $0.status = .done; $0.transcript = merged }   // transcription finishes first
try! s2.update("race") { $0.event = review }                           // calendar lookup lands later
expect(s2.load("race")?.status == .done && s2.load("race")?.transcript == merged && s2.load("race")?.event == review,
       "late calendar update keeps the finished transcript and status")
let missingUpdate = try? s2.update("missing") { $0.status = .done }
expect(s2.load("missing") == nil && missingUpdate == nil, "updating a missing meeting is a no-op")
try? FileManager.default.removeItem(at: dir)

// Recording timeline: gaps the audio device skipped become silence, so the file keeps wall-clock time
expect(silenceToInsert(written: 48_000, elapsed: 1.0, sampleRate: 48_000) == 0, "no gap, no silence")
expect(silenceToInsert(written: 47_000, elapsed: 1.0, sampleRate: 48_000) == 0, "jitter under 50 ms is ignored")
expect(silenceToInsert(written: 48_000, elapsed: 15.0, sampleRate: 48_000) == 14 * 48_000, "a 14 s skip is filled")
expect(silenceToInsert(written: 96_000, elapsed: 1.0, sampleRate: 48_000) == 0, "ahead of the clock: never trims")
expect(silenceToInsert(written: 0, elapsed: 3600, sampleRate: 48_000) == 60 * 48_000, "one gap is capped at 60 s")
expect(silenceToInsert(written: 0, elapsed: 0.5, sampleRate: 48_000) == 24_000, "late first buffer gets leading silence")

// WhatsApp: the desktop app is in a call when it uses the mic and the speakers at once
let waCall = detectCall(processes: [proc(8, "net.whatsapp.WhatsApp", input: true, output: true), proc(9, "net.whatsapp.WhatsApp.ServiceExtension")], tabURLs: noTabs)
expect(waCall == Call(app: .whatsapp, processObjectIDs: [8, 9]), "FR-1: WhatsApp call (mic and speakers)")
expect(detectCall(processes: [proc(8, "net.whatsapp.WhatsApp", input: true)], tabURLs: noTabs) == nil, "FR-1: WhatsApp voice note being recorded is not a call")
expect(detectCall(processes: [proc(8, "net.whatsapp.WhatsApp", output: true)], tabURLs: noTabs) == nil, "FR-1: WhatsApp voice note playing is not a call")
expect(detectCall(processes: [proc(8, "desktop.WhatsApp", input: true, output: true)], tabURLs: noTabs)?.app == .whatsapp, "FR-1: older WhatsApp desktop app")

// Lanes: each call app is its own lane, recorded and filmed per its switches
expect(CallApp.lanes == [.zoom, .meet, .whatsapp, .manual], "FR-1: lanes in menu order")
expect(laneSettings(.zoom) { _ in nil } == LaneSettings(record: true, video: false), "FR-1: Zoom: sound recorded by default, no video")
expect(laneSettings(.meet) { _ in nil } == LaneSettings(record: true, video: false), "FR-1: Meet: sound recorded by default, no video")
expect(laneSettings(.whatsapp) { _ in nil } == LaneSettings(record: true, video: true), "FR-1: WhatsApp: recorded with video by default")
expect(laneSettings(.manual) { _ in nil } == LaneSettings(record: true, video: false), "FR-1: Start Listening: no video by default")
let stored = [laneKey(.zoom, .record): true, laneKey(.zoom, .video): true, laneKey(.whatsapp, .video): false, laneKey(.meet, .record): true]
expect(laneSettings(.zoom) { stored[$0] } == LaneSettings(record: true, video: true), "FR-1: Zoom switched on, with video")
expect(laneSettings(.meet) { stored[$0] } == LaneSettings(record: true, video: false), "FR-1: Meet switched on, sound only")
let byDefault: (CallApp) -> Bool = { laneSettings($0) { _ in nil }.record }
expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", input: true)], tabURLs: { _ in [meetTab] }, recording: byDefault)?.app == .meet,
       "FR-1: Meet call recorded by default")
expect(detectCall(processes: [proc(1, "us.zoom.xos", input: true, output: true)], tabURLs: noTabs, recording: byDefault)?.app == .zoom,
       "FR-1: Zoom call recorded by default")
let zoomOff = [laneKey(.zoom, .record): false]
expect(laneSettings(.zoom) { zoomOff[$0] } == LaneSettings(record: false, video: false), "FR-1: Zoom switched off")
expect(detectCall(processes: [proc(8, "net.whatsapp.WhatsApp", input: true, output: true)], tabURLs: noTabs, recording: byDefault)?.app == .whatsapp,
       "FR-1: WhatsApp call recorded by default")
expect(laneSettings(.whatsapp) { stored[$0] } == LaneSettings(record: true, video: false), "FR-1: WhatsApp video switched off")
expect(laneKey(.meet, .record) == "lane.meet.record" && laneKey(.whatsapp, .video) == "lane.whatsapp.video", "FR-1: lane setting keys")
let meetOff: (CallApp) -> Bool = { $0 != .meet }
expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", input: true)], tabURLs: { _ in [meetTab] }, recording: meetOff) == nil, "FR-1: Meet lane off: Meet call ignored")
expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", input: true)], tabURLs: { _ in [meetTab, zoomWebTab] }, recording: meetOff)?.app == .zoom,
       "FR-1: Meet lane off: a Zoom tab in the same browser still counts")
expect(detectCall(processes: [proc(1, "us.zoom.xos", input: true), proc(8, "net.whatsapp.WhatsApp", input: true, output: true)], tabURLs: noTabs,
                  recording: { $0 != .zoom })?.app == .whatsapp, "FR-1: Zoom lane off: WhatsApp still recorded")
expect(detectCall(processes: [proc(8, "net.whatsapp.WhatsApp", input: true, output: true)], tabURLs: noTabs, recording: { $0 != .whatsapp }) == nil,
       "FR-1: WhatsApp lane off: call ignored")

// Video: whose windows are filmed
let zoomProcs = [proc(1, "us.zoom.xos", input: true), proc(2, "us.zoom.xos.helper")]
expect(capturedApps(for: Call(app: .zoom, processObjectIDs: [1, 2]), processes: zoomProcs) == ["us.zoom"], "FR-1: Zoom app: Zoom's windows")
expect(capturedApps(for: Call(app: .meet, processObjectIDs: [2], meetingURL: meetTab), processes: [proc(2, "com.google.Chrome.helper", input: true)]) == ["com.google.Chrome"],
       "FR-1: Meet in Chrome: Chrome's windows, not its audio helper")
expect(capturedApps(for: Call(app: .meet, processObjectIDs: [5], meetingURL: meetTab), processes: [proc(5, "com.apple.WebKit.GPU", input: true)]) == ["com.apple.Safari"],
       "FR-1: Meet in Safari: Safari's windows, not WebKit's")
expect(capturedApps(for: waCall!, processes: [proc(8, "net.whatsapp.WhatsApp"), proc(9, "net.whatsapp.WhatsApp.ServiceExtension")]) == ["net.whatsapp.WhatsApp"],
       "FR-1: WhatsApp: WhatsApp's windows")
expect(capturedApps(for: Call(app: .manual, processObjectIDs: []), processes: []).isEmpty, "FR-1: Start Listening: the whole screen")

// Video: frame size keeps the aspect, fits 1920 wide, and stays even for the encoder
expect(videoSize(width: 3024, height: 1964) == (1920, 1246), "FR-1: Retina display scaled to 1920 wide (\(videoSize(width: 3024, height: 1964)))")
expect(videoSize(width: 1280, height: 721) == (1280, 720), "FR-1: small frame kept, rounded to even")
expect(videoSize(width: 0, height: 0) == (2, 2), "FR-1: empty frame never zero")

// WhatsApp calls are titled from an invite only when it mentions WhatsApp, never from whatever meeting is on
var waInvite = CalendarEvent(); waInvite.title = "Call mum"; waInvite.details = "WhatsApp"; waInvite.start = at("2026-11-25T18:00:00Z"); waInvite.end = at("2026-11-25T18:30:00Z")
expect(findEvent(in: events, app: .whatsapp, meetingKey: nil, at: at("2026-11-25T18:30:00Z")) == nil, "FR-1: WhatsApp call during an unrelated meeting: no invite")
expect(findEvent(in: events + [waInvite], app: .whatsapp, meetingKey: nil, at: at("2026-11-25T18:10:00Z"))?.title == "Call mum", "FR-1: WhatsApp invite matched")
expect(Meeting(id: "w", app: .whatsapp, startedAt: at("2026-11-25T18:00:00Z"), meetingURL: nil).title.hasPrefix("WhatsApp call – "), "FR-1: WhatsApp timestamp title")

// Google Drive: My Drive/Eavesdropper/<lane>/<meeting id>/
let home = URL(fileURLWithPath: "/Users/me")
let drive = myDrive(home: home, accounts: ["Dropbox", "GoogleDrive-me@example.com", ".DS_Store"])
expect(drive?.path == "/Users/me/Library/CloudStorage/GoogleDrive-me@example.com/My Drive", "Drive: My Drive of the Google account")
expect(myDrive(home: home, accounts: ["Dropbox"]) == nil, "Drive: not set up")
var waMeeting = Meeting(id: "2026-12-06T120000 WhatsApp", app: .whatsapp, startedAt: Date(timeIntervalSince1970: 0), meetingURL: nil)
expect(driveFolder(for: waMeeting, in: drive!).path.hasSuffix("My Drive/Eavesdropper/WhatsApp/2026-12-06T120000 WhatsApp"), "Drive: WhatsApp lane folder")
expect([CallApp.zoom, .meet, .whatsapp, .manual].map(\.driveFolder) == ["Zoom", "Meet", "WhatsApp", "Start Listening"], "Drive: one folder per lane")
waMeeting.endedAt = Date(timeIntervalSince1970: 600)
waMeeting.summary = Summary(text: "## Summary\nWe agreed.", createdAt: Date())
waMeeting.transcript = [TranscriptLine(start: 1, speaker: "You", text: "hi")]
let page = notesMarkdown(waMeeting)
expect(page.contains("## Summary\nWe agreed.") && page.contains("## Transcript") && page.contains("[00:01] You: hi") && page.contains("10 min"), "notes.md: notes then transcript")

// A call nobody spoke in (rang unanswered) isn't kept; Start Listening and failed transcriptions are.
var rang = Meeting(id: "2026-12-06T120500 WhatsApp", app: .whatsapp, startedAt: Date(timeIntervalSince1970: 0), meetingURL: nil)
rang.status = .done
expect(isUnspoken(rang), "unanswered call: no speech, not kept")
rang.transcript = [TranscriptLine(start: 0, speaker: "Speaker 1", text: "  ")]
expect(isUnspoken(rang), "unanswered call: blank lines count as no speech")
waMeeting.status = .done
expect(!isUnspoken(waMeeting), "a call with speech is kept")
var listened = rang
listened.app = .manual
expect(!isUnspoken(listened), "Start Listening with no speech is kept")
var broken = rang
broken.status = .failed
expect(!isUnspoken(broken), "a failed transcription is kept")
var busy = rang
busy.status = .transcribing
expect(!isUnspoken(busy), "a call still transcribing is kept")

print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
