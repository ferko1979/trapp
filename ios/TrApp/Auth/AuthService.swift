import Foundation
import AuthenticationServices
import CryptoKit
import FirebaseAuth
import FirebaseCore
import GoogleSignIn

/// Sign-in methods: e-mail + password (same flow as Android LoginActivity/RegisterActivity),
/// Sign in with Apple and Google (iOS only for now — App Store guideline 4.8 requires Apple
/// whenever another social login is offered).
enum AuthService {

    // MARK: E-mail

    enum LoginOutcome { case ok, notVerified }

    /// Android: unverified accounts are signed out again and asked to verify first.
    static func signIn(email: String, password: String) async throws -> LoginOutcome {
        let result = try await Auth.auth().signIn(withEmail: email, password: password)
        try? await result.user.reload()
        if !(Auth.auth().currentUser?.isEmailVerified ?? result.user.isEmailVerified) {
            try? Auth.auth().signOut()
            return .notVerified
        }
        return .ok
    }

    /// Re-sends the verification mail (backend template, Firebase built-in as fallback), then signs out.
    static func resendVerification(email: String, password: String) async throws {
        let result = try await Auth.auth().signIn(withEmail: email, password: password)
        defer { try? Auth.auth().signOut() }
        try await sendVerification(user: result.user)
    }

    static func sendVerification(user: User) async throws {
        do {
            try await Backend.call(.sendEmailVerificationCustom, ["locale": L10n.shared.apiLang])
        } catch {
            try await user.sendEmailVerification()
        }
        Backend.fire(.recordVerificationSent)
    }

    /// Same answer either way, so the response does not reveal whether the account exists.
    static func sendPasswordReset(email: String) async {
        _ = try? await Backend.call(.sendPasswordResetCustom, ["email": email, "locale": L10n.shared.apiLang])
    }

    // MARK: Apple

    /// Nonce for the current Apple request (raw value; Apple gets its SHA-256).
    private(set) static var currentNonce: String?

    static func prepareAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        let nonce = randomNonce()
        currentNonce = nonce
        request.requestedScopes = [.fullName, .email]
        request.nonce = sha256(nonce)
    }

    /// Completes Sign in with Apple → Firebase. Returns the Apple authorization code (for token revocation).
    @discardableResult
    static func completeApple(_ result: Result<ASAuthorization, Error>) async throws -> String? {
        let auth = try result.get()
        guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = cred.identityToken, let idToken = String(data: tokenData, encoding: .utf8),
              let nonce = currentNonce else {
            throw NSError(domain: "TrApp.Auth", code: 1, userInfo: [NSLocalizedDescriptionKey: "Apple sign-in failed"])
        }
        let credential = OAuthProvider.appleCredential(withIDToken: idToken, rawNonce: nonce, fullName: cred.fullName)
        let res = try await Auth.auth().signIn(with: credential)
        // Apple sends the name only on the very first authorization — keep it for the profile form.
        if let given = cred.fullName?.givenName { UserDefaults.standard.set(given, forKey: "pendingFirstName.\(res.user.uid)") }
        if let family = cred.fullName?.familyName { UserDefaults.standard.set(family, forKey: "pendingLastName.\(res.user.uid)") }
        return cred.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: Google

    @MainActor
    static func signInWithGoogle() async throws {
        guard let clientID = FirebaseApp.app()?.options.clientID else {
            throw NSError(domain: "TrApp.Auth", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing Google client ID (GoogleService-Info.plist)"])
        }
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        guard let presenter = AppInfo.topViewController() else { return }
        let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter)
        guard let idToken = result.user.idToken?.tokenString else {
            throw NSError(domain: "TrApp.Auth", code: 3, userInfo: [NSLocalizedDescriptionKey: "Google sign-in failed"])
        }
        let credential = GoogleAuthProvider.credential(withIDToken: idToken, accessToken: result.user.accessToken.tokenString)
        let res = try await Auth.auth().signIn(with: credential)
        if let p = result.user.profile {
            if let g = p.givenName { UserDefaults.standard.set(g, forKey: "pendingFirstName.\(res.user.uid)") }
            if let f = p.familyName { UserDefaults.standard.set(f, forKey: "pendingLastName.\(res.user.uid)") }
        }
    }

    // MARK: Sign out

    static func signOut() {
        GIDSignIn.sharedInstance.signOut()
        try? Auth.auth().signOut()
    }

    static var providers: [String] { Auth.auth().currentUser?.providerData.map(\.providerID) ?? [] }
    static var usesApple: Bool { providers.contains("apple.com") }
    static var usesPassword: Bool { providers.contains("password") }

    // MARK: Nonce helpers (Firebase sample)

    private static func randomNonce(length: Int = 32) -> String {
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return String(bytes.map { charset[Int($0) % charset.count] })
    }

    private static func sha256(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Runs a standalone Sign in with Apple request (used before account deletion to obtain a fresh
/// authorization code, which Firebase needs to revoke the Apple token — App Store guideline 5.1.1(v)).
@MainActor
final class AppleReauthenticator: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorization, Error>?

    func run() async throws -> ASAuthorization {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        AuthService.prepareAppleRequest(request)
        request.requestedScopes = []
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            controller.performRequests()
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        continuation?.resume(returning: authorization); continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        continuation?.resume(throwing: error); continuation = nil
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        AppInfo.topViewController()?.view.window ?? ASPresentationAnchor()
    }
}
