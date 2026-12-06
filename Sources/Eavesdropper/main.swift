import AppKit
import AVFoundation
import EavesdropperCore
import FluidAudio
import SwiftUI

func log(_ message: String) {
    FileHandle.standardError.write(Data("[eavesdropper] \(message)\n".utf8))
}

/// Inside the App Sandbox the home folder is the app's container
/// (~/Library/Containers/com.djdk.eavesdropper/Data), so recordings never leave it.
let store = MeetingStore(root: FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Recordings/Eavesdropper", isDirectory: true))

/// A lane's switches as the user set them in the menu, else its defaults (Zoom and Meet off, WhatsApp sound and video).
func lane(_ app: CallApp) -> LaneSettings {
    laneSettings(app) { UserDefaults.standard.object(forKey: $0) as? Bool }
}

/// The apps to film for a call starting now, or nil when its lane's video is off.
func filmedApps(for call: Call) -> [String]? {
    lane(call.app).video ? capturedApps(for: call, processes: audioProcesses()) : nil
}

/// The URL of the call: the meeting tab for browser calls; for the Zoom app, the
/// zoom.us/j/<id> tab the calendar link opened before handing off to the app.
func meetingURL(for call: Call) -> URL? {
    if let url = call.meetingURL { return url }
    guard call.app == .zoom else { return nil }
    return Browser.allCases.lazy.flatMap(openTabURLs).first { meetingKey($0) != nil && $0.host?.hasSuffix("zoom.us") == true }
}

/// Fills in the invite (if one matches) for a meeting that just started.
func attachCalendarEvent(to meeting: Meeting) async -> Meeting {
    var meeting = meeting
    let key = meeting.meetingURL.flatMap(URL.init(string:)).flatMap(meetingKey)
    meeting.event = findEvent(in: await calendarEvents(), app: meeting.app, meetingKey: key, at: meeting.startedAt)
    log("title: \(meeting.title)")
    return meeting
}

/// Transcribes both sides of a finished meeting into one interleaved transcript.
func transcribeMeeting(_ meeting: Meeting) async -> Meeting {
    var meeting = meeting
    let folder = store.folder(for: meeting.id)
    do {
        async let you = transcribe(recordingFile(folder, "mic"), speaker: "You")
        async let others = transcribeCall(recordingFile(folder, "call"))
        meeting.transcript = mergeTranscripts(you: try await you, others: try await others)
        meeting.status = .done
        for side in ["mic", "call"] {
            do { try compressRecording(folder, side) } catch { log("kept \(side).caf uncompressed: \(error)") }
        }
    } catch {
        meeting.status = .failed
        meeting.error = "\(error)"
    }
    do { try await finishVideo(folder) } catch { log("kept screen.mov unmerged: \(error)") }
    log("transcript: \(meeting.transcript.count) lines, \(meeting.status.rawValue)")
    return meeting
}

/// Meetings a quit, crash or update interrupted: marks them ended (at their last audio write) and
/// transcribes them. `current` is the meeting being recorded right now, if any.
func recoverUnfinished(except current: String?) async {
    for var meeting in unfinishedMeetings(store.all(), except: current) {
        log("recovering \(meeting.id) (was \(meeting.status.rawValue))")
        meeting.endedAt = meeting.endedAt ?? lastWritten(store.folder(for: meeting.id)) ?? meeting.startedAt
        meeting.status = .transcribing
        try? store.save(meeting)
        let result = await transcribeMeeting(meeting)
        try? store.update(meeting.id) {
            $0.endedAt = meeting.endedAt
            $0.transcript = result.transcript
            $0.status = result.status
            $0.error = result.error
        }
        await finishMeeting(meeting.id)
    }
}

// MARK: - Command-line modes for checking pieces on their own

let args = CommandLine.arguments
claimOwnPermissions(args)

/// `--mic-helper <folder> <origin host time>`: the voice-processed mic of a WhatsApp call (MicHelper), run by the
/// recorder in its own process; prints "ready" once recording and stops on SIGTERM.
if let i = args.firstIndex(of: "--mic-helper"), i + 2 < args.count, let origin = UInt64(args[i + 2]) {
    let mic = try MicRecorder(folder: URL(fileURLWithPath: args[i + 1]), origin: origin, voiceProcessing: true)
    print("ready")
    fflush(stdout)
    signal(SIGTERM, SIG_IGN)
    let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    stop.setEventHandler {
        mic.stop()
        exit(0)
    }
    stop.resume()
    RunLoop.main.run()
}

/// `--recover`: finish every interrupted meeting and print the outcome.
if args.contains("--recover") {
    Task {
        let before = unfinishedMeetings(store.all(), except: nil).map(\.id)
        await recoverUnfinished(except: nil)
        for meeting in store.all() where before.contains(meeting.id) {
            print("\(meeting.id): \(meeting.status.rawValue), \(meeting.transcript.count) lines\(meeting.error.map { " (\($0))" } ?? "")")
        }
        exit(0)
    }
    RunLoop.main.run()
}


/// `--probe`: print what the detector sees right now.
if args.contains("--probe") {
    for p in audioProcesses() where p.isRunningInput || p.isRunningOutput {
        print("audio  pid=\(p.pid) \(p.bundleID) input=\(p.isRunningInput) output=\(p.isRunningOutput)")
    }
    for browser in Browser.allCases {
        for url in openTabURLs(browser) where meetingKey(url) != nil {
            print("tab    \(browser.rawValue) \(url.host ?? "")\(url.path)")
        }
    }
    for app in CallApp.lanes {
        let settings = lane(app)
        print("lane   \(app.rawValue) record=\(settings.record) video=\(settings.video)")
    }
    let call = detectCall(processes: audioProcesses(), tabURLs: openTabURLs) { lane($0).record }
    if let call { print("film   \(lane(call.app).video ? capturedApps(for: call, processes: audioProcesses()).joined(separator: ", ") : "off")") }
    print("call   \(call.map { "\($0.app.rawValue) (\($0.processObjectIDs.count) audio processes)" } ?? "none")")
    exit(0)
}

/// `--version`: print the stamped version.
if args.contains("--version") {
    print("Eavesdropper \(versionDescription)")
    exit(0)
}

/// `--network-selftest`: try to reach the internet by name and by raw IP; inside the App Sandbox both must fail.
if args.contains("--network-selftest") {
    Task {
        var reachable = false
        for target in ["https://example.com", "https://1.1.1.1"] {
            do {
                let (_, response) = try await URLSession.shared.data(from: URL(string: target)!)
                print("REACHABLE \(target) (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)): isolation is broken")
                reachable = true
            } catch {
                print("blocked   \(target): \(error.localizedDescription)")
            }
        }
        exit(reachable ? 1 : 0)
    }
    RunLoop.main.run()
}

/// `--transcribe <audio file | -> [--speakers]`: print the on-device transcript of a file,
/// labeled by voice with `--speakers` (as the call side of a meeting is). `-` reads the audio
/// from stdin, since the sandboxed app can't open files outside its container.
if let i = args.firstIndex(of: "--transcribe"), i + 1 < args.count {
    Task {
        do {
            var file = URL(fileURLWithPath: args[i + 1])
            if args[i + 1] == "-" {
                file = FileManager.default.temporaryDirectory.appendingPathComponent("stdin-\(UUID().uuidString).m4a")
                try FileHandle.standardInput.readDataToEndOfFile().write(to: file)
            }
            guard FileManager.default.fileExists(atPath: file.path) else {
                print("file not found: \(file.path)")
                exit(1)
            }
            let lines = args.contains("--speakers") ? try await transcribeCall(file) : try await transcribe(file, speaker: "Speaker")
            print(transcriptText(lines))
            exit(0)
        } catch {
            print("transcription failed: \(error)")
            exit(1)
        }
    }
    RunLoop.main.run()
}

/// `--summarize`: read a meeting.json on stdin and print its on-device summary.
if args.contains("--summarize") {
    Task {
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let meeting = try decoder.decode(Meeting.self, from: FileHandle.standardInput.readDataToEndOfFile())
            let started = Date()
            let summary = try await summarize(meeting)
            print(summary.text)
            log(String(format: "summarized %d lines in %.1f s", meeting.transcript.count, Date().timeIntervalSince(started)))
            exit(0)
        } catch {
            print("summary failed: \(error)")
            exit(1)
        }
    }
    RunLoop.main.run()
}

