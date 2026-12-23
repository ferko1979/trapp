import SwiftUI

/// Route switch (Android SplashActivity → Landing / Game) + legal gate cover + update prompts.
struct RootView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var legal: LegalGate
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            switch session.route {
            case .splash: SplashView()
            case .forceUpdate: ForceUpdateView()
            case .signedOut: LoginView()
            case .needsProfile: CompleteProfileView()
            case .needsAge: AgeConfirmView()
            case .ready: MainTabView()
            }
        }
        .fullScreenCover(isPresented: Binding(get: { session.route == .ready && !legal.pending.isEmpty },
                                              set: { _ in })) {
            LegalGateView()
                .environmentObject(legal)
                .environmentObject(session)
                .interactiveDismissDisabled()
        }
        .alert(T("app_name"), isPresented: Binding(get: { session.notice != nil },
                                                   set: { if !$0 { session.notice = nil } })) {
            Button(T("action_close"), role: .cancel) {}
        } message: { Text(session.notice ?? "") }
        .alert(T("app_name"), isPresented: $session.softUpdateAvailable) {
            Button(T("action_update_now")) { openURL(AppInfo.appStoreURL) }
            Button(T("action_later"), role: .cancel) {}
        } message: { Text(T("msg_update_available")) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, session.route == .ready { Task { await legal.check() } }
        }
    }
}

struct SplashView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image("Logo").resizable().scaledToFit().frame(width: 120, height: 120)
            ProgressView().tint(Radar.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .radarBackground()
    }
}

struct ForceUpdateView: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        VStack(spacing: 20) {
            Image("Logo").resizable().scaledToFit().frame(width: 96, height: 96)
            Text(T("ios_msg_update_required")).multilineTextAlignment(.center).foregroundStyle(Radar.text)
            Button(T("action_update_now")) { openURL(AppInfo.appStoreURL) }.buttonStyle(RadarButtonStyle())
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .radarBackground()
    }
}

/// Signed-in shell: map, inbox (unread badge), ranking, profile.
struct MainTabView: View {
    @StateObject private var badge = InboxBadgeModel()
    @StateObject private var game = GameViewModel()
    @ObservedObject private var links = DeepLinks.shared
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            GameMapView()
                .tabItem { Label(T("mh_tab_map"), systemImage: "map") }.tag(0)
            InboxView()
                .tabItem { Label(T("me_inbox"), systemImage: "tray") }.tag(1)
                .badge(badge.total)
            RankingView()
                .tabItem { Label(T("action_ranking"), systemImage: "trophy") }.tag(2)
            ProfileView()
                .tabItem { Label(T("me_profile"), systemImage: "person.crop.circle") }.tag(3)
        }
        .environmentObject(game)
        .environmentObject(badge)
        // A tapped news push opens the Inbox → News item (InboxView finishes the routing).
        .onChange(of: links.newsId) { _, id in if id != nil { tab = 1 } }
        // trap_nearby push → map.
        .onChange(of: links.mapRequest) { _, _ in tab = 0 }
        // season_result push → ranking (PT7).
        .onChange(of: links.rankingRequest) { _, on in if on { tab = 2; links.rankingRequest = false } }
        // Push / promo CTA, trapp://subscription?code=…, https://playtrapp.com/?code=…
        .sheet(item: $links.subscription) { link in
            NavigationStack {
                SubscriptionView(initialPackageId: link.packageId, initialCode: link.code)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(T("action_close")) { links.subscription = nil }
                        }
                    }
            }
            .environmentObject(game)
        }
        .onAppear {
            badge.start(); game.start()
            PromoManager.shared.start(game: game)
            if links.newsId != nil { tab = 1 }
            if links.rankingRequest { tab = 2; links.rankingRequest = false }
        }
        .onDisappear { badge.stop(); game.stop(); PromoManager.shared.stop() }
    }
}
