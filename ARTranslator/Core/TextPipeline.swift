import Foundation

/// Port of TextPipeline.kt — OCR cleanup, translatability gates and translation validation.
enum TextPipeline {
    private static let whitespace = Rx(#"\s+"#)
    private static let edgeJunk = Rx(#"^[\s•·▪▫◦‣►▸›»«‹|¦_=~\^*`"'<>()\[\]\{\}—–\-]+|[\s•·▪▫◦‣►▸›»«‹|¦_=~\^*`"'<>()\[\]\{\}—–\-]+$"#)
    private static let urlOrEmail = Rx(#"^(https?://|www\.|\S+@\S+\.\S+)"#, [.caseInsensitive])
    private static let codeLike = Rx(#"^[A-Z0-9][A-Z0-9\-_/.:+#]+$"#)
    static let arabic = Rx(#"[\x{0600}-\x{06FF}]"#)
    static let latin = Rx("[A-Za-z]")
    private static let spacedLetters = Rx(#"(?<![A-Za-z])([A-Za-z](?: [A-Za-z]){2,})(?![A-Za-z])"#)
    private static let arDiacritics = Rx(#"[\x{0610}-\x{061A}\x{064B}-\x{065F}\x{0670}\x{06D6}-\x{06ED}\x{0640}]"#)
    private static let keyPunct = Rx(#"[^\p{L}\p{N}\s]"#)
    private static let word4 = Rx("[A-Za-z]{4,}")
    private static let alefs = Rx("[أإآٱ]")
    private static let segmentSplit = Rx(#" {2,}|\t+"#)
    private static let letterRun = Rx("[A-Za-z]+")
    private static let digit0 = Rx("(?<=[A-Za-z])0(?=[A-Za-z])")
    private static let digit1 = Rx("(?<=[A-Za-z])1(?=[A-Za-z])")
    private static let digit4 = Rx("(?<=[A-Za-z])4(?=[A-Za-z])")
    private static let digit5 = Rx("(?<=[A-Za-z])5(?=[A-Za-z])")
    private static let leading5 = Rx(#"\b5(?=[A-Za-z]{3,})"#)
    private static let leading0 = Rx(#"\b0(?=[A-Za-z]{3,})"#)

    static let scripts: [String: Rx] = [
        "ar": arabic,
        "ur": arabic,
        "en": latin,
        "hi": Rx(#"[\x{0900}-\x{097F}]"#),
        "bn": Rx(#"[\x{0980}-\x{09FF}]"#)
    ]

    private static let ocrConfusions: [(String, String)] = [
        ("rn", "m"), ("vv", "w"), ("cl", "d"), ("ii", "ll"), ("li", "h"), ("nn", "m")
    ]

    static func normalizeSpaces(_ text: String) -> String {
        whitespace.replace(text, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizeKey(_ text: String) -> String {
        var t = arDiacritics.replace(text.lowercased(), with: "")
        t = alefs.replace(t, with: "ا")
        t = t.replacingOccurrences(of: "ى", with: "ي")
            .replacingOccurrences(of: "ة", with: "ه")
            .replacingOccurrences(of: "ؤ", with: "و")
            .replacingOccurrences(of: "ئ", with: "ي")
        t = keyPunct.replace(t, with: " ").replacingOccurrences(of: "_", with: " ")
        return normalizeSpaces(t)
    }

    /// Rejoins spaced-out packaging letters like "R O O M  S P R A Y" -> "ROOM SPRAY".
    static func rejoinSpacedLetters(_ text: String) -> String {
        if text.count < 5 { return text }
        let segments = segmentSplit.split(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let rebuilt = segments.map { seg -> String in
            let tokens = seg.components(separatedBy: " ")
            let singleAlpha = tokens.filter { $0.count == 1 && $0.first!.isLetter }.count
            if tokens.count >= 3 && Double(singleAlpha) >= Double(tokens.count) * 0.8 {
                return tokens.joined()
            }
            return spacedLetters.replace(seg) { m, ns in
                ns.substring(with: m.range(at: 1)).replacingOccurrences(of: " ", with: "")
            }
        }
        return normalizeSpaces(rebuilt.joined(separator: " "))
    }

    private static func startsWithUnit(_ text: String, _ pos: Int) -> Bool {
        guard let run = letterRun.match(in: text, at: pos) else { return false }
        return ConfigRepository.shared.unitSuffixes.contains(run.lowercased())
    }

    static func sanitizeOcrText(_ raw: String) -> String {
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        var text = rejoinSpacedLetters(raw)
        if text.isEmpty { return "" }

        text = edgeJunk.replace(text, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        for s in ["™", "®", "©"] { text = text.replacingOccurrences(of: s, with: "") }

        text = digit0.replace(text, with: "o")
        text = digit1.replace(text, with: "l")
        text = digit4.replace(text, with: "a")
        text = digit5.replace(text, with: "s")

        let before5 = text
        text = leading5.replace(text) { m, _ in
            startsWithUnit(before5, m.range.location + m.range.length) ? "5" : "S"
        }
        let before0 = text
        text = leading0.replace(text) { m, _ in
            startsWithUnit(before0, m.range.location + m.range.length) ? "0" : "O"
        }

        text = correctOcrWords(text)
        return normalizeSpaces(text)
    }

    private static func correctOcrWords(_ text: String) -> String {
        guard latin.test(text) else { return text }
        let lex = ConfigRepository.shared.domainLexicon
        if lex.isEmpty { return text }
        return word4.replace(text) { m, ns in
            let w = ns.substring(with: m.range)
            let low = w.lowercased()
            if lex.contains(low) { return w }
            for (bad, good) in ocrConfusions where low.contains(bad) {
                let cand = low.replacingOccurrences(of: bad, with: good)
                if lex.contains(cand) { return matchCase(w, cand) }
            }
            return w
        }
    }

    private static func matchCase(_ src: String, _ fixed: String) -> String {
        if src.allSatisfy({ $0.isUppercase }) { return fixed.uppercased() }
        if src.first?.isUppercase == true { return fixed.prefix(1).uppercased() + fixed.dropFirst() }
        return fixed
    }

    static func isTranslatableEnglish(_ text: String) -> Bool {
        if text.count < 2 { return false }
        if urlOrEmail.test(text) { return false }

        let letters = latin.count(text)
        if letters < 2 { return false }

        let cfg = ConfigRepository.shared
        let tokens = text.components(separatedBy: " ")
        if tokens.count == 1 {
            let tok = tokens[0]
            if tok.contains(where: { $0.isNumber }) && letters <= 4 { return false }
            let bare = tok.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!?-")).lowercased()
            if tok.allSatisfy({ !$0.isLetter || $0.isUppercase }) && cfg.glossary[bare] == nil {
                if cfg.techAcronyms.contains(bare) || bare.count <= 2 { return false }
            }
            if codeLike.test(text) && text.contains(where: { $0.isNumber }) { return false }
        }
        return true
    }

    static func isTranslatableText(_ text: String, _ srcLang: String) -> Bool {
        if srcLang == "en" { return isTranslatableEnglish(text) }
        if text.count < 2 { return false }
        if urlOrEmail.test(text) { return false }
        guard let script = scripts[srcLang] else { return text.contains(where: { $0.isLetter }) }
        return script.count(text) >= 2
    }

    static func smartCaseNormalize(_ text: String) -> String {
        let letters = text.filter { $0.isASCII && $0.isLetter }
        if letters.isEmpty { return text }
        let upperRatio = Double(letters.filter { $0.isUppercase }.count) / Double(letters.count)
        if upperRatio >= 0.78 && letters.count >= 3 { return sentenceCase(text) }
        let words = text.components(separatedBy: " ")
        if words.count >= 3 {
            let titleCount = words.filter { w in
                w.count > 1 && w.first!.isUppercase && w.dropFirst().allSatisfy { $0.isLowercase }
            }.count
            if Double(titleCount) / Double(words.count) >= 0.8 { return sentenceCase(text) }
        }
        return text
    }

    private static func sentenceCase(_ text: String) -> String {
        let low = text.lowercased()
        return low.count > 1 ? low.prefix(1).uppercased() + low.dropFirst() : low
    }

    static func isValidTranslation(_ translated: String, _ tgtLang: String) -> Bool {
        if translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        guard let script = scripts[tgtLang] else { return true }
        let hits = script.count(translated)
        let letters = translated.filter { $0.isLetter }.count
        if hits < 2 { return false }
        if tgtLang == "ar" {
            let lat = latin.count(translated)
            let tot = hits + lat
            if tot > 0 && Double(hits) / Double(tot) < 0.42 { return false }
        } else if letters > 0 && Double(hits) / Double(letters) < 0.5 {
            return false
        }
        let words = translated.components(separatedBy: " ")
        if words.count >= 6 && Double(Set(words).count) / Double(words.count) < 0.35 { return false }
        return true
    }

    static func similarityRatio(_ a: String, _ b: String) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1 }
        let ca = Array(a), cb = Array(b)
        let maxLen = max(ca.count, cb.count)
        if Double(abs(ca.count - cb.count)) > Double(maxLen) * 0.35 { return 0 }
        return 1 - Double(levenshtein(ca, cb)) / Double(maxLen)
    }

    private static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        let m = a.count, n = b.count
        var prev = Array(0...n)
        var curr = [Int](repeating: 0, count: n + 1)
        if m == 0 { return n }
        for i in 1...m {
            curr[0] = i
            if n > 0 {
                for j in 1...n {
                    let cost = a[i - 1] == b[j - 1] ? 0 : 1
                    curr[j] = min(min(curr[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost)
                }
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }
}