/// `--render [meeting id]`: write a PNG of the newest (or given) meeting's page to stdout, as the
/// window shows it in dark mode. For checking the layout and README screenshots.
if let i = args.firstIndex(of: "--render") {
    MainActor.assumeIsolated {
        let list = MeetingList(store: store)
        let wanted = i + 1 < args.count ? args[i + 1] : nil
        guard let meeting = list.meetings.first(where: { wanted == nil || $0.id.hasPrefix(wanted!) }) else {
            FileHandle.standardError.write(Data("no meeting\n".utf8))
            exit(1)
        }
        let view = MeetingDetail(meeting: meeting, list: list).page
            .frame(width: 900)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("render failed\n".utf8))
            exit(1)
        }
        FileHandle.standardOutput.write(png)
        exit(0)
    }
}

/// Local control of the running app, for scripted tests: the same Start/Stop Listening as the menu.
/// Distributed notifications reach only processes on this Mac (a web page can't send one, unlike a URL scheme).
let startListeningNotification = Notification.Name("com.djdk.eavesdropper.start-listening")
let stopListeningNotification = Notification.Name("com.djdk.eavesdropper.stop-listening")

/// `--control start|stop`: tell the running app to start or stop listening, as the menu item does.
if let i = args.firstIndex(of: "--control"), i + 1 < args.count {
    let names = ["start": startListeningNotification, "stop": stopListeningNotification]
    guard let name = names[args[i + 1]] else { print("usage: --control start|stop"); exit(2) }
    DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}

