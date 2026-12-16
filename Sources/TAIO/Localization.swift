import Foundation

/// One language per launch, including the persistent AppKit panels. Finder receives
/// the selected language with each configuration and uses its own extension bundle.
struct L10n {
    static let preference = "TAIO.interfaceLanguage"
    static let languages = ["en", "zh-Hans", "zh-Hant", "ja", "ko"]
    static let names = ["en": "English", "zh-Hans": "简体中文", "zh-Hant": "繁體中文", "ja": "日本語", "ko": "한국어"]
    static let current = L10n(language: resolve(UserDefaults.standard.string(forKey: preference),
                                                preferred: Locale.preferredLanguages))
    let language: String
    let locale: Locale
    private let bundle: Bundle

    static func resolve(_ choice: String?, preferred: [String]) -> String {
        if let choice, languages.contains(choice) { return choice }
        for identifier in preferred {
            let language = Locale.Language(identifier: identifier)
            switch language.languageCode?.identifier {
            case "zh": return language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans"
            case "ja": return "ja"
            case "ko": return "ko"
            case "en": return "en"
            default: continue
            }
        }
        return "en"
    }

    static func forLanguage(_ choice: String?) -> Self {
        guard let choice, choice != current.language, languages.contains(choice) else { return current }
        return L10n(language: choice)
    }

    private init(language: String) {
        self.language = language
        locale = Locale(identifier: language + (Locale.current.region.map { "-" + $0.identifier } ?? ""))
        bundle = Self.resources[language] ?? Self.resources["en"] ?? Bundle.main
    }

    private final class Marker: NSObject {}
    private static let resources: [String: Bundle] = {
        var root = Bundle(for: Marker.self)
        #if SWIFT_PACKAGE && !KIRITRAY_DISTRIBUTION
        // The packaging scripts install lproj directories directly in Contents/Resources.
        if !["app", "xpc"].contains(root.bundleURL.pathExtension) { root = Bundle.module }
        #endif
        var resources = [String: Bundle]()
        for language in languages {
            for directory in [language, language.lowercased()] {
                guard let url = root.resourceURL?.appendingPathComponent(directory + ".lproj"),
                      let bundle = Bundle(url: url) else { continue }
                resources[language] = bundle
                break
            }
        }
        return resources
    }()

    static func tr(_ key: String, _ arguments: String...) -> String {
        current.render(key, arguments)
    }

    func text(_ key: String, _ arguments: String...) -> String {
        render(key, arguments)
    }

    private func render(_ key: String, _ arguments: [String]) -> String {
        let template = bundle.localizedString(forKey: key, value: nil, table: nil)
        guard !arguments.isEmpty else { return template }
        return String(format: template, locale: locale, arguments: arguments)
    }
}
