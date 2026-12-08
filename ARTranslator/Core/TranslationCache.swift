import Foundation

struct HistoryItem: Identifiable {
    let id = UUID()
    let source: String
    let translation: String
    let time: String
    let lang: String
}

/// Port of TranslationCache.kt: LRU + fuzzy previous-frame reuse + recent history.
final class TranslationCache: @unchecked Sendable {
    private let maxEntries: Int
    private let maxHistory: Int
    private let threshold: Double
    private let lock = NSLock()

    private var lru: [String: String] = [:]
    private var lruOrder: [String] = []
    private var prevFrame: [(key: String, raw: String, trans: String)] = []
    private var history: [HistoryItem] = []
    private let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init(maxEntries: Int = 320, maxHistory: Int = 30, threshold: Double = 0.88) {
        self.maxEntries = maxEntries
        self.maxHistory = maxHistory
        self.threshold = threshold
    }

    private func lruGet(_ k: String) -> String? {
        guard let v = lru[k] else { return nil }
        if let i = lruOrder.firstIndex(of: k) { lruOrder.remove(at: i) }
        lruOrder.append(k)
        return v
    }

    private func lruPut(_ k: String, _ v: String) {
        if lru[k] != nil, let i = lruOrder.firstIndex(of: k) { lruOrder.remove(at: i) }
        lru[k] = v
        lruOrder.append(k)
        while lruOrder.count > maxEntries {
            lru.removeValue(forKey: lruOrder.removeFirst())
        }
    }

    /// Returns (translation, stableSource?) where stableSource is set for a fuzzy previous-frame hit.
    func lookup(_ ckey: String) -> (translation: String, stableSource: String?)? {
        lock.lock()
        defer { lock.unlock() }
        if let v = lruGet(ckey) { return (v, nil) }
        let direction: String
        if let i = ckey.firstIndex(of: ":") { direction = String(ckey[..<i]) + ":" } else { direction = ":" }
        for p in prevFrame {
            if direction.count > 1 && !p.key.hasPrefix(direction) { continue }
            if TextPipeline.similarityRatio(ckey, p.key) >= threshold {
                return (p.trans, p.raw)
            }
        }
        return nil
    }

    func commitFrame(_ items: [(ckey: String, source: String, translation: String)], tgtLang: String, wasCached: [Bool]) {
        lock.lock()
        defer { lock.unlock() }
        var nextPrev: [(key: String, raw: String, trans: String)] = []
        var recentNorms = history.prefix(8).map { TextPipeline.normalizeKey($0.source) }
        let now = timeFmt.string(from: Date())

        for (idx, item) in items.enumerated() {
            if item.translation.isEmpty { continue }
            lruPut(item.ckey, item.translation)
            nextPrev.append((item.ckey, item.source, item.translation))

            let norm: String
            if let i = item.ckey.firstIndex(of: ":") { norm = String(item.ckey[item.ckey.index(after: i)...]) } else { norm = item.ckey }
            if !wasCached[idx] && norm.count >= 3 {
                let dup = recentNorms.contains { TextPipeline.similarityRatio(norm, $0) >= threshold }
                if !dup {
                    if history.count >= maxHistory { history.removeLast() }
                    history.insert(HistoryItem(source: item.source, translation: item.translation, time: now, lang: tgtLang), at: 0)
                    recentNorms.insert(norm, at: 0)
                }
            }
        }
        prevFrame = nextPrev
    }

    func getHistory() -> [HistoryItem] {
        lock.lock()
        defer { lock.unlock() }
        return history
    }

    func clearHistory() {
        lock.lock()
        defer { lock.unlock() }
        history.removeAll()
        prevFrame.removeAll()
    }
}
