import Foundation

/// What Eavesdropper does with one lane of calls: record it at all, and film the screen too.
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
    /// Every lane, in menu and window order. `.manual` is Start Listening, which is always recorded when asked.
    static let lanes: [CallApp] = [.zoom, .meet, .whatsapp, .manual]

    /// Zoom and Meet are off until switched on (interviews happen there; recording one by default could pass
    /// for cheating); WhatsApp records sound and video; Start Listening records sound when asked.
    var defaultLane: LaneSettings {
        switch self {
        case .zoom, .meet: LaneSettings(record: false, video: false)
        case .manual: LaneSettings(record: true, video: false)
        case .whatsapp: LaneSettings(record: true, video: true)
        }
    }

    /// Short name for settings keys.
    var laneID: String {
        switch self {
        case .zoom: "zoom"
        case .meet: "meet"
        case .whatsapp: "whatsapp"
        case .manual: "manual"
        }
    }
}

/// The settings key of one switch, e.g. "lane.whatsapp.video".
public func laneKey(_ app: CallApp, _ setting: LaneSwitch) -> String { "lane.\(app.laneID).\(setting.rawValue)" }

/// A lane's switches: what the user set (`stored`, by `laneKey`), else the lane's default.
/// Start Listening is always recorded; only its video switch applies.
public func laneSettings(_ app: CallApp, stored: (String) -> Bool?) -> LaneSettings {
    let defaults = app.defaultLane
    return LaneSettings(
        record: app == .manual ? true : stored(laneKey(app, .record)) ?? defaults.record,
        video: stored(laneKey(app, .video)) ?? defaults.video
    )
}

/// Pixel size of the screen video: the captured area scaled to at most `maxWidth` wide, aspect kept,
/// both sides even (video encoders need even sizes) and never zero.
public func videoSize(width: Double, height: Double, maxWidth: Double = 1920) -> (Int, Int) {
    let scale = width > maxWidth ? maxWidth / width : 1
    let even = { (v: Double) in max(2, Int((v * scale).rounded()) / 2 * 2) }
    return (even(width), even(height))
}
