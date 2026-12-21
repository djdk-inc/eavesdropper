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

expect(isMeetRoom(meetTab), "Meet room URL")
expect(!isMeetRoom(URL(string: "https://meet.google.com/landing")!), "Meet landing page is not a room")
expect(!isMeetRoom(URL(string: "https://meet.google.com/ABC-defg-hij")!), "Meet code must be lowercase")
expect(!isMeetRoom(URL(string: "https://example.com/abc-defg-hij")!), "Meet code on another host")
expect(isZoomWebMeeting(zoomWebTab), "Zoom web client URL")
expect(isZoomWebMeeting(URL(string: "https://us02web.zoom.us/wc/123456789/start")!), "Zoom web client on regional host")
expect(!isZoomWebMeeting(URL(string: "https://us02web.zoom.us/j/123456789")!), "Zoom launcher page is not a meeting")
expect(!isZoomWebMeeting(URL(string: "https://notzoom.us/wc/1/join")!), "look-alike host")

expect(detectCall(processes: [proc(1, "us.zoom.xos", input: true, output: true), proc(2, "us.zoom.xos.helper"), proc(3, "com.spotify.client", output: true)], tabURLs: noTabs)
    == Call(app: .zoom, processObjectIDs: [1, 2]), "Zoom app in a meeting; Spotify ignored")
expect(detectCall(processes: [proc(1, "us.zoom.xos", output: true)], tabURLs: noTabs)?.app == .zoom, "Zoom app, muted (speakers only)")
expect(detectCall(processes: [proc(1, "us.zoom.xos")], tabURLs: noTabs) == nil, "Zoom app open, no meeting")

expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", input: true, output: true)]) { _ in [zoomWebTab] }
    == Call(app: .zoom, processObjectIDs: [2], meetingURL: zoomWebTab), "Zoom web client in Chrome")

expect(detectCall(processes: [proc(1, "com.google.Chrome"), proc(2, "com.google.Chrome.helper", input: true, output: true)]) {
    $0 == .chrome ? [URL(string: "https://calendar.google.com")!, meetTab] : []
} == Call(app: .meet, processObjectIDs: [1, 2], meetingURL: meetTab), "Meet in Chrome")
expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", output: true)]) { _ in [meetTab] }?.app == .meet, "Meet in Chrome, muted")
expect(detectCall(processes: [proc(5, "com.apple.WebKit.GPU", input: true)]) { $0 == .safari ? [meetTab] : [] }
    == Call(app: .meet, processObjectIDs: [5], meetingURL: meetTab), "Meet in Safari (audio via WebKit)")
expect(detectCall(processes: [proc(7, "company.thebrowser.Browser.helper", output: true)]) { $0 == .arc ? [meetTab] : [] }?.app == .meet, "Meet in Arc")

expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", output: true)]) { _ in [URL(string: "https://youtube.com/watch?v=x")!] } == nil, "YouTube in Chrome")
expect(detectCall(processes: [proc(2, "com.google.Chrome.helper", output: true)]) { _ in [URL(string: "https://us02web.zoom.us/j/123")!] } == nil, "Zoom launcher tab while it opens the app")
var queried: [Browser] = []
_ = detectCall(processes: [proc(2, "com.google.Chrome.helper")]) { queried.append($0); return [meetTab] }
expect(queried.isEmpty, "silent browser's tabs are never read")

let call = Call(app: .zoom, processObjectIDs: [1])
var d = CallDebouncer(startAfter: 2, stopAfter: 3)
expect(d.observe(call) == nil, "one hit doesn't start")
expect(d.observe(call) == .started(call), "two hits start")
expect(d.observe(nil) == nil && d.observe(call) == nil, "a short gap doesn't end")
expect(d.observe(nil) == nil && d.observe(nil) == nil && d.observe(nil) == .ended(call), "three misses end")
let meetCall = Call(app: .meet, processObjectIDs: [7])
var handoff = CallDebouncer(startAfter: 2, stopAfter: 3)
_ = handoff.observe(call)
_ = handoff.observe(call)
let switched = (1...3).map { _ in handoff.observe(meetCall) }
expect(switched == [nil, nil, .ended(call)], "a different app's call ends the current one after the stop delay")
expect(handoff.observe(meetCall) == nil && handoff.observe(meetCall) == .started(meetCall), "then the new call starts")
var pooled = CallDebouncer(startAfter: 2, stopAfter: 3)
expect(pooled.observe(call) == nil && pooled.observe(meetCall) == nil, "hits from two different apps don't add up to a start")

