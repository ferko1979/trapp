import UIKit
import FirebaseCore
import FirebaseAppCheck
import FirebaseMessaging
import GoogleSignIn

/// App Check: App Attest on devices, debug provider in DEBUG builds / simulator
/// (register the printed debug token in Firebase console → App Check, see BUILD.md).
final class TrAppCheckFactory: NSObject, AppCheckProviderFactory {
    func createProvider(with app: FirebaseApp) -> AppCheckProvider? {
        #if DEBUG || targetEnvironment(simulator)
        return AppCheckDebugProvider(app: app)
        #else
        return AppAttestProvider(app: app)
        #endif
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AppCheck.setAppCheckProviderFactory(TrAppCheckFactory())
        FirebaseApp.configure()
        Task { @MainActor in PushService.shared.configure() }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Messaging.messaging().apnsToken = deviceToken
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Simulator / missing push entitlement — the game works without push.
    }

    /// Data-only (content-available) pushes.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async
        -> UIBackgroundFetchResult {
        PushService.handle(userInfo: userInfo)
        return .newData
    }

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        GIDSignIn.sharedInstance.handle(url)
    }
}
