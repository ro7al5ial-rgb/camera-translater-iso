import UIKit
import Vision
import MLKitVision
import MLKitTextRecognitionCommon
import MLKitTextRecognitionDevanagari

struct OcrBlock {
    let text: String
    /// Normalized (0...1, top-left origin) box in the full upright frame.
    let normBox: CGRect
    /// Degrees.
    let angle: CGFloat
    let lines: Int
    let surface: SurfaceStyle
}

enum OcrSupport {
    case builtIn
    case unsupported
}

/// Port of OcrEngine.kt.
/// Android: ML Kit Latin (EN) + Tesseract (AR/UR/HI/BN, downloaded on demand).
/// iPhone:  Apple Vision (EN, AR, and UR via the Arabic script model) + ML Kit Devanagari (HI). Nothing to download.
final class OcrEngine: @unchecked Sendable {
    private lazy var devanagari: TextRecognizer = TextRecognizer.textRecognizer(options: DevanagariTextRecognizerOptions())

    private struct Line {
        let text: String
        let rect: CGRect   // normalized, top-left origin, relative to the OCR image
        let angle: CGFloat
    }

    static let visionLanguages: [String] = {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        return (try? req.supportedRecognitionLanguages()) ?? []
    }()

    static func visionCode(for lang: String) -> String? {
        switch lang {
        case "en":
            return visionLanguages.first { $0 == "en-US" } ?? visionLanguages.first { $0.hasPrefix("en") } ?? "en-US"
        case "ar", "ur":
            // Urdu is written in Arabic script; Vision's Arabic model reads it reasonably well.
            return visionLanguages.first { $0 == "ar-SA" } ?? visionLanguages.first { $0.hasPrefix("ar") }
        default:
            return nil
        }
    }

    static func support(for lang: String) -> OcrSupport {
        if lang == "hi" { return .builtIn }
        return visionCode(for: lang) != nil ? .builtIn : .unsupported
    }

    func detectBlocks(ocrImage: CGImage, sampler: PixelSampler, roi: CGRect?, srcLang: String) async -> [OcrBlock] {
        if ocrImage.width < 16 || ocrImage.height < 16 { return [] }
        if srcLang == "hi" {
            return await detectDevanagari(ocrImage, sampler: sampler, roi: roi)
        }
        guard let code = Self.visionCode(for: srcLang) else { return [] }
        return detectVision(ocrImage, sampler: sampler, roi: roi, srcLang: srcLang, code: code)
    }

    // MARK: Apple Vision

    private func detectVision(_ image: CGImage, sampler: PixelSampler, roi: CGRect?, srcLang: String, code: String) -> [OcrBlock] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = [code]
        req.usesLanguageCorrection = (srcLang == "en")
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        do {
            try handler.perform([req])
        } catch {
            return []
        }

        let w = CGFloat(image.width), h = CGFloat(image.height)
        var lines: [Line] = []
        for obs in req.results ?? [] {
            guard let cand = obs.topCandidates(1).first, cand.confidence >= 0.3 else { continue }
            let bb = obs.boundingBox // bottom-left origin
            let rect = CGRect(x: bb.minX, y: 1 - bb.maxY, width: bb.width, height: bb.height)
            if rect.width * w < 10 || rect.height * h < 7 { continue }
            let dx = (obs.topRight.x - obs.topLeft.x) * w
            let dy = -(obs.topRight.y - obs.topLeft.y) * h
            lines.append(Line(text: cand.string, rect: rect, angle: Self.estimateAngle(dx: dx, dy: dy)))
        }