/// `--listen-for <seconds> [--video]`: what Start Listening does, headless: record everything the Mac plays plus
/// the mic (and with `--video`, the screen) for that long, then transcribe, save the meeting, and print its id and transcript.
if let i = args.firstIndex(of: "--listen-for"), i + 1 < args.count, let seconds = Double(args[i + 1]) {
    let now = Date()
    let id = "\(now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))) \(CallApp.manual.rawValue)"
    var meeting = Meeting(id: id, app: .manual, startedAt: now, meetingURL: nil)
    try store.save(meeting)
    let recorder = try CallRecorder(call: Call(app: .manual, processObjectIDs: []), folder: store.folder(for: id),
                                    video: args.contains("--video") ? [] : nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        recorder.stop()
        meeting.endedAt = Date()
        Task {
            await recorder.videoWritten?.value
            meeting = await transcribeMeeting(meeting)
            try? store.save(meeting)
            await finishMeeting(id)
            meeting = store.load(id) ?? meeting
            print("meeting \(id) (\(meeting.status.rawValue))\(videoFile(store.folder(for: id)).map { ", video \($0.lastPathComponent)" } ?? "")")
            print(transcriptText(meeting.transcript))
            exit(meeting.status == .done ? 0 : 1)
        }
    }
    RunLoop.main.run()
}

/// `--record <pid> <seconds> <folder> [--video] [--vp]`: record one process's sound plus the mic, as during a call,
/// and print each side's length and loudness; `--video` films that app's windows too, `--vp` uses voice processing.
if let i = args.firstIndex(of: "--record"), i + 3 < args.count, let pid = Int32(args[i + 1]), let seconds = Double(args[i + 2]) {
    let ids = audioProcesses().filter { $0.pid == pid }.map(\.objectID)
    guard !ids.isEmpty else { print("pid \(pid) has no audio"); exit(1) }
    let call = Call(app: .zoom, processObjectIDs: ids)
    let owner = audioProcesses().first { $0.pid == pid }.map { [$0.bundleID] } ?? []
    let recorder = try CallRecorder(call: call, folder: URL(fileURLWithPath: args[i + 3]), video: args.contains("--video") ? owner : nil,
                                    voiceProcessing: args.contains("--vp"))
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        recorder.stop()
        Task {
            await recorder.videoWritten?.value
            print("recorded to \(recorder.folder.path)")
            for side in ["mic", "call"] {
                let file = recordingFile(recorder.folder, side)
                let length = (try? AVAudioFile(forReading: file)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0
                print("\(side)   \(String(format: "%.1f", length)) s, \(loudness(file).map { String(format: "%.0f dB", $0) } ?? "?")")
            }
            exit(0)
        }
    }
    RunLoop.main.run()
}

