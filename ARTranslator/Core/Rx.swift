import Foundation

/// Small NSRegularExpression wrapper so the Kotlin regex code ports 1:1 (ICU supports the same syntax).
final class Rx {
    let re: NSRegularExpression

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        // Patterns are compile-time constants; a failure here is a programming error.
        re = try! NSRegularExpression(pattern: pattern, options: options)
    }

    private func full(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }

    func test(_ s: String) -> Bool { re.firstMatch(in: s, range: full(s)) != nil }

    func count(_ s: String) -> Int { re.numberOfMatches(in: s, range: full(s)) }

    func replace(_ s: String, with template: String) -> String {
        re.stringByReplacingMatches(in: s, range: full(s), withTemplate: NSRegularExpression.escapedTemplate(for: template))
    }

    /// Replace each match with the closure's result. The closure receives the match and the original string.
    func replace(_ s: String, _ transform: (NSTextCheckingResult, NSString) -> String) -> String {
        let ns = s as NSString
        let matches = re.matches(in: s, range: full(s))
        if matches.isEmpty { return s }
        let out = NSMutableString(string: s)
        for m in matches.reversed() {
            out.replaceCharacters(in: m.range, with: transform(m, ns))
        }
        return out as String
    }

    func split(_ s: String) -> [String] {
        let sentinel = "\u{0001}"
        return replace(s, with: sentinel).components(separatedBy: sentinel)
    }

    func allMatches(_ s: String) -> [String] {
        let ns = s as NSString
        return re.matches(in: s, range: full(s)).map { ns.substring(with: $0.range) }
    }

    /// First match starting exactly at UTF-16 offset `pos`.
    func match(in s: String, at pos: Int) -> String? {
        let ns = s as NSString
        guard pos >= 0, pos < ns.length,
              let m = re.firstMatch(in: s, range: NSRange(location: pos, length: ns.length - pos)),
              m.range.location == pos else { return nil }
        return ns.substring(with: m.range)
    }
}
