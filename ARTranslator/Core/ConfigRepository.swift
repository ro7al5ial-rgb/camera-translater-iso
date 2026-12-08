import Foundation

struct MobileConfig {
    var throttleMs: Double = 600
    var idleRescanMs: Double = 4000
    var sceneChangeDiff: Double = 4.2
    var maxImageSide: Int = 720
    var similarityThreshold: Double = 0.88
    var blurSharpnessThreshold: Double = 14.0
    var maxHistory: Int = 30
    var maxCacheEntries: Int = 320
}

/// Loads shared_config.json + phrasebook.json (same files as the Android assets).
final class ConfigRepository: @unchecked Sendable {
    static let shared = ConfigRepository()

    private let lock = NSLock()
    private var loaded = false

    private(set) var mobileConfig = MobileConfig()
    private(set) var glossary: [String: String] = [:]
    private(set) var techAcronyms: Set<String> = []
    private(set) var unitSuffixes: [String] = []
    private(set) var domainLexicon: Set<String> = []
    private(set) var languageNames: [String: String] = Lang.labels
    // srcLang -> (normalizedKey -> [tgtLang: translation])
    private var phraseIndex: [String: [String: [String: String]]] = [:]

    private static let lowerWord = Rx("[a-z]+")

    func ensureLoaded() {
        lock.lock()
        defer { lock.unlock() }
        if loaded { return }
        loadSharedConfig()
        loadPhrasebook()
        loaded = true
    }

    private func loadJSON(_ name: String) -> [String: Any]? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    private func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    private func loadSharedConfig() {
        guard let json = loadJSON("shared_config") else { return }
        let profiles = json["profiles"] as? [String: Any]
        let sim = profiles?["mobile_sim"] as? [String: Any]
        let client = sim?["client"] as? [String: Any]
        let thr = json["thresholds"] as? [String: Any]

        var cfg = MobileConfig()
        cfg.throttleMs = num(client?["throttle_ms"]) ?? cfg.throttleMs
        cfg.idleRescanMs = num(client?["idle_rescan_ms"]) ?? cfg.idleRescanMs
        cfg.sceneChangeDiff = num(client?["scene_change_diff"]) ?? cfg.sceneChangeDiff
        cfg.maxImageSide = Int(num(sim?["max_image_side"]) ?? Double(cfg.maxImageSide))
        cfg.similarityThreshold = num(thr?["similarity"]) ?? cfg.similarityThreshold
        cfg.blurSharpnessThreshold = num(thr?["blur_sharpness"]) ?? cfg.blurSharpnessThreshold
        cfg.maxHistory = Int(num(thr?["max_history"]) ?? Double(cfg.maxHistory))
        cfg.maxCacheEntries = Int(num(thr?["max_cache_entries"]) ?? Double(cfg.maxCacheEntries))
        mobileConfig = cfg

        techAcronyms = Set((json["tech_acronyms"] as? [String] ?? []).map { $0.lowercased() })
        unitSuffixes = (json["unit_suffixes"] as? [String] ?? []).map { $0.lowercased() }.sorted { $0.count > $1.count }

        var glos: [String: String] = [:]
        var lex = Set<String>()
        for (k, v) in json["glossary"] as? [String: Any] ?? [:] {
            let key = k.lowercased()
            glos[key] = v as? String ?? ""
            for w in Self.lowerWord.allMatches(key) where w.count >= 3 { lex.insert(w) }
        }
        for w in json["ocr_lexicon_extra"] as? [String] ?? [] {
            let lw = w.lowercased()
            if !lw.isEmpty { lex.insert(lw) }
        }
        glossary = glos
        domainLexicon = lex
    }

    private func loadPhrasebook() {
        guard let json = loadJSON("phrasebook") else { return }
        if let langs = json["languages"] as? [String: String], !langs.isEmpty {
            languageNames = langs
        }

        var enIndex: [String: [String: String]] = [:]
        var arIndex: [String: [String: String]] = [:]
        var lexExtra = domainLexicon

        for item in json["phrases"] as? [[String: Any]] ?? [] {
            var entry: [String: String] = [:]
            for code in Lang.all {
                if let v = item[code] as? String, !v.isEmpty { entry[code] = v }
            }
            if let enVal = entry["en"] {
                let nk = TextPipeline.normalizeKey(enVal)
                if !nk.isEmpty { enIndex[nk] = entry }
                for w in Self.lowerWord.allMatches(enVal.lowercased()) where w.count >= 3 { lexExtra.insert(w) }
            }
            if let arVal = entry["ar"] {
                let nk = TextPipeline.normalizeKey(arVal)
                if !nk.isEmpty { arIndex[nk] = entry }
            }
        }
        domainLexicon = lexExtra
        phraseIndex = ["en": enIndex, "ar": arIndex]
    }

    private static let trailingPunct = Rx("[:.!؟?…]+$")

    func lookupPhrase(_ text: String, src: String, tgt: String) -> String? {
        let nk = TextPipeline.normalizeKey(text)
        if let hit = phraseIndex[src]?[nk]?[tgt], !hit.isEmpty { return hit }
        if src == "en" && tgt == "ar" { return lookupGlossary(text) }
        return nil
    }

    private func lookupGlossary(_ text: String) -> String? {
        let key = Self.trailingPunct
            .replace(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let g = glossary[key] { return g }
        if key.contains("/") && key.count <= 40 {
            let parts = key.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if (2...3).contains(parts.count) && parts.allSatisfy({ glossary[$0] != nil }) {
                return parts.compactMap { glossary[$0] }.joined(separator: " / ")
            }
        }
        return nil
    }
}