/// `--finish <meeting id prefix | newest>`: what happens after every call, again: notes, full audio, notes.md,
/// and the Google Drive copy (for meetings saved before this ran automatically, and for tests).
if let i = args.firstIndex(of: "--finish"), i + 1 < args.count {
    Task {
        let wanted = args[i + 1]
        guard let meeting = store.all().first(where: { wanted == "newest" || $0.id.hasPrefix(wanted) }) else { print("no meeting \(wanted)"); exit(1) }
        await finishMeeting(meeting.id)
        print("finished \(meeting.id)\(store.load(meeting.id)?.drivePath.map { " → \($0)" } ?? "")")
        exit(0)
    }
    RunLoop.main.run()
}

/// `--delete <meeting id>`: moves a meeting's folder, and its Google Drive copy, to the Trash.
if let i = args.firstIndex(of: "--delete"), i + 1 < args.count {
    guard let meeting = store.load(args[i + 1]) else { print("no meeting \(args[i + 1])"); exit(1) }
    for folder in [store.folder(for: meeting.id)] + (meeting.drivePath.map { [URL(fileURLWithPath: $0)] } ?? []) {
        do { try FileManager.default.trashItem(at: folder, resultingItemURL: nil); print("trashed \(folder.path)") } catch {
            print("could not trash \(folder.path): \(error.localizedDescription)")
        }
    }
    exit(0)
}

/// `--lane <zoom|meet|whatsapp|manual> <record|video> <on|off|default>`: flip a lane's switch, as the menu does
/// (the running app sees it on its next poll), and print what it was before, for scripts to put it back.
if let i = args.firstIndex(of: "--lane"), i + 3 < args.count {
    guard let app = CallApp.lanes.first(where: { $0.laneID == args[i + 1] }), let which = LaneSwitch(rawValue: args[i + 2]),
          ["on", "off", "default"].contains(args[i + 3]) else {
        print("usage: --lane zoom|meet|whatsapp|manual record|video on|off|default"); exit(2)
    }
    let key = laneKey(app, which)
    let before = (UserDefaults.standard.object(forKey: key) as? Bool).map { $0 ? "on" : "off" } ?? "default"
    switch args[i + 3] {
    case "default": UserDefaults.standard.removeObject(forKey: key)
    case let value: UserDefaults.standard.set(value == "on", forKey: key)
    }
    UserDefaults.standard.synchronize()
    print("\(key) was \(before), now \(args[i + 3])")
    exit(0)
}

/// `--mic-probe <seconds> [--vp]`: the default input device and the mic's loudness once a second, as the recorder
/// would capture it (`--vp`: with Apple voice processing on), to check capture while another app holds the mic.
if let i = args.firstIndex(of: "--mic-probe"), i + 1 < args.count, let seconds = Int(args[i + 1]) {
    let engine = AVAudioEngine()
    if args.contains("--vp") { try engine.inputNode.setVoiceProcessingEnabled(true) }
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    let device = audioProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, default: AudioObjectID(kAudioObjectUnknown))
    print("input  \(audioStringProperty(device, kAudioObjectPropertyName) ?? "?") \(format)")
    let lock = NSLock()
    let channels = Int(format.channelCount)
    nonisolated(unsafe) var squares = [Double](repeating: 0, count: channels)
    nonisolated(unsafe) var frames = 0
    input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
        guard let data = buffer.floatChannelData else { return }
        var sums = [Double](repeating: 0, count: channels)
        for c in 0..<min(channels, Int(buffer.format.channelCount)) {
            for f in 0..<Int(buffer.frameLength) { sums[c] += Double(data[c][f] * data[c][f]) }
        }
        lock.lock(); for c in 0..<channels { squares[c] += sums[c] }; frames += Int(buffer.frameLength); lock.unlock()
    }
    try engine.start()
    for second in 1...seconds {
        Thread.sleep(forTimeInterval: 1)
        lock.lock()
        let levels = squares.map { frames > 0 && $0 > 0 ? String(format: "%.0f", 20 * log10(($0 / Double(frames)).squareRoot())) : "-inf" }
        let n = frames; squares = squares.map { _ in 0 }; frames = 0
        lock.unlock()
        print("mic    \(second)s \(n) frames, dB per channel: \(levels.joined(separator: " "))")
    }
    exit(0)
}

