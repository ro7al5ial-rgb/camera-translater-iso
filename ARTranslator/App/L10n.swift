import Foundation

/// Runtime UI-language switching (mirrors AppCompatDelegate.setApplicationLocales on Android).
enum L10n {
    private(set) static var bundle: Bundle = .main
    private(set) static var language = "en"

    static func setLanguage(_ code: String) {
        language = code
        if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let b = Bundle(path: path) {
            bundle = b
        } else {
            bundle = .main
        }
    }

    static func trArgs(_ key: String, _ args: [CVarArg]) -> String {
        var format = bundle.localizedString(forKey: key, value: nil, table: nil)
        if format == key, bundle !== Bundle.main {
            format = Bundle.main.localizedString(forKey: key, value: key, table: nil)
        }
        if args.isEmpty { return format }
        return String(format: format, locale: Locale(identifier: language), arguments: args)
    }
}

func tr(_ key: String, _ args: CVarArg...) -> String {
    L10n.trArgs(key, args)
}
