import Foundation

public struct LaneSettings: Equatable, Sendable {
    public var record: Bool
    public var video: Bool

    public init(record: Bool, video: Bool) {
        self.record = record
        self.video = video
    }
}

public enum LaneSwitch: String, Sendable { case record, video }

public extension CallApp {
    static let lanes: [CallApp] = [.manual, .zoom, .meet, .whatsapp]

    var defaultLane: LaneSettings {
        switch self {
        case .zoom, .meet, .manual: LaneSettings(record: true, video: false)
        case .whatsapp: LaneSettings(record: true, video: true)
        }
    }

    var menuName: String {
        switch self {
        case .zoom: "Zoom"
        case .meet: "Google Meet"
        case .whatsapp: "WhatsApp"
        case .manual: "Local"
        }
    }

    var laneID: String {
        switch self {
        case .zoom: "zoom"
        case .meet: "meet"
        case .whatsapp: "whatsapp"
        case .manual: "manual"
        }
    }
}

public func laneKey(_ app: CallApp, _ setting: LaneSwitch) -> String { "lane.\(app.laneID).\(setting.rawValue)" }

public func laneSettings(_ app: CallApp, stored: (String) -> Bool?) -> LaneSettings {
    let defaults = app.defaultLane
    return LaneSettings(
        record: stored(laneKey(app, .record)) ?? defaults.record,
        video: stored(laneKey(app, .video)) ?? defaults.video
    )
}

public func videoSize(width: Double, height: Double, maxWidth: Double = 1920) -> (Int, Int) {
    let scale = width > maxWidth ? maxWidth / width : 1
    let even = { (v: Double) in max(2, Int((v * scale).rounded()) / 2 * 2) }
    return (even(width), even(height))
}
