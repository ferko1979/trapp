import SwiftUI

// E1 + M8 (VEDELEM-ATNEZES-2026-12-06): safety notice (first launch + map button) and the
// location rationale shown BEFORE the system When-In-Use prompt.

/// "Play safely": traffic, private property, never while driving, don't meet strangers.
struct SafetyNoticeView: View {
    var buttonTitle: String = T("action_got_it_continue")
    let onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 56)).foregroundStyle(Radar.gold)
                    .accessibilityHidden(true)
                Text(T("safety_tips_title")).font(.title2.bold()).foregroundStyle(Radar.text)
                    .multilineTextAlignment(.center)
                Text(T("safety_tips_msg")).font(.body).foregroundStyle(Radar.textSec)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(buttonTitle, action: onClose).buttonStyle(RadarButtonStyle())
            }
            .padding(28)
        }
        .radarBackground()
    }
}

/// Why the app needs the location, what others see and what they don't (M8). "Continue" →
/// LocationService.rationaleAccepted() → the system prompt.
struct LocationRationaleView: View {
    let onContinue: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "location.circle.fill")
                    .font(.system(size: 56)).foregroundStyle(Radar.accent)
                    .accessibilityHidden(true)
                Text(T("safety_loc_title")).font(.title2.bold()).foregroundStyle(Radar.text)
                    .multilineTextAlignment(.center)
                Text(T("ios_location_rationale_text")).font(.body).foregroundStyle(Radar.textSec)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(T("action_continue"), action: onContinue).buttonStyle(RadarButtonStyle())
            }
            .padding(28)
        }
        .radarBackground()
    }
}

/// First run on the map: the safety notice once, then (if iOS has not asked yet) the location
/// rationale. Not dismissable by swipe; each page has its own button.
struct FirstRunSafetySheet: View {
    @ObservedObject var location: LocationService
    @Binding var safetySeen: Bool

    var body: some View {
        Group {
            if !safetySeen {
                SafetyNoticeView { safetySeen = true }
            } else {
                LocationRationaleView { location.rationaleAccepted() }
            }
        }
        .interactiveDismissDisabled()
    }
}
