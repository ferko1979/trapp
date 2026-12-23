import SwiftUI
import AuthenticationServices
import FirebaseAuth
import FirebaseFirestore

/// users/{uid} fields shown on the profile (Android ProfileEditActivity → UserData).
struct ProfileData {
    var displayName = "", username = "", photoUrl = "", birthDate = "", levelId = "free"
    var levelName = "", membershipName = ""
    var level = 0, trapsPlaced = 0, captureCount = 0, timesCaught = 0, score = 0, xp = 0
    var streak = 0, longestStreak = 0, totalDaysPlayed = 0
    var createdAt: Date?
    /// Push settings (Android news settings): the toggle shows "on" when the opt-out is not true.
    var newsPushOptOut = false, nearbyTrapPushOptOut = false
    /// Weekly summary push (AJANDEKKOD-KARACSONY §4, users.weeklyDigestOptOut).
    var weeklyDigestOptOut = false
    /// Marketing e-mails (users.newsletterOptIn), only via setNewsletterOptIn (verified e-mail needed).
    var newsletterOptIn = false

    init() {}
    init(_ d: [String: Any]) {
        displayName = d.str("displayName") ?? d.string("name")
        username = d.string("username"); photoUrl = d.string("photoUrl"); birthDate = d.string("birthDate")
        levelId = d.str("levelId") ?? "free"; levelName = d.string("levelName")
        level = d.int("level") ?? 0; trapsPlaced = d.int("trapsPlaced") ?? 0; captureCount = d.int("captureCount") ?? 0
        timesCaught = d.int("timesCaught") ?? 0; score = d.int("score") ?? 0; xp = d.int("xp") ?? 0
        streak = d.int("streak") ?? 0; longestStreak = d.int("longestStreak") ?? 0
        totalDaysPlayed = d.int("totalDaysPlayed") ?? 0; createdAt = d.date("createdAtEpochMs")
        newsPushOptOut = (d["newsPushOptOut"] as? Bool) == true
        nearbyTrapPushOptOut = (d["nearbyTrapPushOptOut"] as? Bool) == true
        weeklyDigestOptOut = (d["weeklyDigestOptOut"] as? Bool) == true
        newsletterOptIn = (d["newsletterOptIn"] as? Bool) == true
    }
}

enum UsernameCheck: Equatable { case unchanged, idle, checking, available, taken, error(String) }

