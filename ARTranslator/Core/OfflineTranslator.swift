import Foundation
import MLKitTranslate

/// Port of OfflineTranslator.kt — Google ML Kit on-device translation (identical models to Android).
final class OfflineTranslator: @unchecked Sendable {
    private let lock = NSLock()
    // Keep max 2 translators in memory (same as the Android LruCache(2)).
    private var translators: [String: Translator] = [:]
    private var order: [String] = []

    private static let conditions = ModelDownloadConditions(allowsCellularAccess: true, allowsBackgroundDownloading: true)

    static func mlLang(_ code: String) -> TranslateLanguage {
        switch code {
        case "ar": return TranslateLanguage.arabic
        case "ur": return TranslateLanguage.urdu
        case "hi": return TranslateLanguage.hindi
        case "bn": return TranslateLanguage.bengali
        default: return TranslateLanguage.english
        }
    }

    /// Language codes whose models are on the device. English is always built in.
    static func downloadedLanguages() -> Set<String> {
        var out: Set<String> = ["en"]
        for model in ModelManager.modelManager().downloadedTranslateModels {
            let raw = model.language.rawValue
            if Lang.all.contains(raw) { out.insert(raw) }
        }
        return out
    }

    static func downloadLanguage(_ code: String) async -> Bool {
        if code == "en" { return true }
        let t = Translator.translator(options: TranslatorOptions(sourceLanguage: .english, targetLanguage: mlLang(code)))
        return await withCheckedContinuation { cont in
            t.downloadModelIfNeeded(with: conditions) { error in
                _ = t // keep the translator alive until the download finishes
                cont.resume(returning: error == nil)
            }
        }
    }

    static func deleteLanguage(_ code: String) async -> Bool {
        if code == "en" { return false }
        let model = TranslateRemoteModel.translateRemoteModel(language: mlLang(code))
        return await withCheckedContinuation { cont in
            ModelManager.modelManager().deleteDownloadedModel(model) { error in
                cont.resume(returning: error == nil)
            }
        }
    }

    private func client(_ src: String, _ tgt: String) -> Translator {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(src)->\(tgt)"
        if let t = translators[key] {
            if let i = order.firstIndex(of: key) { order.remove(at: i) }
            order.append(key)
            return t
        }
        let t = Translator.translator(options: TranslatorOptions(sourceLanguage: Self.mlLang(src), targetLanguage: Self.mlLang(tgt)))
        translators[key] = t
        order.append(key)
        while order.count > 2 {
            translators.removeValue(forKey: order.removeFirst())
        }
        return t
    }

    /// Downloads the language pair if needed. Returns (ready, localized status key).
    func ensureReady(src: String, tgt: String) async -> (Bool, String) {
        if src == tgt { return (true, "status_same_lang") }
        let c = client(src, tgt)
        let ok: Bool = await withCheckedContinuation { cont in
            c.downloadModelIfNeeded(with: Self.conditions) { error in
                cont.resume(returning: error == nil)
            }
        }
        return ok ? (true, "status_ready_offline") : (false, "status_model_fallback")
    }

    func translate(_ text: String, src: String, tgt: String) async -> String? {
        if src == tgt { return nil }

        // 1. Phrasebook & glossary first (instant)
        if let hit = ConfigRepository.shared.lookupPhrase(text, src: src, tgt: tgt) { return hit }

        // 2. ML Kit on-device translation
        let prepared = src == "en" ? TextPipeline.smartCaseNormalize(text) : text
        let c = client(src, tgt)
        let result: String? = await withCheckedContinuation { cont in
            c.translate(prepared) { out, error in
                cont.resume(returning: error == nil ? out : nil)
            }
        }
        if let r = result, TextPipeline.isValidTranslation(r, tgt) {
            return TextPipeline.normalizeSpaces(r)
        }
        return nil
    }
}
