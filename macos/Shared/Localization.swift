import Foundation

public enum L10n {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cachedLanguage: AppLanguage = SharedFinderPreferences.load().appLanguage
    private nonisolated(unsafe) static var cachedSystemLanguageCode: String?
    private nonisolated(unsafe) static var cachedBundles: [String: Bundle] = [:]

    public static let supportedLanguageCodes: [String] = [
        "en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es"
    ]

    public static var currentLanguage: AppLanguage {
        lock.withLock { cachedLanguage }
    }

    public static func setLanguage(_ language: AppLanguage) {
        lock.withLock {
            cachedLanguage = language
            cachedSystemLanguageCode = nil
        }
    }

    public static func reloadFromSharedPreferences() {
        let loaded = SharedFinderPreferences.load().appLanguage
        setLanguage(loaded)
    }

    public static func resolvedLanguageCode(for preference: AppLanguage? = nil) -> String {
        let lang = preference ?? currentLanguage
        if let explicit = lang.lprojCode {
            return explicit
        }
        if preference == nil, let cached = lock.withLock({ cachedSystemLanguageCode }) {
            return cached
        }
        // Resolve from macOS preferred languages
        var resolved = "en"
        for preferred in Locale.preferredLanguages {
            let lower = preferred.lowercased()
            if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower.hasPrefix("zh-mo") {
                resolved = "zh-Hant"; break
            }
            if lower.hasPrefix("zh") {
                resolved = "zh-Hans"; break
            }
            if lower.hasPrefix("ja") { resolved = "ja"; break }
            if lower.hasPrefix("ko") { resolved = "ko"; break }
            if lower.hasPrefix("de") { resolved = "de"; break }
            if lower.hasPrefix("fr") { resolved = "fr"; break }
            if lower.hasPrefix("es") { resolved = "es"; break }
            if lower.hasPrefix("en") { resolved = "en"; break }
        }
        if preference == nil {
            lock.withLock { cachedSystemLanguageCode = resolved }
        }
        return resolved
    }

    public static var currentLocale: Locale {
        Locale(identifier: resolvedLanguageCode())
    }

    private static func bundle(for code: String) -> Bundle? {
        lock.withLock {
            if let existing = cachedBundles[code] {
                return existing
            }
            let candidates: [Bundle] = [Bundle.main, Bundle(for: BundleAnchor.self)]
            for host in candidates {
                if let path = host.path(forResource: code, ofType: "lproj"),
                   let b = Bundle(path: path) {
                    cachedBundles[code] = b
                    return b
                }
            }
            return nil
        }
    }

    /// Look up a localized string for `key` (uses `zh-Hans` source string as canonical key).
    public static func s(_ key: String) -> String {
        let code = resolvedLanguageCode()
        if let b = bundle(for: code) {
            let sentinel = "__PARCELZIP_MISSING__"
            let val = b.localizedString(forKey: key, value: sentinel, table: nil)
            if val != sentinel {
                return val
            }
        }
        if code != "en", let enBundle = bundle(for: "en") {
            let sentinel = "__PARCELZIP_MISSING__"
            let val = enBundle.localizedString(forKey: key, value: sentinel, table: nil)
            if val != sentinel {
                return val
            }
        }
        return key
    }

    /// Look up and format a localized string using printf-style placeholders (%@, %d, %.2f, etc.).
    public static func f(_ key: String, _ args: CVarArg...) -> String {
        let format = s(key)
        return String(format: format, locale: currentLocale, arguments: args)
    }

    private final class BundleAnchor {}
}
