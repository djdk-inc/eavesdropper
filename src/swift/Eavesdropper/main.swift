import AppKit
import AVFoundation
import EavesdropperCore
import FluidAudio
import SwiftUI

func log(_ message: String) {
    FileHandle.standardError.write(Data("[eavesdropper] \(message)\n".utf8))
}

let store = MeetingStore(root: FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Recordings/Eavesdropper", isDirectory: true))

func lane(_ app: CallApp) -> LaneSettings {
    laneSettings(app) { UserDefaults.standard.object(forKey: $0) as? Bool }
}

func filmedApps(for call: Call) -> [String]? {
    lane(call.app).video ? capturedApps(for: call, processes: audioProcesses()) : nil
}

func meetingURL(for call: Call) -> URL? {
    if let url = call.meetingURL { return url }
    guard call.app == .zoom else { return nil }
    return Browser.allCases.lazy.flatMap(openTabURLs).first { meetingKey($0) != nil && $0.host?.hasSuffix("zoom.us") == true }
}

func attachCalendarEvent(to meeting: Meeting) async -> Meeting {
    var meeting = meeting
    let key = meeting.meetingURL.flatMap(URL.init(string:)).flatMap(meetingKey)
    meeting.event = findEvent(in: await calendarEvents(), app: meeting.app, meetingKey: key, at: meeting.startedAt)
    log("title: \(meeting.title)")
    return meeting
}

func transcribeMeeting(_ meeting: Meeting) async -> Meeting {
    var meeting = meeting
    let folder = store.folder(for: meeting.id)
    do {
        let you = try await transcribeIsolated(recordingFile(folder, "mic"), speaker: "You", speakers: false)
        let others = try await transcribeIsolated(recordingFile(folder, "call"), speaker: "Others", speakers: true)
        meeting.transcript = mergeTranscripts(you: you, others: others)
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

func meetingID(_ app: CallApp, at date: Date) -> String {
    "\(date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))) \(app.rawValue)"
}

func findMeeting(_ wanted: String) -> Meeting? {
    store.all().first { wanted == "newest" || $0.id.hasPrefix(wanted) }
}

func runAsync(_ body: @escaping @MainActor () async -> Int32) -> Never {
    Task { @MainActor in exit(await body()) }
    RunLoop.main.run()
    exit(0)
}

let args = CommandLine.arguments
claimOwnPermissions(args)

func argument(_ flag: String, _ offset: Int = 1) -> String? {
    args.firstIndex(of: flag).flatMap { $0 + offset < args.count ? args[$0 + offset] : nil }
}

if let folder = argument("--mic-helper"), let origin = argument("--mic-helper", 2).flatMap(UInt64.init) {
    let mic = try MicRecorder(folder: URL(fileURLWithPath: folder), origin: origin, voiceProcessing: true)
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

if args.contains("--recover") {
    runAsync {
        let before = unfinishedMeetings(store.all(), except: nil).map(\.id)
        await recoverUnfinished(except: nil)
        for meeting in store.all() where before.contains(meeting.id) {
            print("\(meeting.id): \(meeting.status.rawValue), \(meeting.transcript.count) lines\(meeting.error.map { " (\($0))" } ?? "")")
        }
        return 0
    }
}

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
    if let call { print("film   \(filmedApps(for: call)?.joined(separator: ", ") ?? "off")") }
    print("call   \(call.map { "\($0.app.rawValue) (\($0.processObjectIDs.count) audio processes)" } ?? "none")")
    exit(0)
}

if args.contains("--version") {
    print("Eavesdropper \(versionDescription)")
    exit(0)
}

if args.contains("--network-selftest") {
    runAsync {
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
        return reachable ? 1 : 0
    }
}

if let path = argument("--transcribe") {
    runAsync {
        do {
            var file = URL(fileURLWithPath: path)
            if path == "-" {
                file = FileManager.default.temporaryDirectory.appendingPathComponent("stdin-\(UUID().uuidString).m4a")
                try FileHandle.standardInput.readDataToEndOfFile().write(to: file)
            }
            guard FileManager.default.fileExists(atPath: file.path) else {
                print("file not found: \(file.path)")
                return 1
            }
            let label = argument("--as") ?? "Speaker"
            let lines = args.contains("--speakers") ? try await transcribeCall(file) : try await transcribe(file, speaker: label)
            if args.contains("--json") {
                print("EAVESDROPPER_JSON " + String(decoding: try JSONEncoder().encode(lines), as: UTF8.self))
            } else {
                print(transcriptText(lines))
            }
            return 0
        } catch {
            print("transcription failed: \(error)")
            return 1
        }
    }
}

if args.contains("--summarize") {
    runAsync {
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let meeting = try decoder.decode(Meeting.self, from: FileHandle.standardInput.readDataToEndOfFile())
            print(try await summarize(meeting).text)
            return 0
        } catch {
            print("summary failed: \(error)")
            return 1
        }
    }
}

let startListeningNotification = Notification.Name("com.djdk.eavesdropper.start-listening")
let stopListeningNotification = Notification.Name("com.djdk.eavesdropper.stop-listening")

if let command = argument("--control") {
    let names = ["start": startListeningNotification, "stop": stopListeningNotification]
    guard let name = names[command] else { print("usage: --control start|stop"); exit(2) }
    DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}

if let seconds = argument("--listen-for").flatMap(Double.init) {
    let now = Date()
    let id = meetingID(.manual, at: now)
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

if let wanted = argument("--finish") {
    runAsync {
        guard let meeting = findMeeting(wanted) else { print("no meeting \(wanted)"); return 1 }
        await finishMeeting(meeting.id)
        print("finished \(meeting.id)\(store.load(meeting.id)?.drivePath.map { " → \($0)" } ?? "")")
        return 0
    }
}

if let wanted = argument("--retranscribe") {
    runAsync {
        guard let meeting = findMeeting(wanted) else { print("no meeting \(wanted)"); return 1 }
        let result = await transcribeMeeting(meeting)
        guard result.status == .done else { print("failed: \(result.error ?? "unknown")"); return 1 }
        try? store.update(meeting.id) {
            $0.transcript = result.transcript
            $0.summary = nil
            $0.status = .done
            $0.error = nil
        }
        await finishMeeting(meeting.id)
        print("retranscribed \(meeting.id): \(result.transcript.count) lines")
        return 0
    }
}

if let wanted = argument("--delete") {
    guard let meeting = store.load(wanted) else { print("no meeting \(wanted)"); exit(1) }
    var failed = false
    for folder in [store.folder(for: meeting.id)] + (meeting.drivePath.map { [URL(fileURLWithPath: $0)] } ?? []) {
        do { try FileManager.default.trashItem(at: folder, resultingItemURL: nil); print("trashed \(folder.path)") } catch {
            print("could not trash \(folder.path): \(error.localizedDescription)")
            failed = true
        }
    }
    exit(failed ? 1 : 0)
}

if let laneID = argument("--lane"), let switchName = argument("--lane", 2), let value = argument("--lane", 3) {
    guard let app = CallApp.lanes.first(where: { $0.laneID == laneID }), let which = LaneSwitch(rawValue: switchName),
          ["on", "off", "default"].contains(value) else {
        print("usage: --lane zoom|meet|whatsapp|manual record|video on|off|default"); exit(2)
    }
    let key = laneKey(app, which)
    let before = (UserDefaults.standard.object(forKey: key) as? Bool).map { $0 ? "on" : "off" } ?? "default"
    if value == "default" { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(value == "on", forKey: key) }
    UserDefaults.standard.synchronize()
    print("\(key) was \(before), now \(value)")
    exit(0)
}

if args.contains("--meetings") {
    for meeting in store.all() { print("\(meeting.id)\t\(meeting.status.rawValue)") }
    exit(0)
}

if let wanted = argument("--inspect") {
    runAsync {
        guard let meeting = findMeeting(wanted) else {
            print("{}")
            return 1
        }
        let folder = store.folder(for: meeting.id)
        var report: [String: Any] = ["id": meeting.id, "app": meeting.app.rawValue, "status": meeting.status.rawValue,
                                     "lines": meeting.transcript.count]
        for side in ["mic", "call", "audio"] {
            let file = recordingFile(folder, side)
            if FileManager.default.fileExists(atPath: file.path), let length = try? await AVURLAsset(url: file).load(.duration) {
                report["\(side)_s"] = length.seconds
                if let level = loudness(file) { report["\(side)_db"] = level.isFinite ? level : -999 }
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
        return 0
    }
}

if let i = args.firstIndex(of: "--calendar") {
    let url = i + 1 < args.count ? URL(string: args[i + 1]) : nil
    runAsync {
        let events = await calendarEvents()
        let app: CallApp = url.flatMap(EavesdropperCore.meeting(at:)) ?? (args.contains("--whatsapp") ? .whatsapp : .zoom)
        let event = findEvent(in: events, app: app, meetingKey: url.flatMap(meetingKey), at: Date())
        print("events \(events.count)")
        print("match  \(event.map { "\($0.title) | organizer=\($0.organizer ?? "-") | attendees=\($0.attendees.count)" } ?? "none (timestamp title)")")
        return 0
    }
}

if let unknown = args.dropFirst().first(where: { $0.hasPrefix("--") }) {
    print("unknown or incomplete option \(unknown); the modes are listed in AGENTS.md")
    exit(2)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusLine = NSMenuItem(title: "Waiting for a call", action: nil, keyEquivalent: "")
    private let list = MeetingList(store: store)
    private var window: NSWindow?
    private var debouncer = CallDebouncer(startAfter: 4, stopAfter: 3)
    private var recorder: CallRecorder?
    private var meeting: Meeting?
    private var manual = false
    private let listenItem = NSMenuItem(title: "Start Recording", action: #selector(toggleListening), keyEquivalent: "l")
    private var terminationSignals: [DispatchSourceSignal] = []
    private var laneItems: [(app: CallApp, menu: NSMenuItem, record: NSMenuItem, video: NSMenuItem)] = []

    func applicationDidFinishLaunching(_: Notification) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let version = NSMenuItem(title: "Eavesdropper \(versionDescription)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(.separator())
        menu.addItem(statusLine)
        menu.addItem(listenItem)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Lanes"))
        for app in CallApp.lanes {
            let item = NSMenuItem(title: app.menuName, action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            let record = NSMenuItem(title: "Record Calls", action: #selector(toggleLane(_:)), keyEquivalent: "")
            record.representedObject = laneKey(app, .record)
            let video = NSMenuItem(title: "Record Video", action: #selector(toggleLane(_:)), keyEquivalent: "")
            video.representedObject = laneKey(app, .video)
            submenu.addItem(record)
            submenu.addItem(video)
            item.submenu = submenu
            menu.addItem(item)
            laneItems.append((app, item, record, video))
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Show Recordings", action: #selector(showTranscripts), keyEquivalent: "t"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Eavesdropper", action: #selector(quit), keyEquivalent: "q"))
        statusItem.menu = menu
        render()

        AVCaptureDevice.requestAccess(for: .audio) { granted in log("microphone access: \(granted)") }
        if CallApp.lanes.contains(where: { lane($0).video }) && !CGPreflightScreenCaptureAccess() {
            log("screen recording access: \(CGRequestScreenCaptureAccess())")
        }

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
        let call = detectCall(processes: audioProcesses(), tabURLs: openTabURLs, prefer: debouncer.current?.app) { lane($0).record }
        switch debouncer.observe(call) {
        case let .started(call)?: start(call)
        case .ended?: end()
        case nil: break
        }
        render()
    }

    private func start(_ call: Call) {
        let now = Date()
        let id = meetingID(call.app, at: now)
        let new = Meeting(id: id, app: call.app, startedAt: now, meetingURL: meetingURL(for: call)?.absoluteString)
        meeting = new
        save(new)
        log("\(call.app.rawValue) call started → \(store.folder(for: id).path)")
        do {
            recorder = try CallRecorder(call: call, folder: store.folder(for: id), video: filmedApps(for: call), audio: lane(call.app).record)
        } catch {
            log("could not start recording: \(error)")
        }
        Task {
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

    @objc private func toggleListening() {
        if manual {
            end()
            manual = false
            debouncer = CallDebouncer(startAfter: 4, stopAfter: 3)
        } else if meeting == nil, lane(.manual).record || lane(.manual).video {
            manual = true
            start(Call(app: .manual, processObjectIDs: []))
        }
        render()
    }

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
            statusLine.title = "Recording: \(meeting.title)"
        } else {
            statusItem.button?.image = spyIcon(listening: false)
            statusLine.title = "Waiting for a call"
        }
        for entry in laneItems {
            let settings = lane(entry.app)
            entry.record.state = settings.record ? .on : .off
            entry.video.state = settings.video ? .on : .off
            entry.video.isEnabled = entry.app == .manual || settings.record
        }
        let local = lane(.manual)
        listenItem.title = manual ? "Stop Recording" : "Start Recording"
        listenItem.isEnabled = manual || (meeting == nil && (local.record || local.video))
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