expect(meetingKey(meetTab) == "abc-defg-hij", "Meet code from room URL")
expect(meetingKey(URL(string: "https://us02web.zoom.us/j/81234567890?pwd=abc#success")!) == "81234567890", "Zoom ID from launcher tab (Zoom app route)")
expect(meetingKey(zoomWebTab) == "123456789", "Zoom ID from web client")
expect(meetingKey(URL(string: "https://app.zoom.us/wc/join/81234567890")!) == "81234567890", "Zoom ID from /wc/join/<id>")
expect(meetingKey(URL(string: "https://zoom.us/pricing")!) == nil, "Zoom marketing page has no key")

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
expect(findEvent(in: events, app: .meet, meetingKey: "abc-defg-hij", at: at("2026-11-25T18:05:00Z"))?.title == "Design review, Q4", "Meet call matched by code")
expect(findEvent(in: events, app: .zoom, meetingKey: "81234567890", at: at("2026-11-25T17:02:00Z"))?.title == "Weekly sync", "recurring Zoom matched by ID")
let weekly = findEvent(in: events, app: .zoom, meetingKey: "81234567890", at: at("2026-11-25T17:02:00Z"))
expect(weekly?.start == at("2026-11-25T17:00:00Z") && weekly?.end == at("2026-11-25T17:30:00Z"), "recurring invite copies today's occurrence time, not the series' first date")
let summer = findEvent(in: events, app: .zoom, meetingKey: "81234567890", at: at("2026-07-06T17:02:00Z"))
expect(summer?.start == at("2026-07-06T17:00:00Z"), "a UTC recurring invite keeps its UTC time across daylight saving")
expect(findEvent(in: events, app: .zoom, meetingKey: nil, at: at("2026-11-25T18:30:00Z"))?.title == "Design review, Q4", "no key: event with a link happening now wins")
expect(findEvent(in: events, app: .zoom, meetingKey: nil, at: at("2026-11-25T18:45:00Z")).map(\.title) != "Out of office", "all-day never matched")
expect(findEvent(in: events, app: .meet, meetingKey: "zzz-zzzz-zzz", at: at("2026-11-25T23:00:00Z")) == nil, "nothing matches → nil")

expect(findEvent(in: events, app: .manual, meetingKey: nil, at: at("2026-11-25T18:30:00Z"))?.title == "Design review, Q4", "manual recording: invite happening now")
expect(Meeting(id: "m", app: .manual, startedAt: at("2026-11-25T18:00:00Z"), meetingURL: nil).title.hasPrefix("Manual recording – "), "manual recording timestamp title")

var m = Meeting(id: "x", app: .zoom, startedAt: at("2026-11-25T18:00:00Z"), meetingURL: nil)
expect(m.title.hasPrefix("Zoom call – "), "no invite → timestamp title (\(m.title))")
m.event = review
expect(m.title == "Design review, Q4", "invite → invite title")

let merged = mergeTranscripts(you: [TranscriptLine(start: 1, speaker: "You", text: "hi"), TranscriptLine(start: 9, speaker: "You", text: "bye")],
                              others: [TranscriptLine(start: 4, speaker: "Others", text: "hello")])
expect(merged.map(\.text) == ["hi", "hello", "bye"], "both sides interleaved by time")

expect(transcriptText(merged) == "[00:01] You: hi\n[00:04] Others: hello\n[00:09] You: bye", "copy text: one stamped line each")
expect(transcriptText([TranscriptLine(start: 3725, speaker: "Others", text: "late")]) == "[1:02:05] Others: late", "copy text past the hour")
expect(transcriptText([]) == "", "empty transcript copies nothing")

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

let many = (0..<50).map { TranscriptLine(start: Double($0 * 10), speaker: "Speaker 1", text: String(repeating: "word ", count: 20)) }
let chunks = transcriptChunks(many, maxCharacters: 1000)
expect(chunks.count > 1 && chunks.allSatisfy { $0.count <= 1000 }, "long transcript split under the limit (\(chunks.count) chunks)")
expect(chunks.joined(separator: "\n") == transcriptText(many), "chunks rejoin to the full transcript, nothing lost")
expect(transcriptChunks(merged, maxCharacters: 1000) == [transcriptText(merged)], "short transcript is one chunk")
expect(transcriptChunks([], maxCharacters: 1000).isEmpty, "empty transcript, no chunks")
let huge = [TranscriptLine(start: 0, speaker: "You", text: String(repeating: "x", count: 2000))]
expect(transcriptChunks(huge, maxCharacters: 1000).count == 1, "an over-long line still gets a chunk")

