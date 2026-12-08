import Foundation
import Combine
import CoreGraphics

enum Lang {
    static let all = ["en", "ar", "ur", "hi", "bn"]
    static let labels: [String: String] = [
        "en": "English",
        "ar": "العربية",
        "ur": "اردو",
        "hi": "हिन्दी",
        "bn": "বাংলা"
    ]
    static func label(_ code: String) -> String { labels[code] ?? code }
    static func short(_ code: String) -> String { code.uppercased() }
    static func isRTL(_ code: String) -> Bool { code == "ar" || code == "ur" }
}

enum FilterMode: String, CaseIterable, Identifiable {
    case normal = "none"
    case contrast = "contrast"
    case documentBW = "doc_bw"
    case sharpen = "sharpen"

    var id: String { rawValue }
    var labelKey: String {
        switch self {
        case .normal: return "filter_none"
        case .contrast: return "filter_contrast"
        case .documentBW: return "filter_doc_bw"
        case .sharpen: return "filter_sharpen"
        }
    }
}

enum PowerProfile: String, CaseIterable, Identifiable {
    case eco, balanced, fast

    var id: String { rawValue }
    /// Seconds between OCR passes.
    var throttle: Double {
        switch self {
        case .eco: return 0.85
        case .balanced: return 0.60
        case .fast: return 0.42
        }
    }
    var maxSide: CGFloat {
        switch self {
        case .eco: return 640
        case .balanced: return 720
        case .fast: return 840
        }
    }
    var labelKey: String {
        switch self {
        case .eco: return "power_eco"
        case .balanced: return "power_balanced"
        case .fast: return "power_fast"
        }
    }
}

/// Same keys/defaults as the Android SharedPreferences ("ar_prefs").
final class AppPrefs: ObservableObject {
    static let shared = AppPrefs()
    private let d = UserDefaults.standard

    @Published var uiLang: String { didSet { d.set(uiLang, forKey: "ui_lang"); L10n.setLanguage(uiLang) } }
    @Published var sourceLang: String { didSet { d.set(sourceLang, forKey: "source_lang") } }
    @Published var targetLang: String { didSet { d.set(targetLang, forKey: "target_lang") } }
    @Published var filterMode: FilterMode { didSet { d.set(filterMode.rawValue, forKey: "filter_mode") } }
    @Published var powerProfile: PowerProfile { didSet { d.set(powerProfile.rawValue, forKey: "power_profile") } }
    @Published var smartWake: Bool { didSet { d.set(smartWake, forKey: "smart_wake") } }
    @Published var blendMode: Bool { didSet { d.set(blendMode, forKey: "blend_mode") } }
    @Published var ttsEnabled: Bool { didSet { d.set(ttsEnabled, forKey: "tts_enabled") } }
    @Published var ttsSpeed: Double { didSet { d.set(ttsSpeed, forKey: "tts_speed") } }

    private init() {
        uiLang = d.string(forKey: "ui_lang") ?? "en"
        sourceLang = d.string(forKey: "source_lang") ?? "en"
        targetLang = d.string(forKey: "target_lang") ?? "ar"
        filterMode = FilterMode(rawValue: d.string(forKey: "filter_mode") ?? "") ?? .normal
        powerProfile = PowerProfile(rawValue: d.string(forKey: "power_profile") ?? "") ?? .balanced
        smartWake = d.object(forKey: "smart_wake") as? Bool ?? true
        blendMode = d.object(forKey: "blend_mode") as? Bool ?? true
        ttsEnabled = d.object(forKey: "tts_enabled") as? Bool ?? true
        ttsSpeed = d.object(forKey: "tts_speed") as? Double ?? 1.0
        L10n.setLanguage(uiLang)
    }
}
