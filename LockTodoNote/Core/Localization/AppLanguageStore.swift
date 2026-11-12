import Foundation
import LockTodoNoteShared
import SwiftUI

/// Resolves every app string from the user's current in-app language instead
/// of Foundation's process-wide language, which is fixed at launch.
func appString(localized key: String, defaultValue: String) -> String {
    let defaults = UserDefaults(suiteName: "group.com.namslab.glancecard")
    let localizationBundle: Bundle
    if
        let language = defaults?.string(forKey: AppLanguagePreference.selectionKey),
        let path = Bundle.main.path(forResource: language, ofType: "lproj"),
        let selectedBundle = Bundle(path: path)
    {
        localizationBundle = selectedBundle
    } else {
        localizationBundle = .main
    }

    let resolved = localizationBundle.localizedString(forKey: key, value: defaultValue, table: nil)
    // The catalog uses developer keys as its English source strings. Xcode can
    // therefore return the key as a successful lookup instead of using `value`.
    // Never expose that internal key; English and any missing translation use
    // the readable fallback declared at the call site.
    return resolved.isEmpty || resolved == key ? defaultValue : resolved
}

func appLocale() -> Locale {
    let defaults = UserDefaults(suiteName: "group.com.namslab.glancecard")
    return Locale(identifier: AppLanguagePreference.resolvedLocaleIdentifier(from: defaults))
}

/// Korean and English are written at the call site; every other language
/// comes from `Bilingual.xcstrings`, keyed by the English text.
func bilingualString(korean: String, english: String) -> String {
    switch appLocale().language.languageCode?.identifier {
    case "ko": return korean
    case "en", nil: return english
    default: return BilingualCatalog.translate(english)
    }
}

/// Catalog code of the app's language: "ko", "ja", "zh-Hans", "zh-Hant", …
func appLanguageCode() -> String? {
    let locale = appLocale()
    guard let code = locale.language.languageCode?.identifier else { return nil }
    if code == "zh" {
        return locale.language.script?.identifier == "Hant" || locale.identifier.contains("Hant") ? "zh-Hant" : "zh-Hans"
    }
    return code
}

enum BilingualCatalog {
    private static let table = "Bilingual"
    private static let missing = "\u{1}"

    /// English texts built with interpolation; the catalog keys them with
    /// %1$@ placeholders, so the runtime values are matched back in.
    private static let templates: [String] = [
        "%1$@ %2$@ a day",
        "You're notified %1$@ after the last tap. Each new tap restarts the count.",
        "The '%1$@' timer is running. Stop it first.",
        "Photo buttons (%1$@/%2$@)",
        "Last %1$@ each month",
        "Every other %1$@",
        "Every %1$@ days",
        "%1$@-day free trial",
        "Save %1$@%",
        "Start %1$@-%2$@ free trial",
        "Start for %1$@/year",
        "Start for %1$@/month",
        "%1$@ one-time purchase",
        "Then %1$@/year",
        "Then %1$@/month",
    ]

    private static let patterns: [(template: String, regex: NSRegularExpression)] = templates.compactMap { template in
        var pattern = NSRegularExpression.escapedPattern(for: template)
        for index in 1...2 {
            pattern = pattern.replacingOccurrences(of: "%\(index)\\$@", with: "(.+?)")
        }
        guard let regex = try? NSRegularExpression(pattern: "^" + pattern + "$", options: [.dotMatchesLineSeparators]) else { return nil }
        return (template, regex)
    }

    private static var bundle: Bundle {
        let defaults = UserDefaults(suiteName: "group.com.namslab.glancecard")
        if let language = defaults?.string(forKey: AppLanguagePreference.selectionKey),
           let path = Bundle.main.path(forResource: language, ofType: "lproj"),
           let selected = Bundle(path: path) {
            return selected
        }
        return .main
    }

    static func translate(_ english: String) -> String {
        let bundle = bundle
        let direct = bundle.localizedString(forKey: english, value: missing, table: table)
        if direct != missing { return direct }
        let range = NSRange(english.startIndex..., in: english)
        for (template, regex) in patterns {
            guard let match = regex.firstMatch(in: english, range: range) else { continue }
            var result = bundle.localizedString(forKey: template, value: template, table: table)
            for group in 1..<match.numberOfRanges {
                guard let swiftRange = Range(match.range(at: group), in: english) else { continue }
                result = result.replacingOccurrences(of: "%\(group)$@", with: String(english[swiftRange]))
            }
            return result
        }
        return english
    }
}

func appDateString(
    _ date: Date,
    dateStyle: DateFormatter.Style = .medium,
    timeStyle: DateFormatter.Style = .none
) -> String {
    let formatter = DateFormatter()
    formatter.locale = appLocale()
    formatter.dateStyle = dateStyle
    formatter.timeStyle = timeStyle
    return formatter.string(from: date)
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case korean = "ko"
    case japanese = "ja"
    case spanish = "es"
    case hindi = "hi"
    case german = "de"
    case french = "fr"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case arabic = "ar"

    var id: String { rawValue }

    var locale: Locale {
        self == .system ? .current : Locale(identifier: rawValue)
    }

    var displayName: String {
        switch self {
        case .system:
            appString(localized: "settings.systemLanguage", defaultValue: "System Default")
        case .english: "English"
        case .korean: "한국어"
        case .japanese: "日本語"
        case .spanish: "Español"
        case .hindi: "हिन्दी"
        case .german: "Deutsch"
        case .french: "Français"
        case .simplifiedChinese: "简体中文"
        case .traditionalChinese: "繁體中文"
        case .arabic: "العربية"
        }
    }
}

enum AppLanguagePreference {
    static let selectionKey = "app.languageOverride"

    static func resolvedLocaleIdentifier(from defaults: UserDefaults?) -> String {
        if let value = defaults?.string(forKey: selectionKey),
           let language = AppLanguage(rawValue: value),
           language != .system {
            return language.rawValue
        }
        return Locale.preferredLanguages.first ?? Locale.current.identifier
    }
}

@MainActor
final class AppLanguageStore: ObservableObject {
    @Published private(set) var selection: AppLanguage

    private let appGroup: AppGroupStore

    init(appGroup: AppGroupStore = AppGroupStore()) {
        self.appGroup = appGroup
        let stored = appGroup.defaults?.string(forKey: AppLanguagePreference.selectionKey)
        self.selection = stored.flatMap(AppLanguage.init(rawValue:)) ?? .system
        // Earlier builds used AppleLanguages and needed a relaunch. Every app
        // string now reads our App Group preference directly, so remove the
        // legacy process-wide override.
        UserDefaults.standard.removeObject(forKey: "AppleLanguages")
    }

    var locale: Locale { selection.locale }

    func select(_ language: AppLanguage) {
        guard language != selection else { return }

        if language == .system {
            appGroup.defaults?.removeObject(forKey: AppLanguagePreference.selectionKey)
        } else {
            appGroup.defaults?.set(language.rawValue, forKey: AppLanguagePreference.selectionKey)
        }

        selection = language
        appGroup.reloadWidgetTimelines()
    }
}