let raw = "## Summary\nShip Wednesday.\n\n## Decisions\n- Wednesday.\n\n## Action items\n\n## Open questions\nNone"
expect(cleanNotes(raw) == "## Summary\nShip Wednesday.\n\n## Decisions\n- Wednesday.", "empty and None sections dropped (\(cleanNotes(raw).debugDescription))")
expect(speakerLabels(merged) == ["You", "Others"], "speaker labels in first-appearance order")

expect(noteBlocks("## Summary\nShip Wednesday.\n\n## Action items\n- Karen: fix\n### Extra") ==
       [.line("Ship Wednesday."), .heading("Action items"), .line("• Karen: fix"), .heading("Extra")],
       "headings parsed, leading Summary heading dropped, blanks skipped")

var rec = Meeting(id: "a", app: .meet, startedAt: at("2026-11-25T18:00:00Z"), meetingURL: nil)
var tra = rec; tra.id = "b"; tra.status = .transcribing
var don = rec; don.id = "c"; don.status = .done
var cur = rec; cur.id = "d"
expect(unfinishedMeetings([rec, tra, don, cur], except: "d").map(\.id) == ["a", "b"], "recover recording/transcribing meetings, not done or the current one")

let tmp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
let dir = tmp.appendingPathComponent("eavesdropper-checks-\(UUID().uuidString)")
let s2 = MeetingStore(root: dir)
m.transcript = merged
m.summary = Summary(text: "## Summary\nShip Wednesday.", createdAt: at("2026-11-25T19:00:00Z"))
try! s2.save(m)
expect(s2.all().first?.event == review && s2.all().first?.transcript == merged && s2.all().first?.summary == m.summary, "meeting.json round trip (incl. summary)")
let racing = Meeting(id: "race", app: .meet, startedAt: at("2026-11-25T18:00:00Z"), meetingURL: nil)
try! s2.save(racing)
try! s2.update("race") { $0.status = .done; $0.transcript = merged }
try! s2.update("race") { $0.event = review }
expect(s2.load("race")?.status == .done && s2.load("race")?.transcript == merged && s2.load("race")?.event == review,
       "late calendar update keeps the finished transcript and status")
let missingUpdate = try? s2.update("missing") { $0.status = .done }
expect(s2.load("missing") == nil && missingUpdate == nil, "updating a missing meeting is a no-op")
try? FileManager.default.removeItem(at: dir)

expect(silenceToInsert(written: 48_000, elapsed: 1.0, sampleRate: 48_000) == 0, "no gap, no silence")
expect(silenceToInsert(written: 47_000, elapsed: 1.0, sampleRate: 48_000) == 0, "jitter under 50 ms is ignored")
expect(silenceToInsert(written: 48_000, elapsed: 15.0, sampleRate: 48_000) == 14 * 48_000, "a 14 s skip is filled")
expect(silenceToInsert(written: 96_000, elapsed: 1.0, sampleRate: 48_000) == 0, "ahead of the clock: never trims")
expect(silenceToInsert(written: 0, elapsed: 3600, sampleRate: 48_000) == 60 * 48_000, "one gap is capped at 60 s")
expect(silenceToInsert(written: 0, elapsed: 0.5, sampleRate: 48_000) == 24_000, "late first buffer gets leading silence")

let waCall = detectCall(processes: [proc(8, "net.whatsapp.WhatsApp", input: true, output: true), proc(9, "net.whatsapp.WhatsApp.ServiceExtension")], tabURLs: noTabs)
expect(waCall == Call(app: .whatsapp, processObjectIDs: [8, 9]), "FR-1: WhatsApp call (mic and speakers)")
let waAndMeet = [proc(8, "net.whatsapp.WhatsApp", input: true, output: true), proc(2, "com.google.Chrome.helper", output: true)]
expect(detectCall(processes: waAndMeet, tabURLs: { _ in [meetTab] }, prefer: .whatsapp)?.app == .whatsapp, "an ongoing WhatsApp call keeps recording when a Meet tab also plays audio")
expect(detectCall(processes: [proc(8, "net.whatsapp.WhatsApp", input: true)], tabURLs: noTabs) == nil, "FR-1: WhatsApp voice note being recorded is not a call")
expect(detectCall(processes: [proc(8, "net.whatsapp.WhatsApp", output: true)], tabURLs: noTabs) == nil, "FR-1: WhatsApp voice note playing is not a call")
expect(detectCall(processes: [proc(8, "desktop.WhatsApp", input: true, output: true)], tabURLs: noTabs)?.app == .whatsapp, "FR-1: older WhatsApp desktop app")