/// `--meetings`: every saved meeting, newest first, one `<id>\t<status>` line each. Scripts ask the app (this and
/// `--inspect`) instead of reading its container: macOS guards that as Eavesdropper's data, and would ask the
/// terminal or agent running the script for access to it.
if args.contains("--meetings") {
    for meeting in store.all() { print("\(meeting.id)\t\(meeting.status.rawValue)") }
    exit(0)
}

/// `--inspect <meeting id prefix | newest>`: one JSON line about a saved meeting's files, for scripted checks:
/// status, lines, each audio file's length and loudness (`<side>_db`, RMS; -999 for pure silence), the video's file, length and track counts, the folder's
/// `files`, the Google Drive copy's `drive_files`, and `meeting`, its meeting.json.
if let i = args.firstIndex(of: "--inspect"), i + 1 < args.count {
    Task {
        let wanted = args[i + 1]
        guard let meeting = store.all().first(where: { wanted == "newest" || $0.id.hasPrefix(wanted) }) else {
            print("{}")
            exit(1)
        }
        let folder = store.folder(for: meeting.id)
        var report: [String: Any] = ["id": meeting.id, "app": meeting.app.rawValue, "status": meeting.status.rawValue,
                                     "lines": meeting.transcript.count]
        for side in ["mic", "call", "audio"] {
            let file = recordingFile(folder, side)
            if FileManager.default.fileExists(atPath: file.path), let length = try? await AVURLAsset(url: file).load(.duration) {
                report["\(side)_s"] = length.seconds
                if let level = loudness(file) { report["\(side)_db"] = level.isFinite ? level : -999 } // JSON has no -inf
            }
        }
        report["files"] = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.sorted() ?? []
        if let drive = meeting.drivePath {
            report["drive_files"] = (try? FileManager.default.contentsOfDirectory(atPath: drive))?.sorted() ?? []
        }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("meeting.json")),
           let saved = try? JSONSerialization.jsonObject(with: data) {
            report["meeting"] = saved
        }
        if let video = videoFile(folder) {
            let asset = AVURLAsset(url: video)
            report["video_file"] = video.lastPathComponent
            report["video_s"] = (try? await asset.load(.duration))?.seconds ?? 0
            report["video_tracks"] = (try? await asset.loadTracks(withMediaType: .video))?.count ?? 0
            report["audio_tracks"] = (try? await asset.loadTracks(withMediaType: .audio))?.count ?? 0
        }
        let json = (try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])) ?? Data("{}".utf8)
        print(String(decoding: json, as: UTF8.self))
        exit(0)
    }
    RunLoop.main.run()
}

/// `--calendar [meeting URL]`: run the calendar helper and print which invite a call at that URL, now, would get.
if let i = args.firstIndex(of: "--calendar") {
    let url = i + 1 < args.count ? URL(string: args[i + 1]) : nil
    Task {
        let events = await calendarEvents()
        let app: CallApp = url.flatMap(EavesdropperCore.meeting(at:)) ?? (args.contains("--whatsapp") ? .whatsapp : .zoom)
        let event = findEvent(in: events, app: app, meetingKey: url.flatMap(meetingKey), at: Date())
        print("events \(events.count)")
        print("match  \(event.map { "\($0.title) | organizer=\($0.organizer ?? "-") | attendees=\($0.attendees.count)" } ?? "none (timestamp title)")")
        exit(0)
    }
    RunLoop.main.run()
}

