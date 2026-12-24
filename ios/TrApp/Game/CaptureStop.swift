import SwiftUI

/// Enforced stop after a capture (2026-12-23, port of Android CaptureStop.kt). While
/// game_settings/global.captureStop.enabled is on, the server refuses new placements until
/// `placementBlockedUntilEpochMs`; without that field (switched off / older server) nothing here is ever shown.
enum CaptureStop {
    /// `details.reason` of the refused startTrapPlacement; `details.untilEpochMs` tells the end.
    static let reason = "capture_stop"

    static func secondsLeft(_ until: Date?, now: Date = Date()) -> Int {
        guard let until else { return 0 }
        return max(0, Int(until.timeIntervalSince(now).rounded(.up)))
    }

    /// "You were caught – you can place traps again in 3 h 12 min"
    static func text(secondsLeft: Int) -> String {
        T("capture_stop_banner", durationText(max(1, secondsLeft)))
    }
}

/// Seconds → short readable text with at most two units: "45 s", "12 min", "3 h 45 min", "1 d 21 h".
func durationText(_ seconds: Int) -> String {
    let s = max(0, seconds)
    func two(_ big: String, _ bigN: Int, _ small: String, _ smallN: Int) -> String {
        smallN > 0 ? T(big, bigN) + " " + T(small, smallN) : T(big, bigN)
    }
    if s >= 86_400 { return two("dur_d", s / 86_400, "dur_h", s % 86_400 / 3600) }
    if s >= 3600 { return two("dur_h", s / 3600, "dur_m", s % 3600 / 60) }
    if s >= 60 { return two("dur_m", s / 60, "dur_s", s % 60) }
    return T("dur_s", s)
}

struct CaptureStopBanner: View {
    let secondsLeft: Int

    var body: some View {
        Label {
            Text(CaptureStop.text(secondsLeft: secondsLeft)).font(.subheadline.weight(.semibold))
        } icon: {
            Image(systemName: "lock.fill")
        }
        .foregroundStyle(Radar.gold)
    }
}