struct ProfileView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var l10n: L10n
    @State private var data = ProfileData()
    @State private var name = ""
    @State private var username = ""
    @State private var check: UsernameCheck = .unchanged
    @State private var saving = false
    @State private var showLanguage = false
    @State private var showSafety = false
    @State private var legalDoc: String?
    @State private var showEmailChange = false
    @State private var newEmail = ""
    @State private var askDelete = false
    @State private var deleting = false
    @State private var askLogout = false
    @State private var soundOn = SoundPlayer.shared.isEnabled
    @StateObject private var referral = ReferralModel()
    @State private var seasonBadges: [Season.Badge] = []
    @ObservedObject private var share = ShareModel.shared

    private var uid: String { Auth.auth().currentUser?.uid ?? "" }
    private var email: String { Auth.auth().currentUser?.email ?? "" }

    var body: some View {
        NavigationStack {
            Form {
                hero
                identity
                stats
                SeasonBadgesSection(badges: seasonBadges)
                account
                Section {
                    NavigationLink { SubscriptionView() } label: {
                        Label(T("sub_title_premium"), systemImage: "crown.fill").foregroundStyle(Radar.gold)
                    }
                    Button { showLanguage = true } label: {
                        LabeledContent(T("label_language"), value: l10n.displayName(l10n.language))
                    }
                    Toggle(isOn: $soundOn) { Label(T("label_enable_sound"), systemImage: "speaker.wave.2.fill") }
                        .tint(Radar.accent)
                        .onChange(of: soundOn) { _, on in UserDefaults.standard.set(on, forKey: SoundPlayer.enabledKey) }
                }
                ReferralSection(model: referral, accountCreated: data.createdAt)
                // PT8: "come and play" card + link (hidden while sharing is off).
                if share.info(for: .invite) != nil {
                    Section {
                        ShareButton(item: ShareItem(kind: .invite, emoji: "🪤", headline: T("invite_hero_title"),
                                                    message: T("invite_hero_title")), label: T("invite_title"))
                    }
                }
                Section {
                    pushToggle("news_set_push", "news_set_push_sub", icon: "newspaper.fill", field: "newsPushOptOut",
                               on: !data.newsPushOptOut) { data.newsPushOptOut = !$0 }
                    pushToggle("news_set_nearby", "news_set_nearby_sub", icon: "exclamationmark.triangle.fill",
                               field: "nearbyTrapPushOptOut", on: !data.nearbyTrapPushOptOut) { data.nearbyTrapPushOptOut = !$0 }
                    settingToggle("ios_weekly_digest", "ios_weekly_digest_sub", icon: "calendar",
                                  on: !data.weeklyDigestOptOut, apply: { data.weeklyDigestOptOut = !$0 },
                                  save: { on in try await Self.saveWeeklyDigest(on: on, uid: uid) })
                    // Newsletter e-mails (setNewsletterOptIn): only for accounts that have an e-mail address.
                    if !email.isEmpty {
                        settingToggle("ios_newsletter", "ios_newsletter_sub", icon: "envelope.fill",
                                      on: data.newsletterOptIn, apply: { data.newsletterOptIn = $0 },
                                      save: { on in
                                          let r = try await Backend.call(.setNewsletterOptIn, ["optIn": on])
                                          if let saved = r["optIn"] as? Bool, saved != on { throw ToggleMismatch() }
                                      })
                    }
                } header: { Text(T("news_title")) }
                Section {
                    // J3: blocked players (unblock); E1: the safety notice again.
                    NavigationLink { BlockedUsersView() } label: {
                        Label(T("safety_blocked_title"), systemImage: "hand.raised.fill")
                    }
                    Button { showSafety = true } label: {
                        Label(T("safety_tips_title"), systemImage: "exclamationmark.shield.fill")
                    }
                    // PT2: the three intro bubbles again, on the map.
                    Button { OnboardingModel.shared.replay(); DeepLinks.shared.openMap() } label: {
                        Label(T("onb_replay"), systemImage: "graduationcap.fill")
                    }
                }
                Section {
                    Button(T("legal_terms_of_use")) { legalDoc = LegalGate.docTerms }
                    Button(T("legal_privacy_policy")) { legalDoc = LegalGate.docPrivacy }
                    Button(T("legal_purchase_policy")) { legalDoc = LegalGate.docPurchase }
                }
                Section {
                    Button(T("me_logout")) { askLogout = true }
                    Button(T("action_delete_account"), role: .destructive) { askDelete = true }.disabled(deleting)
                } footer: {
                    Text(verbatim: "TrApp \(AppInfo.version) (\(AppInfo.build))").font(.caption2)
                }
            }
            .scrollContentBackground(.hidden)
            .radarBackground()
            .navigationTitle(T("me_profile"))
            .overlay { if deleting { deletingOverlay } }
            .task { await load() }
            .task { await referral.load() }
            .task { await share.load() }
            .task { seasonBadges = await Season.load()?.badges ?? [] }
            .task(id: username) { await checkUsername() }
            .sheet(isPresented: $showLanguage) { LanguagePickerView() }
            .sheet(isPresented: $showSafety) { SafetyNoticeView(buttonTitle: T("action_close")) { showSafety = false } }
            .sheet(item: Binding(get: { legalDoc.map(IdentifiedDoc.init) }, set: { legalDoc = $0?.doc })) {
                LegalDocumentView(doc: $0.doc)
            }
            .alert(T("title_request_email_change"), isPresented: $showEmailChange) {
                TextField(T("label_new_email"), text: $newEmail)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never)
                Button(T("action_request_change")) { Task { await requestEmailChange() } }
                Button(T("action_cancel"), role: .cancel) {}
            } message: { Text(T("msg_email_change_support")) }
            .alert(T("me_logout"), isPresented: $askLogout) {
                Button(T("me_logout"), role: .destructive) { session.signOut() }
                Button(T("action_cancel"), role: .cancel) {}
            }
            .alert(T("delete_account_title"), isPresented: $askDelete) {
                Button(T("delete_account_confirm"), role: .destructive) { Task { await deleteAccount() } }
                Button(T("action_cancel"), role: .cancel) {}
            } message: { Text(T("delete_account_message") + "\n\n" + T("ios_delete_sub_hint")) }
        }
    }

    // MARK: Sections

    private var hero: some View {
        Section {
            HStack(spacing: 14) {
                AsyncImage(url: URL(string: data.photoUrl)) { img in img.resizable().scaledToFill() } placeholder: {
                    Text(String(data.displayName.prefix(1)).uppercased()).font(.title.bold()).foregroundStyle(Radar.onAccent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Radar.accent)
                }
                .frame(width: 64, height: 64).clipShape(Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(data.displayName).font(.title3.bold()).foregroundStyle(Radar.text)
                    if !data.username.isEmpty { Text("@\(data.username)").foregroundStyle(Radar.textSec) }
                    HStack(spacing: 8) {
                        if data.level > 0 { chip(T("prof_level", data.level), Radar.accent) }
                        chip(data.membershipName.isEmpty ? T("prof_free") : data.membershipName, Radar.gold)
                    }
                }
            }
        }
        .listRowBackground(Radar.surface)
    }

    private var identity: some View {
        Section(T("section_identity")) {
            TextField(T("label_display_name"), text: $name)
            VStack(alignment: .leading, spacing: 4) {
                TextField(T("label_username_field"), text: $username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                switch check {
                case .checking: Text(T("msg_checking_availability")).font(.caption).foregroundStyle(Radar.textMuted)
                case .available: Text(T("msg_username_available")).font(.caption).foregroundStyle(Radar.safe)
                case .taken: Text(T("msg_username_taken")).font(.caption).foregroundStyle(Radar.trapSoft)
                case .error(let m): Text(m).font(.caption).foregroundStyle(Radar.trapSoft)
                default: EmptyView()
                }
            }
            Button(T("action_save_changes")) { Task { await save() } }
                .disabled(saving || (name == data.displayName && check == .unchanged))
        }
        .listRowBackground(Radar.surface)
    }

    private var stats: some View {
        Section(T("section_game_stats")) {
            stat(T("label_xp"), data.xp)
            stat(T("label_traps_placed"), data.trapsPlaced)
            stat(T("label_players_caught"), data.captureCount)
            stat(T("label_times_caught"), data.timesCaught)
            stat(T("label_current_streak"), data.streak, suffix: T("label_days"))
            stat(T("label_longest_streak"), data.longestStreak, suffix: T("label_days"))
            stat(T("label_days_played"), data.totalDaysPlayed)
        }
        .listRowBackground(Radar.surface)
    }

    private var account: some View {
        Section(T("section_account")) {
            LabeledContent(T("label_email_address"), value: email)
            Button(T("title_request_email_change")) { newEmail = ""; showEmailChange = true }
            if let since = data.createdAt {
                LabeledContent(T("label_member_since"), value: since.formatted(.dateTime.year().month().day().locale(l10n.locale)))
            }
            Button {
                UIPasteboard.general.string = uid
                Toaster.shared.show(T("prof_copied"))
            } label: {
                LabeledContent(T("label_user_id"), value: uid).lineLimit(1).truncationMode(.middle)
            }
        }
        .listRowBackground(Radar.surface)
    }

    private func chip(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule()).foregroundStyle(color)
    }

    private func stat(_ label: String, _ value: Int, suffix: String = "") -> some View {
        LabeledContent(label, value: suffix.isEmpty ? "\(value)" : "\(value) \(suffix)")
    }

    private var deletingOverlay: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().tint(Radar.accent)
                Text(T("delete_account_in_progress")).foregroundStyle(Radar.text)
            }
        }
    }

    /// One push opt-out switch: optimistic local change, users/{uid}.<field> = !on, reverted on failure.
    private func pushToggle(_ title: String, _ sub: String, icon: String, field: String, on: Bool,
                            apply: @escaping (Bool) -> Void) -> some View {
        let uid = uid
        return settingToggle(title, sub, icon: icon, on: on, apply: apply) { newValue in
            try await Firestore.firestore().collection("users").document(uid).updateData([field: !newValue])
        }
    }

    private struct ToggleMismatch: Error {}

    /// setWeeklyDigestOptOut({optOut}) → {ok, optOut}; while the callable is not deployed yet
    /// (not-found / unimplemented) the field is written directly (firestore.rules allow it).
    private static func saveWeeklyDigest(on: Bool, uid: String) async throws {
        do {
            _ = try await Backend.call(.setWeeklyDigestOptOut, ["optOut": !on])
        } catch {
            let code = FunctionsFailure(error).code
            guard code == .notFound || code == .unimplemented else { throw error }
            try await Firestore.firestore().collection("users").document(uid).updateData(["weeklyDigestOptOut": !on])
        }
    }

    /// A settings switch: optimistic local change, `save(newValue)`, reverted (with a message) on failure.
    /// newsletter: failed-precondition = no verified e-mail yet.
    private func settingToggle(_ title: String, _ sub: String, icon: String, on: Bool,
                               apply: @escaping (Bool) -> Void,
                               save: @escaping (Bool) async throws -> Void) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { newValue in
            apply(newValue)
            guard !uid.isEmpty else { return }
            Task { @MainActor in
                do {
                    try await save(newValue)
                } catch {
                    apply(!newValue)
                    let verify = FunctionsFailure(error).code == .failedPrecondition
                    Toaster.shared.show(verify ? T("ios_newsletter_verify_first") : ServerErrorText.of(error), seconds: 4)
                }
            }
        })) {
            VStack(alignment: .leading, spacing: 2) {
                Label(T(title), systemImage: icon)
                Text(T(sub)).font(.caption).foregroundStyle(Radar.textSec)
            }
        }
        .tint(Radar.accent)
    }

    // MARK: Actions

    private func load() async {
        guard !uid.isEmpty, let snap = try? await Firestore.firestore().collection("users").document(uid).getDocument(),
              let d = snap.data() else { return }
        data = ProfileData(d)
        name = data.displayName; username = data.username; check = .unchanged
        if let level = try? await Firestore.firestore().collection("user_levels").document(data.levelId).getDocument(),
           let n = level.get("name") as? String, !n.isEmpty {
            data.membershipName = n
        } else {
            data.membershipName = data.levelId.prefix(1).uppercased() + data.levelId.dropFirst()
        }
    }

    /// Debounced availability check (Android: 600 ms, ^[a-z0-9_]{3,20}$).
    private func checkUsername() async {
        let u = username.trimmingCharacters(in: .whitespaces).lowercased()
        if u == data.username.lowercased() { check = .unchanged; return }
        guard u.range(of: "^[a-z0-9_]{3,20}$", options: .regularExpression) != nil else { check = .idle; return }
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        check = .checking
        do {
            let r = try await Backend.call(.checkUsernameAvailability, ["username": u])
            guard !Task.isCancelled else { return }
            check = r.bool("available") ? .available : .taken
        } catch {
            check = .error(ServerErrorText.of(error))
        }
    }

    private func save() async {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.count < 2 { Toaster.shared.show(T("profile_name_too_short")); return }
        if check == .taken { Toaster.shared.show(T("msg_username_taken")); return }
        if check == .checking { Toaster.shared.show(T("msg_checking_availability")); return }
        saving = true; defer { saving = false }
        do {
            try await Backend.call(.updateProfile, ["name": n])
            if check == .available {
                let u = username.trimmingCharacters(in: .whitespaces).lowercased()
                try await Backend.call(.setMyUsername, ["username": u])
                data.username = u
            }
            data.displayName = n
            check = .unchanged
            Toaster.shared.show(T("msg_profile_updated"))
        } catch {
            Toaster.shared.show(ServerErrorText.resolve(error) != nil ? ServerErrorText.of(error) : T("profile_save_failed"), seconds: 4)
        }
    }

    /// Same as Android: an e-mail change is a support ticket (category email_change), max. one open.
    private func requestEmailChange() async {
        let mail = newEmail.trimmingCharacters(in: .whitespaces)
        guard mail.range(of: "^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", options: .regularExpression) != nil else {
            Toaster.shared.show(T("error_invalid_email")); return
        }
        do {
            let list = try await Backend.call(.listMySupportTickets).list("items")
            if list.contains(where: { $0.string("category") == "email_change" && !["closed", "answered"].contains($0.string("status")) }) {
                Toaster.shared.show(T("msg_email_change_already_pending"), seconds: 4); return
            }
            try await Backend.call(.createSupportTicket, [
                "subject": "Email address change request",
                "message": "I would like to change the email address on my account.\n\nUID: \(uid)\nCurrent email: \(email)\nRequested new email: \(mail)",
                "category": "email_change",
            ])
            Toaster.shared.show(T("msg_email_change_request_sent"), seconds: 4)
        } catch {
            Toaster.shared.show(T("error_generic_retry"))
        }
    }

    /// In-app account deletion (App Store guideline 5.1.1(v)).
    /// Apple accounts: a fresh Sign in with Apple gives an authorization code, which Firebase uses to
    /// revoke the Apple token BEFORE the server deletes the account (deleteMyAccount, confirm: "DELETE").
    private func deleteAccount() async {
        deleting = true; defer { deleting = false }
        do {
            if AuthService.usesApple {
                let auth = try await AppleReauthenticator().run()
                if let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                   let codeData = cred.authorizationCode, let code = String(data: codeData, encoding: .utf8) {
                    try? await Auth.auth().revokeToken(withAuthorizationCode: code)
                }
            }
            try await Backend.call(.deleteMyAccount, ["confirm": "DELETE"], timeout: 300)
            Toaster.shared.show(T("delete_account_done"), seconds: 5)
            session.signOut()
        } catch {
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            Toaster.shared.show(ServerErrorText.resolve(error) != nil ? ServerErrorText.of(error) : T("delete_account_failed"), seconds: 5)
        }
    }
}