        // ML Kit Latin returned paragraphs on Android; Vision returns lines, so regroup English into blocks.
        let groups = srcLang == "en" ? Self.groupLines(lines) : lines.map { [$0] }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        var out: [OcrBlock] = []
        for g in groups {
            let cleaned = g.compactMap { l -> String? in
                let c = srcLang == "en" ? TextPipeline.sanitizeOcrText(l.text) : TextPipeline.normalizeSpaces(l.text)
                return c.isEmpty ? nil : c
            }
            if cleaned.isEmpty { continue }
            let combined = TextPipeline.normalizeSpaces(cleaned.joined(separator: " "))
            guard TextPipeline.isTranslatableText(combined, srcLang) else { continue }
            let local = g.dropFirst().reduce(g[0].rect) { $0.union($1.rect) }.intersection(unit)
            if local.isNull || local.isEmpty { continue }
            out.append(OcrBlock(
                text: combined,
                normBox: Self.mapToFullFrame(local, roi),
                angle: g[0].angle,
                lines: min(4, max(1, cleaned.count)),
                surface: sampler.sampleSurfaceStyle(local)
            ))
        }
        return out
    }

    private static func groupLines(_ lines: [Line]) -> [[Line]] {
        let sorted = lines.sorted { $0.rect.minY < $1.rect.minY }
        var groups: [[Line]] = []
        for l in sorted {
            var placed = false
            for i in groups.indices.reversed() {
                guard groups[i].count < 4, let last = groups[i].last else { continue }
                let gap = l.rect.minY - last.rect.maxY
                let hRatio = l.rect.height / max(last.rect.height, 0.0001)
                let overlap = min(l.rect.maxX, last.rect.maxX) - max(l.rect.minX, last.rect.minX)
                let minW = min(l.rect.width, last.rect.width)
                if gap > -last.rect.height * 0.3 && gap < last.rect.height * 0.8
                    && hRatio > 0.6 && hRatio < 1.6 && overlap > minW * 0.3 {
                    groups[i].append(l)
                    placed = true
                    break
                }
            }
            if !placed { groups.append([l]) }
        }
        return groups
    }

    // MARK: ML Kit Devanagari (Hindi)

    private func detectDevanagari(_ image: CGImage, sampler: PixelSampler, roi: CGRect?) async -> [OcrBlock] {
        let visionImage = VisionImage(image: UIImage(cgImage: image))
        visionImage.orientation = .up
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let recognizer = devanagari
        return await withCheckedContinuation { cont in
            recognizer.process(visionImage) { result, error in
                guard let result, error == nil else {
                    cont.resume(returning: [])
                    return
                }
                var out: [OcrBlock] = []
                for block in result.blocks {
                    let f = block.frame
                    if f.width < 10 || f.height < 7 { continue }
                    let cleaned = block.lines.map { TextPipeline.normalizeSpaces($0.text) }.filter { !$0.isEmpty }
                    if cleaned.isEmpty { continue }
                    let combined = TextPipeline.normalizeSpaces(cleaned.joined(separator: " "))
                    guard TextPipeline.isTranslatableText(combined, "hi") else { continue }
                    let local = CGRect(x: f.minX / w, y: f.minY / h, width: f.width / w, height: f.height / h)
                        .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                    if local.isNull || local.isEmpty { continue }
                    var angle: CGFloat = 0
                    let pts = block.cornerPoints.map { $0.cgPointValue }
                    if pts.count >= 2 {
                        angle = Self.estimateAngle(dx: pts[1].x - pts[0].x, dy: pts[1].y - pts[0].y)
                    }
                    out.append(OcrBlock(
                        text: combined,
                        normBox: Self.mapToFullFrame(local, roi),
                        angle: angle,
                        lines: min(4, max(1, cleaned.count)),
                        surface: sampler.sampleSurfaceStyle(local)
                    ))
                }
                cont.resume(returning: out)
            }
        }
    }

    // MARK: Helpers

    static func mapToFullFrame(_ r: CGRect, _ roi: CGRect?) -> CGRect {
        guard let roi else { return r }
        return CGRect(x: roi.minX + r.minX * roi.width,
                      y: roi.minY + r.minY * roi.height,
                      width: r.width * roi.width,
                      height: r.height * roi.height)
    }

    static func estimateAngle(dx: CGFloat, dy: CGFloat) -> CGFloat {
        if abs(dx) < 1 { return 0 }
        let deg = atan2(dy, dx) * 180 / .pi
        return (abs(deg) < 2.2 || abs(deg) > 25) ? 0 : deg
    }
}
