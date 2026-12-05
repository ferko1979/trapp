import SwiftUI
import AuthenticationServices

/// Login screen: e-mail + password, Sign in with Apple, Google, link to registration.
/// Behaviour follows Android LoginActivity (unverified → resend option, reset mail never reveals
/// whether the account exists).
struct LoginView: View {
    @EnvironmentObject private var l10n: L10n
    @State private var email = ""
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false
    @State private var showResend = false
    @State private var showForgotAlert = false
    @State private var showRegister = false
    @State private var showLanguage = false
    @State private var legalDoc: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header
                    fields
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(Radar.trapSoft)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button(T("action_login")) { Task { await login() } }
                        .buttonStyle(RadarButtonStyle())
                        .disabled(busy)
                    HStack {
                        Button(T("action_forgot_password")) { forgot() }
                        Spacer()
                        if showResend {
                            Button(T("action_resend_verification")) { Task { await resend() } }
                        }
                    }
                    .font(.footnote).foregroundStyle(Radar.accent)

                    divider
                    socialButtons

                    Button(T("action_register")) { showRegister = true }
                        .buttonStyle(RadarOutlineButtonStyle())
                    legalLinks
                }
                .padding(24)
            }
            .radarBackground()
            .overlay { if busy { ProgressView().tint(Radar.accent) } }
            .navigationDestination(isPresented: $showRegister) { RegisterView() }
            .sheet(isPresented: $showLanguage) { LanguagePickerView() }
            .sheet(item: Binding(get: { legalDoc.map(IdentifiedDoc.init) }, set: { legalDoc = $0?.doc })) {
                LegalDocumentView(doc: $0.doc)
            }
            .alert(T("action_forgot_password"), isPresented: $showForgotAlert) {
                TextField(T("label_email_address"), text: $email)
                Button(T("action_send")) { Task { await reset() } }
                Button(T("action_cancel"), role: .cancel) {}
            }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack {
                Spacer()
                Button { showLanguage = true } label: {
                    Label(l10n.displayName(l10n.language), systemImage: "globe")
                        .font(.footnote).foregroundStyle(Radar.textSec)
                }
                .accessibilityLabel(T("label_language"))
            }
            Image("Logo").resizable().scaledToFit().frame(height: 84).accessibilityHidden(true)
            Text(T("app_name")).font(.largeTitle.bold()).foregroundStyle(Radar.text)
            Text(T("msg_login_explanation")).font(.subheadline).foregroundStyle(Radar.textSec)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 8)
    }

    private var fields: some View {
        VStack(spacing: 12) {
            TextField(T("label_email"), text: $email)
                .textContentType(.username).keyboardType(.emailAddress)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .radarField()
            SecureField(T("label_password"), text: $password)
                .textContentType(.password)
                .radarField()
        }
    }

    private var divider: some View {
        HStack {
            Rectangle().fill(Radar.line).frame(height: 1)
            Text(T("ios_or")).font(.footnote).foregroundStyle(Radar.textMuted)
            Rectangle().fill(Radar.line).frame(height: 1)
        }
    }

    private var socialButtons: some View {
        VStack(spacing: 12) {
            SignInWithAppleButton(.signIn) { request in
                AuthService.prepareAppleRequest(request)
            } onCompletion: { result in
                Task { await apple(result) }
            }
            .signInWithAppleButtonStyle(.white)
            .frame(height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button { Task { await google() } } label: {
                HStack(spacing: 10) {
                    // TODO: replace with the official Google "G" mark (Google sign-in branding guidelines).
                    Text("G").font(.headline.weight(.heavy)).accessibilityHidden(true)
                    Text(T("ios_sign_in_google"))
                }
            }
            .buttonStyle(RadarButtonStyle(color: .white, textColor: .black))
        }
    }

    private var legalLinks: some View {
        HStack(spacing: 16) {
            Button(T("legal_terms_of_use")) { legalDoc = LegalGate.docTerms }
            Button(T("legal_privacy_policy")) { legalDoc = LegalGate.docPrivacy }
        }
        .font(.caption).foregroundStyle(Radar.textMuted)
    }

    // MARK: Actions

    private func login() async {
        error = nil; showResend = false
        let e = email.trimmingCharacters(in: .whitespaces)
        guard !e.isEmpty, !password.isEmpty else { error = T("error_login_fields_empty"); return }
        busy = true; defer { busy = false }
        do {
            switch try await AuthService.signIn(email: e, password: password) {
            case .ok: Toaster.shared.show(T("msg_login_success"))
            case .notVerified: error = T("error_email_not_verified"); showResend = true
            }
        } catch {
            self.error = ServerErrorText.of(error, fallback: "error_login_failed")
        }
    }

    private func resend() async {
        let e = email.trimmingCharacters(in: .whitespaces)
        guard !e.isEmpty, !password.isEmpty else { error = T("error_login_fields_empty"); return }
        busy = true; defer { busy = false }
        do {
            try await AuthService.resendVerification(email: e, password: password)
            Toaster.shared.show(T("msg_verification_email_sent"), seconds: 4)
            showResend = false
        } catch {
            self.error = ServerErrorText.of(error, fallback: "auth_verification_send_failed")
        }
    }

    private func forgot() {
        if email.trimmingCharacters(in: .whitespaces).isEmpty { showForgotAlert = true } else { Task { await reset() } }
    }

    private func reset() async {
        let e = email.trimmingCharacters(in: .whitespaces)
        guard !e.isEmpty else { return }
        await AuthService.sendPasswordReset(email: e)
        Toaster.shared.show(T("msg_reset_password_sent"), seconds: 4)
    }

    private func apple(_ result: Result<ASAuthorization, Error>) async {
        if case .failure(let e) = result, (e as? ASAuthorizationError)?.code == .canceled { return }
        busy = true; defer { busy = false }
        do { try await AuthService.completeApple(result) } catch {
            self.error = ServerErrorText.of(error, fallback: "error_login_failed")
        }
    }

    private func google() async {
        busy = true; defer { busy = false }
        do { try await AuthService.signInWithGoogle() } catch {
            if (error as NSError).code == -5 { return }   // GIDSignInError.canceled
            self.error = ServerErrorText.of(error, fallback: "error_login_failed")
        }
    }
}

struct IdentifiedDoc: Identifiable { let doc: String; var id: String { doc } }

/// In-app language choice (Android LocaleManager / language dialog).
struct LanguagePickerView: View {
    @EnvironmentObject private var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(L10n.supported, id: \.self) { lang in
                Button {
                    l10n.setLanguage(lang)
                    dismiss()
                } label: {
                    HStack {
                        Text(l10n.displayName(lang) + (lang == "en-US" ? " (US)" : ""))
                        Spacer()
                        if lang == l10n.language { Image(systemName: "checkmark").foregroundStyle(Radar.accent) }
                    }
                }
            }
            .navigationTitle(T("label_language"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(T("action_close")) { dismiss() } } }
        }
    }
}