expect(CallApp.lanes == [.manual, .zoom, .meet, .whatsapp], "FR-1: lanes in menu order")
expect(laneSettings(.zoom) { _ in nil } == LaneSettings(record: true, video: false), "FR-1: Zoom: sound recorded by default, no video")
expect(laneSettings(.meet) { _ in nil } == LaneSettings(record: true, video: false), "FR-1: Meet: sound recorded by default, no video")
expect(laneSettings(.whatsapp) { _ in nil } == LaneSettings(record: true, video: true), "FR-1: WhatsApp: recorded with video by default")
expect(laneSettings(.manual) { _ in nil } == LaneSettings(record: true, video: false), "FR-1: Local: sound only by default")
expect(laneSettings(.manual) { [laneKey(.manual, .record): false, laneKey(.manual, .video): true][$0] } == LaneSettings(record: false, video: true), "FR-1: Local: video only when Record Calls is off")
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

let zoomProcs = [proc(1, "us.zoom.xos", input: true), proc(2, "us.zoom.xos.helper")]
expect(capturedApps(for: Call(app: .zoom, processObjectIDs: [1, 2]), processes: zoomProcs) == ["us.zoom"], "FR-1: Zoom app: Zoom's windows")
expect(capturedApps(for: Call(app: .meet, processObjectIDs: [2], meetingURL: meetTab), processes: [proc(2, "com.google.Chrome.helper", input: true)]) == ["com.google.Chrome"],
       "FR-1: Meet in Chrome: Chrome's windows, not its audio helper")
expect(capturedApps(for: Call(app: .meet, processObjectIDs: [5], meetingURL: meetTab), processes: [proc(5, "com.apple.WebKit.GPU", input: true)]) == ["com.apple.Safari"],
       "FR-1: Meet in Safari: Safari's windows, not WebKit's")
expect(capturedApps(for: waCall!, processes: [proc(8, "net.whatsapp.WhatsApp"), proc(9, "net.whatsapp.WhatsApp.ServiceExtension")]) == ["net.whatsapp.WhatsApp"],
       "FR-1: WhatsApp: WhatsApp's windows")
expect(capturedApps(for: Call(app: .manual, processObjectIDs: []), processes: []) == [], "FR-1: Local: the whole screen")
expect(capturedApps(for: Call(app: .whatsapp, processObjectIDs: [8]), processes: []) == nil, "a call whose app vanished is not filmed, never the whole screen")

expect(videoSize(width: 3024, height: 1964) == (1920, 1246), "FR-1: Retina display scaled to 1920 wide (\(videoSize(width: 3024, height: 1964)))")
expect(videoSize(width: 1280, height: 721) == (1280, 720), "FR-1: small frame kept, rounded to even")
expect(videoSize(width: 0, height: 0) == (2, 2), "FR-1: empty frame never zero")

var waInvite = CalendarEvent(); waInvite.title = "Call mum"; waInvite.details = "WhatsApp"; waInvite.start = at("2026-11-25T18:00:00Z"); waInvite.end = at("2026-11-25T18:30:00Z")
expect(findEvent(in: events, app: .whatsapp, meetingKey: nil, at: at("2026-11-25T18:30:00Z")) == nil, "FR-1: WhatsApp call during an unrelated meeting: no invite")
expect(findEvent(in: events + [waInvite], app: .whatsapp, meetingKey: nil, at: at("2026-11-25T18:10:00Z"))?.title == "Call mum", "FR-1: WhatsApp invite matched")
expect(Meeting(id: "w", app: .whatsapp, startedAt: at("2026-11-25T18:00:00Z"), meetingURL: nil).title.hasPrefix("WhatsApp call – "), "FR-1: WhatsApp timestamp title")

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

