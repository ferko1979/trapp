import SwiftUI
import GoogleSignIn

@main
struct TrAppApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var session = Session.shared
    @StateObject private var l10n = L10n.shared
    @StateObject private var legal = LegalGate.shared
    @StateObject private var store = StoreService.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(l10n)
                .environmentObject(legal)
                .environmentObject(store)
                // Re-render every text after an in-app language change.
                .id(l10n.language)
                .environment(\.locale, l10n.locale)
                .environment(\.layoutDirection, l10n.isRTL ? .rightToLeft : .leftToRight)
                .preferredColorScheme(.dark)
                .tint(Radar.accent)
                .toastHost()
                .onOpenURL { url in
                    if GIDSignIn.sharedInstance.handle(url) { return }
                    if DeepLinks.shared.handle(url: url) { return }
                    session.handle(url: url)
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    guard let url = activity.webpageURL else { return }
                    if DeepLinks.shared.handle(url: url) { return }
                    session.handle(url: url)
                }
                .task {
                    session.start()
                    store.start()
                }
        }
    }
}