// MARK: - Menu bar app

/// Polls for a Zoom, Meet or WhatsApp call in a lane that is on, records it (and films it, if that lane's
/// video is on) while it lasts, then transcribes it.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusLine = NSMenuItem(title: "Waiting for a call", action: nil, keyEquivalent: "")
    private let list = MeetingList(store: store)
    private var window: NSWindow?
    private var debouncer = CallDebouncer(startAfter: 4, stopAfter: 3) // 1 s polls: start ~4 s in, stop ~3 s after
    private var recorder: CallRecorder?
    private var meeting: Meeting?
    /// True while a recording started from the menu runs; call detection pauses until it's stopped.
    private var manual = false
    private let listenItem = NSMenuItem(title: "Start Listening", action: #selector(toggleListening), keyEquivalent: "l")
    private var terminationSignals: [DispatchSourceSignal] = []
    /// Per lane: the submenu, and its Record Calls and Record Video items.
    private var laneItems: [(app: CallApp, menu: NSMenuItem, record: NSMenuItem, video: NSMenuItem)] = []

    func applicationDidFinishLaunching(_: Notification) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(statusLine)
        menu.addItem(listenItem)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Lanes"))
        for app in CallApp.lanes {
            let item = NSMenuItem(title: app.rawValue, action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            let record = NSMenuItem(title: "Record Calls", action: #selector(toggleLane(_:)), keyEquivalent: "")
            record.representedObject = laneKey(app, .record)
            let video = NSMenuItem(title: app == .manual ? "Record Video When Listening" : "Record Video", action: #selector(toggleLane(_:)), keyEquivalent: "")
            video.representedObject = laneKey(app, .video)
            if app != .manual { submenu.addItem(record) }
            submenu.addItem(video)
            item.submenu = submenu
            menu.addItem(item)
            laneItems.append((app, item, record, video))
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Show Transcripts", action: #selector(showTranscripts), keyEquivalent: "t"))
        menu.addItem(.separator())
        let version = NSMenuItem(title: "Eavesdropper \(versionDescription)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(NSMenuItem(title: "Quit Eavesdropper", action: #selector(quit), keyEquivalent: "q"))
        statusItem.menu = menu
        render()

        AVCaptureDevice.requestAccess(for: .audio) { granted in log("microphone access: \(granted)") }
        // Asked at launch, not when a call starts: a filmed lane (WhatsApp by default) needs Screen Recording.
        if CallApp.lanes.contains(where: { lane($0).video }) && !CGPreflightScreenCaptureAccess() {
            log("screen recording access: \(CGRequestScreenCaptureAccess())")
        }

        // A normal kill (SIGTERM, as from an update or logout) saves the meeting before exiting;
        // the next launch transcribes it.
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { self.finishForQuit() }; exit(0) }
            source.resume()
            terminationSignals.append(source)
        }
        let control = DistributedNotificationCenter.default()
        control.addObserver(forName: startListeningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if !self.manual { self.toggleListening() } }
        }
        control.addObserver(forName: stopListeningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if self.manual { self.toggleListening() } }
        }
        Task { await recoverUnfinished(except: nil); list.reload() }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in Task { @MainActor in self.poll() } }
        log("watching for Zoom, Google Meet and WhatsApp calls; meetings go to \(store.root.path)")
    }

    private func poll() {
        guard !manual else { return render() }
        switch debouncer.observe(detectCall(processes: audioProcesses(), tabURLs: openTabURLs) { lane($0).record }) {
        case let .started(call)?: start(call)
        case .ended?: end()
        case nil: break
        }
        render()
    }

    private func start(_ call: Call) {
        let now = Date()
        let id = "\(now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))) \(call.app.rawValue)"
        let new = Meeting(id: id, app: call.app, startedAt: now, meetingURL: meetingURL(for: call)?.absoluteString)
        meeting = new
        save(new)
        log("\(call.app.rawValue) call started → \(store.folder(for: id).path)")
        do {
            recorder = try CallRecorder(call: call, folder: store.folder(for: id), video: filmedApps(for: call))
        } catch {
            log("could not start recording: \(error)")
        }
        Task {
            // May finish after the call has ended and been transcribed: update only the invite.
            let event = await attachCalendarEvent(to: new).event
            if meeting?.id == id { meeting?.event = event }
            update(id) { $0.event = event }
        }
    }

    private func end() {
        guard var finished = meeting else { return }
        let stopped = recorder
        stopped?.stop()
        recorder = nil
        meeting = nil
        finished.endedAt = Date()
        finished.status = .transcribing
        save(finished)
        log("\(finished.app.rawValue) call ended; transcribing")
        let id = finished.id
        Task {
            await stopped?.videoWritten?.value
            let result = await transcribeMeeting(finished)
            update(id) {
                $0.transcript = result.transcript
                $0.status = result.status
                $0.error = result.error
            }
            await finishMeeting(id)
            list.reload()
        }
    }

    /// Menu: starts recording everything the Mac plays plus the mic, or stops a recording started here.
    @objc private func toggleListening() {
        if manual {
            end()
            manual = false
            debouncer = CallDebouncer(startAfter: 4, stopAfter: 3)
        } else if meeting == nil {
            manual = true
            start(Call(app: .manual, processObjectIDs: []))
        }
        render()
    }

    /// Menu: flips one lane switch. Turning a lane's recording off mid-call ends that call's recording.
    @objc private func toggleLane(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let entry = laneItems.first(where: { laneKey($0.app, .record) == key || laneKey($0.app, .video) == key }) else { return }
        let current = lane(entry.app)
        let isVideo = key == laneKey(entry.app, .video)
        UserDefaults.standard.set(!(isVideo ? current.video : current.record), forKey: key)
        render()
    }

    private func update(_ id: String, _ change: (inout Meeting) -> Void) {
        do { try store.update(id, change) } catch { log("save failed: \(error)") }
        list.reload()
    }

    private func save(_ meeting: Meeting) {
        do { try store.save(meeting) } catch { log("save failed: \(error)") }
        list.reload()
    }

    private func render() {
        if let meeting {
            statusItem.button?.image = spyIcon(listening: true)
            statusLine.title = "Listening: \(meeting.title)"
        } else {
            statusItem.button?.image = spyIcon(listening: false)
            statusLine.title = "Waiting for a call"
        }
        for entry in laneItems {
            let settings = lane(entry.app)
            entry.record.state = settings.record ? .on : .off
            entry.video.state = settings.video ? .on : .off
            entry.video.isEnabled = settings.record
            let what = !settings.record ? "off" : settings.video ? "sound and video" : "sound only"
            entry.menu.title = "\(entry.app == .manual ? "Start Listening" : entry.app.rawValue): \(what)"
        }
        // A detected call stops on its own; only a manual recording has a Stop.
        listenItem.title = manual ? "Stop Listening" : "Start Listening"
        listenItem.isEnabled = manual || meeting == nil
    }

    @objc private func showTranscripts() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: TranscriptsView(list: list)))
            w.title = "Eavesdropper"
            w.setContentSize(NSSize(width: 900, height: 600))
            w.isReleasedWhenClosed = false
            window = w
        }
        list.reload()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Stops and saves the meeting in progress without transcribing (that resumes at next launch).
    private func finishForQuit() {
        guard var interrupted = meeting else { return }
        recorder?.stop()
        recorder?.waitForVideo(timeout: 3)
        recorder = nil
        meeting = nil
        manual = false
        interrupted.endedAt = Date()
        interrupted.status = .transcribing
        save(interrupted)
        log("saved \(interrupted.id) for transcription at next launch")
    }

    func applicationWillTerminate(_: Notification) { finishForQuit() }

    @objc private func quit() {
        finishForQuit()
        NSApp.terminate(nil)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