func tone(_ seconds: Double, _ level: Float) -> [Float] {
    (0..<Int(seconds * whisperRate)).map { level * sin(Float($0) * 0.3) }
}
let quiet = [Float](repeating: 0, count: Int(1.5 * whisperRate))
let sample = quiet + tone(2, 0.3) + quiet + tone(3, 0.3) + quiet
let found = speechChunks(sample)
expect(found.count == 2, "FR-2: chunks: two bursts split by silence, each detected on its own")
expect(found.first.map { Double($0.start) / whisperRate > 1.2 && Double($0.end) / whisperRate < 3.9 } == true, "chunks: first burst keeps its padding")
expect(speechChunks([Float](repeating: 0, count: 80_000)).isEmpty, "chunks: silence has none")
let long = tone(70, 0.3)
expect(speechChunks(long).allSatisfy { Double($0.end - $0.start) / whisperRate <= 28.1 }, "chunks: nothing longer than 28 s")
let near = [SpeechChunk(start: 0, end: 5 * 16_000), SpeechChunk(start: 10 * 16_000, end: 20 * 16_000), SpeechChunk(start: 40 * 16_000, end: 45 * 16_000)]
expect(speechWindows(near) == [SpeechChunk(start: 0, end: 20 * 16_000), SpeechChunk(start: 40 * 16_000, end: 45 * 16_000)], "windows: chunks pack up to 28 s")
let said = [TranscriptLine(start: 0, end: 4, speaker: "You", text: "hello")]
expect(uncovered(near, by: said).map(\.start) == [10 * 16_000, 40 * 16_000], "FR-2: gaps: speech with no text is found again, so a sentence is not dropped")
expect(uncovered([SpeechChunk(start: 0, end: 16_000 / 2)], by: []).isEmpty, "gaps: blips shorter than 0.8 s are ignored")

let loop = (0..<4).map { TranscriptLine(start: Double($0), speaker: "Others", text: "something that repeats") } + [TranscriptLine(start: 9, speaker: "Others", text: "fine")]
expect(dropLoops(loop).map(\.text) == ["fine"], "loops: a long line repeated 3+ times is dropped")
expect(dropLoops([TranscriptLine(start: 0, speaker: "Others", text: "응."), TranscriptLine(start: 1, speaker: "Others", text: "응."), TranscriptLine(start: 2, speaker: "Others", text: "응.")]).count == 3, "loops: short replies are kept")

let late = [TranscriptLine(start: 61.1, end: 69.1, speaker: "You", text: "starts in silence")]
let heard = [SpeechChunk(start: 66 * 16_000, end: 69 * 16_000)]
let moved = snapToSpeech(late, chunks: heard)
expect(moved.first?.start == 66 && moved.first?.end == 69, "snap: a line starts where speech starts, not at its window")
expect(snapToSpeech(late, chunks: []) == late, "snap: no speech chunks leaves the line alone")

expect(isSoundEffect("*door opens*") && isSoundEffect("[Music]") && isSoundEffect("(sniff)"), "effects: bracketed sounds are not speech")
expect(!isSoundEffect("Okay, that works.") && !isSoundEffect("*"), "effects: ordinary speech is kept")

