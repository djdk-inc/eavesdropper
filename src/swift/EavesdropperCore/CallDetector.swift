import Foundation

public struct AudioProcess: Equatable, Sendable {
    public let objectID: UInt32
    public let pid: Int32
    public let bundleID: String
    public let isRunningInput: Bool
    public let isRunningOutput: Bool

    public init(objectID: UInt32, pid: Int32, bundleID: String, isRunningInput: Bool, isRunningOutput: Bool) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
    }

    var isActive: Bool { isRunningInput || isRunningOutput }
}

public enum Browser: String, CaseIterable, Sendable {
    case chrome, arc, edge, brave, safari

    public var appBundleID: String {
        switch self {
        case .chrome: "com.google.Chrome"
        case .arc: "company.thebrowser.Browser"
        case .edge: "com.microsoft.edgemac"
        case .brave: "com.brave.Browser"
        case .safari: "com.apple.Safari"
        }
    }

    var audioBundlePrefixes: [String] {
        switch self {
        case .safari: ["com.apple.Safari", "com.apple.WebKit"]
        default: [appBundleID]
        }
    }

    func owns(_ process: AudioProcess) -> Bool {
        audioBundlePrefixes.contains { process.bundleID.hasPrefix($0) }
    }
}

public enum CallApp: String, Codable, Sendable {
    case zoom = "Zoom"
    case meet = "Google Meet"
    case whatsapp = "WhatsApp"
    case manual = "Manual recording"
}

public struct Call: Equatable, Sendable {
    public let app: CallApp
    public let processObjectIDs: [UInt32]
    public let meetingURL: URL?

    public init(app: CallApp, processObjectIDs: [UInt32], meetingURL: URL? = nil) {
        self.app = app
        self.processObjectIDs = processObjectIDs
        self.meetingURL = meetingURL
    }
}

let zoomBundlePrefix = "us.zoom"
let whatsAppBundlePrefixes = ["net.whatsapp.WhatsApp", "desktop.WhatsApp"]

func isWhatsApp(_ process: AudioProcess) -> Bool {
    whatsAppBundlePrefixes.contains { process.bundleID.hasPrefix($0) }
}

public func isMeetRoom(_ url: URL) -> Bool {
    guard url.host == "meet.google.com" else { return false }
    let segments = url.pathComponents.filter { $0 != "/" }
    guard let code = segments.first, segments.count == 1 else { return false }
    let parts = code.split(separator: "-", omittingEmptySubsequences: false)
    return parts.map(\.count) == [3, 4, 3]
        && parts.allSatisfy { $0.allSatisfy { $0.isASCII && $0.isLowercase } }
}

public func isZoomWebMeeting(_ url: URL) -> Bool {
    guard let host = url.host, host == "zoom.us" || host.hasSuffix(".zoom.us") else { return false }
    let segments = url.pathComponents.filter { $0 != "/" }
    return segments.first == "wc" && segments.count >= 2
}

public func meetingKey(_ url: URL) -> String? {
    if isMeetRoom(url) { return url.pathComponents.last }
    guard let host = url.host, host == "zoom.us" || host.hasSuffix(".zoom.us") else { return nil }
    let segments = url.pathComponents.filter { $0 != "/" }
    let isNumber = { (s: String) in s.count >= 9 && s.allSatisfy(\.isASCII) && s.allSatisfy(\.isNumber) }
    guard let first = segments.first, ["j", "s", "w", "wc"].contains(first) else { return nil }
    return segments.dropFirst().prefix(2).first(where: isNumber)
}

public func meeting(at url: URL) -> CallApp? {
    if isMeetRoom(url) { return .meet }
    if isZoomWebMeeting(url) { return .zoom }
    return nil
}

public func detectCall(processes: [AudioProcess], tabURLs: (Browser) -> [URL], prefer: CallApp? = nil,
                       recording: (CallApp) -> Bool = { _ in true }) -> Call? {
    if let prefer, let kept = detectCall(processes: processes, tabURLs: tabURLs, recording: { $0 == prefer && recording($0) }) {
        return kept
    }
    let active = processes.filter(\.isActive)

    let zoom = active.filter { $0.bundleID.hasPrefix(zoomBundlePrefix) }
    if !zoom.isEmpty, recording(.zoom) {
        return Call(app: .zoom, processObjectIDs: processes.filter { $0.bundleID.hasPrefix(zoomBundlePrefix) }.map(\.objectID))
    }

    if recording(.meet) || recording(.zoom) {
        for browser in Browser.allCases where active.contains(where: browser.owns) {
            let meetings = tabURLs(browser).compactMap { url in meeting(at: url).map { (app: $0, url: url) } }
            if let found = meetings.first(where: { recording($0.app) }) {
                return Call(app: found.app, processObjectIDs: processes.filter(browser.owns).map(\.objectID), meetingURL: found.url)
            }
        }
    }

    let whatsApp = processes.filter(isWhatsApp)
    if recording(.whatsapp), whatsApp.contains(where: \.isRunningInput), whatsApp.contains(where: \.isRunningOutput) {
        return Call(app: .whatsapp, processObjectIDs: whatsApp.map(\.objectID))
    }
    return nil
}

public func capturedApps(for call: Call, processes: [AudioProcess]) -> [String]? {
    guard call.app != .manual else { return [] }
    let owners = processes.filter { call.processObjectIDs.contains($0.objectID) }.compactMap { process -> String? in
        if let browser = Browser.allCases.first(where: { $0.owns(process) }) { return browser.appBundleID }
        if process.bundleID.hasPrefix(zoomBundlePrefix) { return zoomBundlePrefix }
        return whatsAppBundlePrefixes.first { process.bundleID.hasPrefix($0) }
    }
    return owners.isEmpty ? nil : Array(Set(owners)).sorted()
}

public struct CallDebouncer {
    public private(set) var current: Call?
    private var candidate: CallApp?
    private var hits = 0
    private var misses = 0
    let startAfter: Int
    let stopAfter: Int

    public init(startAfter: Int = 2, stopAfter: Int = 5) {
        self.startAfter = startAfter
        self.stopAfter = stopAfter
    }

    public enum Change: Equatable { case started(Call), ended(Call) }

    public mutating func observe(_ call: Call?) -> Change? {
        if let ongoing = current {
            if call?.app == ongoing.app {
                misses = 0
                return nil
            }
            misses += 1
            guard misses >= stopAfter else { return nil }
            current = nil
            candidate = nil
            hits = 0
            return .ended(ongoing)
        }
        guard let call else {
            candidate = nil
            hits = 0
            return nil
        }
        hits = call.app == candidate ? hits + 1 : 1
        candidate = call.app
        guard hits >= startAfter else { return nil }
        current = call
        misses = 0
        hits = 0
        return .started(call)
    }
}
