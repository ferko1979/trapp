import Foundation
import SwiftUI

/// App language + string lookup.
///
/// * Texts come from `<lang>.lproj/Localizable.strings`, generated from the Android
///   strings.xml files by `ios/tools/android_strings_to_ios.py` — same keys as `R.string.*`.
/// * The player can pick the language in the app (like Android's LocaleManager); default is
///   the iOS preferred language when we ship it, otherwise English.
/// * Server-side overrides (`getAppTranslations`, admin "App translations") win over the bundle,
///   exactly like Android's TranslationManager.
final class L10n: ObservableObject {
    static let shared = L10n()

    private static let langKey = "App_Lang"
    private static let overridesKey = "backend_translations"

    /// Every language shipped (lproj folder names). Order = picker order.
    static let supported: [String] = [
        "en", "en-US", "hu", "de", "fr", "es", "it", "pt", "nl", "pl", "cs", "sk", "sl", "hr", "sr", "bs",
        "ro", "bg", "el", "mk", "sq", "tr", "da", "sv", "nb", "fi", "is", "et", "lv", "lt", "ga", "cy",
        "mt", "lb", "ca", "eu", "gl", "be", "uk", "ru", "he", "zh-Hans",
    ]

    @Published private(set) var language: String
    private var bundle: Bundle
    private var overrides: [String: String] = [:]

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.langKey)
        let lang = saved ?? Self.bestSystemLanguage()
        language = lang
        bundle = Self.bundle(for: lang)
        overrides = Self.loadOverrides(lang)
    }

    /// Language code for the backend: "en-US" → "en", "zh-Hans" → "zh" (Android `apiLang`).
    var apiLang: String { String(language.split(separator: "-").first ?? "en") }
    /// Full locale tag (Android `getLocale().lowercase()`), e.g. "en-us", "hu".
    var localeTag: String { language.lowercased() }
    var locale: Locale { Locale(identifier: language) }
    var isRTL: Bool { language == "he" }

    func setLanguage(_ lang: String) {
        guard Self.supported.contains(lang) else { return }
        UserDefaults.standard.set(lang, forKey: Self.langKey)
        language = lang
        bundle = Self.bundle(for: lang)
        overrides = Self.loadOverrides(lang)
        Task { @MainActor in PushService.shared.syncLocale() }
        Task { await fetchServerTranslations() }
    }

    /// Display name of a language in its own language ("Magyar", "Deutsch").
    func displayName(_ lang: String) -> String {
        let l = Locale(identifier: lang)
        return (l.localizedString(forIdentifier: lang) ?? lang).capitalized(with: l)
    }

    // MARK: Lookup

    func tr(_ key: String) -> String {
        if let o = overrides[key], !o.isEmpty { return Self.iosFormat(o) }
        let v = bundle.localizedString(forKey: key, value: nil, table: nil)
        if v != key { return v }
        return Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }

    func tr(_ key: String, _ args: CVarArg...) -> String {
        String(format: tr(key), locale: locale, arguments: args)
    }

    /// Android <plurals> → .stringsdict
    func plural(_ key: String, _ count: Int) -> String {
        let format = bundle.localizedString(forKey: key, value: nil, table: nil)
        return String.localizedStringWithFormat(format, count)
    }

    // MARK: Server overrides (getAppTranslations)

    func fetchServerTranslations() async {
        let lang = language
        let cached = UserDefaults.standard.double(forKey: "v:\(lang)")
        do {
            let data = try await Backend.call(.getAppTranslations, ["locale": lang, "cachedVersion": Int64(cached)], timeout: 8)
            guard data["upToDate"] as? Bool == false, let strings = data["strings"] as? [String: String] else { return }
            UserDefaults.standard.set(strings, forKey: "\(Self.overridesKey):\(lang)")
            UserDefaults.standard.set(data.double("version") ?? 0, forKey: "v:\(lang)")
            await MainActor.run {
                if self.language == lang { self.overrides = strings; self.objectWillChange.send() }
            }
        } catch {
            // keep cached strings
        }
    }

    // MARK: Helpers

    private static func bundle(for lang: String) -> Bundle {
        if let path = Bundle.main.path(forResource: lang, ofType: "lproj"), let b = Bundle(path: path) { return b }
        return Bundle.main
    }

    /// Server overrides are written in Android format (`%s`, `%1$s`); iOS `String(format:)`
    /// needs `%@` for strings, otherwise the text is garbled or the app crashes.
    /// A literal `%%s` stays untouched.
    nonisolated static func iosFormat(_ s: String) -> String {
        guard s.contains("%") else { return s }
        return s.replacingOccurrences(of: "(?<!%)%(\\d+\\$)?s", with: "%$1@", options: .regularExpression)
    }

    private static func loadOverrides(_ lang: String) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: "\(overridesKey):\(lang)") as? [String: String] ?? [:]
    }

    private static func bestSystemLanguage() -> String {
        for pref in Locale.preferredLanguages {
            if supported.contains(pref) { return pref }
            if pref.hasPrefix("zh") { return "zh-Hans" }
            if pref == "en-US" { return "en-US" }
            let base = String(pref.split(separator: "-").first ?? "")
            if base == "no" || base == "nn" { return "nb" }
            if base == "iw" { return "he" }
            if supported.contains(base) { return base }
        }
        return "en"
    }
}

/// Shorthand used by the views: `T("action_login")`, `T("label_traps_left", 3)`.
func T(_ key: String) -> String { L10n.shared.tr(key) }
func T(_ key: String, _ args: CVarArg...) -> String {
    String(format: L10n.shared.tr(key), locale: L10n.shared.locale, arguments: args)
}