let word = { (text: String, p: Float) in WordToken(bytes: Array(text.utf8), probability: p) }
expect(unsureWords([word(" Hello", 0.9), word(" wor", 0.3), word("ld", 0.9), word(".", 0.1)]) == ["world"], "FR-2: unsure: a word is as sure as its weakest token, and punctuation does not count")
expect(unsureWords([word(" sure", 0.95), word(" fine", 0.6)]).isEmpty, "FR-2: unsure: confident words are not flagged")
let split = Array("예산".utf8)
expect(unsureWords([WordToken(bytes: [0x20] + split[0..<2], probability: 0.9), WordToken(bytes: Array(split[2...]), probability: 0.2)]) == ["예산"], "FR-2: unsure: a Korean word split inside a character is rebuilt and flagged")
expect(unsureWords([word(" ", 0.1), word("...", 0.1)]).isEmpty, "FR-2: unsure: a stray punctuation token is not a word")
let flaggedLine = TranscriptLine(start: 1, speaker: "You", text: "Let's review 그리고 deadline은 금요일이에요.", unsure: ["금요일이에요"])
expect(transcriptText([flaggedLine]) == transcriptText([TranscriptLine(start: 1, speaker: "You", text: flaggedLine.text)]), "FR-2: unsure: the plain text, notes and Drive copy carry no flags")
let oldJSON = Data(#"{"start":1,"speaker":"You","text":"hi"}"#.utf8)
expect((try? JSONDecoder().decode(TranscriptLine.self, from: oldJSON))?.unsure == nil, "FR-2: unsure: a meeting saved before flags still loads")
expect(glossWords(flaggedLine, target: nil).filter(\.unsure).map(\.key) == ["금요일이에요"], "FR-2: unsure: the flagged word is found again when the line is shown, despite punctuation")

expect(glossWords(flaggedLine, target: .english).filter(\.foreign).map(\.key) == ["그리고", "deadline은", "금요일이에요"], "FR-3: gloss: with English as the target, Korean words are the ones glossed")
expect(glossWords(flaggedLine, target: .korean).filter(\.foreign).map(\.key) == ["let's", "review"], "FR-3: gloss: with Korean as the target, English words are the ones glossed")
expect(glossWords(TranscriptLine(start: 0, speaker: "You", text: "We meet at 10 on 2nd."), target: .english).allSatisfy { !$0.foreign }, "FR-3: gloss: an English line has nothing to gloss for an English target")
expect(glossKeys([flaggedLine, flaggedLine], target: .english) == ["그리고", "deadline은", "금요일이에요"], "FR-3: gloss: each foreign word is translated once")
expect(glossWords(flaggedLine, target: .english).map(\.text).joined(separator: " ") == flaggedLine.text, "FR-3: gloss: the words rebuild the line, so nothing is lost")

let aligned = alignGlosses("아이 = dear\n- 고마워요 = thank you\n아이 = kids\n주 요즘에 = these days\n일은 =\nnoise without a separator", words: ["아이", "고마워요", "아이", "일은", "요즘에", "봤지"])
expect(aligned == ["dear", "thank you", "kids", "", "", ""], "FR-3: line gloss: words match the model's answer in order, a repeated word takes its own meaning, and missing or empty ones stay blank")
expect(alignGlosses("보이네 = look at this very long meaning here", words: ["보이네"]) == ["look at this very"], "FR-3: line gloss: a long meaning is cut to four words so it fits above the word")
expect(alignGlosses("deadline = deadline", words: ["deadline"]) == [""], "FR-3: line gloss: a meaning equal to the word is not shown")
expect(foreignWords(flaggedLine, target: .english).map(\.key) == ["그리고", "deadline은", "금요일이에요"], "FR-3: line gloss: the words to gloss are the foreign ones, in order")

expect(alignGlosses("1. 아 = particle\n2. 먹었어 = ate\n3. 그 = (grammatical marker)\n4. 밥 = rice", words: ["아", "먹었어", "그", "밥"]) == ["", "ate", "", "rice"], "FR-3: line gloss: numbered answers parse, and a gloss that only names a particle or ending is dropped")
expect(alignGlosses("1. 아픈데 = ill. Present.\n2. 밥 = rice (noun)", words: ["아픈데", "밥"]) == ["ill", "rice"], "FR-3: line gloss: a meaning stops at its first full stop or bracket")
expect(alignGlosses("1. ah = wow\n2. 먹었어 = ate\n3. 그 = pronoun\n4. 밥 = noun phrase", words: ["아", "먹었어", "그", "밥"]) == ["wow", "ate", "", ""], "FR-3: line gloss: an answer is matched by its number, and a grammar label is not a gloss")
expect(alignGlosses("1. 은 = -\n2. 밥 = rice\n3. 2 = 2", words: ["은", "밥", "x"]) == ["", "rice", ""], "FR-3: line gloss: a dash or a meaning with no letters is no gloss")
expect(alignGlosses("1. 그래 - yes\n2. 은 - -\n3. 고기도: meat too", words: ["그래", "은", "고기도"]) == ["yes", "", "meat too"], "FR-3: line gloss: the model may separate a word from its meaning with a dash or a colon")
expect(alignGlosses("1. 아픈데 = sick - it\n2. 섞어서 = it\n3. 아 = ah\n4. 볶아서 = stir-fry", words: ["아픈데", "섞어서", "아", "볶아서"]) == ["sick", "", "", "stir-fry"], "FR-3: line gloss: a function word or an interjection is no gloss, and a note after a dash is cut")

print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
