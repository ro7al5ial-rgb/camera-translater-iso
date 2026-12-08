import UIKit
import CoreImage
import QuartzCore

struct TranslatedCard {
    let id: String
    let source: String
    let translation: String
    /// Normalized, top-left origin, full upright frame.
    let normBox: CGRect
    let angle: CGFloat
    let surface: SurfaceStyle
}

struct PipelineResult {
    let cards: [TranslatedCard]
    let blockCount: Int
    let ocrMs: Int
    let transMs: Int
}

/// Frame-by-frame logic from MainActivity.analyzeFrame: motion tracking, smart-wake, blur gate,
/// throttled OCR → phrasebook/cache/ML Kit translation.
final class LivePipeline: @unchecked Sendable {
    struct Settings {
        var ready = false
        var src = "en"
        var tgt = "ar"
        var filter: FilterMode = .normal
        var power: PowerProfile = .balanced
        var smartWake = true
        var mirrored = false
        var paused = false
        var photoMode = false
        /// Scan frame, normalized in image space (nil = full frame).
        var roi: CGRect?
        /// On-screen size of the full camera image (aspect-fill), for motion shift in points.
        var displayedSize = CGSize(width: 390, height: 844)
    }

    let ocr = OcrEngine()
    let translator = OfflineTranslator()

    var onShift: (@Sendable (CGFloat, CGFloat) -> Void)?
    var onLiveResult: (@Sendable (PipelineResult) -> Void)?
    var onFrameSize: (@Sendable (CGSize) -> Void)?

    // Shared state (lock protected)
    private let lock = NSLock()
    private var _settings = Settings()
    private var _cache: TranslationCache?
    private var _lastOcrGray: [UInt8]?
    private var _processing = false
    private var _generation = 0
    private var _captureRequest: (@Sendable (CGImage?) -> Void)?

    // Camera-queue only
    private var lastFrameSize = CGSize.zero
    private var prevFlowGray: [UInt8]?
    private var lastFlowTime: CFTimeInterval = 0
    private var lastOcrTime: CFTimeInterval = 0

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var settings: Settings { locked { _settings } }
    func update(_ change: (inout Settings) -> Void) { locked { change(&_settings) } }

    var cache: TranslationCache? { locked { _cache } }
    func setCache(_ c: TranslationCache) { locked { _cache = c } }

    var generation: Int { locked { _generation } }

    /// Forget the last scene so the next frame is scanned again, and drop in-flight results.
    func invalidateScene() {
        locked {
            _lastOcrGray = nil
            _generation += 1
        }
    }

    /// The next camera frame (upright, unmirrored, ≤1280px) is handed to `completion`.
    func requestCapture(_ completion: @escaping @Sendable (CGImage?) -> Void) {
        locked { _captureRequest = completion }
    }

    // MARK: Camera frames

    func handle(_ pb: CVPixelBuffer) {
        let size = CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        if size != lastFrameSize {
            lastFrameSize = size
            onFrameSize?(size)
        }

        let capture: (@Sendable (CGImage?) -> Void)? = locked {
            let c = _captureRequest
            _captureRequest = nil
            return c
        }
        if let capture {
            capture(ImageFilter.prepare(CIImage(cvPixelBuffer: pb), maxSide: 1280, mirrored: false, roi: nil))
        }

        let s = settings
        guard s.ready, !s.paused, !s.photoMode else { return }

        let now = CACurrentMediaTime()
        let curr = FrameAnalyzer.extractTinyGray(pb)
        if now - lastFlowTime >= 0.055 {
            lastFlowTime = now
            if let shift = FrameAnalyzer.estimateOpticalShift(prev: prevFlowGray, curr: curr,
                                                              viewW: s.displayedSize.width, viewH: s.displayedSize.height,
                                                              mirrored: s.mirrored) {
                onShift?(shift.x, shift.y)
            }
            prevFlowGray = curr
        }

        let cfg = ConfigRepository.shared.mobileConfig
        let throttle = s.src == "en" ? s.power.throttle : max(s.power.throttle, 1.1)
        if s.smartWake {
            let diff = FrameAnalyzer.meanAbsDiff(curr, locked { _lastOcrGray })
            let needIdleRescan = (now - lastOcrTime) * 1000 >= cfg.idleRescanMs
            if diff < cfg.sceneChangeDiff && !needIdleRescan { return }
        }
        guard now - lastOcrTime >= throttle else { return }
        let began: Bool = locked {
            if _processing { return false }
            _processing = true
            return true
        }
        guard began else { return }

        if FrameAnalyzer.estimateSharpness(pb) < cfg.blurSharpnessThreshold {
            locked { _processing = false }
            return
        }

        lastOcrTime = now
        let gen: Int = locked {
            _lastOcrGray = curr
            return _generation
        }

        guard let image = ImageFilter.prepare(CIImage(cvPixelBuffer: pb), maxSide: s.power.maxSide,
                                              mirrored: s.mirrored, roi: s.roi) else {
            locked { _processing = false }
            return
        }

        Task.detached(priority: .userInitiated) { [self] in
            let result = await self.recognizeAndTranslate(image, roi: s.roi, settings: s)
            self.locked { self._processing = false }
            if self.generation == gen {
                self.onLiveResult?(result)
            }
        }
    }

    // MARK: OCR + translation

    func recognizeAndTranslate(_ base: CGImage, roi: CGRect?, settings s: Settings) async -> PipelineResult {
        let t0 = CACurrentMediaTime()
        guard let sampler = PixelSampler(cgImage: base) else {
            return PipelineResult(cards: [], blockCount: 0, ocrMs: 0, transMs: 0)
        }
        let ocrImage = ImageFilter.apply(base, s.filter)
        let blocks = await ocr.detectBlocks(ocrImage: ocrImage, sampler: sampler, roi: roi, srcLang: s.src)
        let ocrMs = Int((CACurrentMediaTime() - t0) * 1000)
        if blocks.isEmpty {
            return PipelineResult(cards: [], blockCount: 0, ocrMs: ocrMs, transMs: 0)
        }
        let t1 = CACurrentMediaTime()
        let cards = await translateBlocks(blocks, src: s.src, tgt: s.tgt)
        let transMs = Int((CACurrentMediaTime() - t1) * 1000)
        return PipelineResult(cards: cards, blockCount: blocks.count, ocrMs: ocrMs, transMs: transMs)
    }

    private func translateBlocks(_ blocks: [OcrBlock], src: String, tgt: String) async -> [TranslatedCard] {
        guard let cache else { return [] }
        var resolved: [TranslatedCard] = []
        var commits: [(ckey: String, source: String, translation: String)] = []
        var wasCached: [Bool] = []
        var seenIds: [String: Int] = [:]

        for blk in blocks {
            let norm = TextPipeline.normalizeKey(blk.text)
            let ckey = "\(src)>\(tgt):\(norm)"
            let translation: String?
            let stableSource: String
            let isCached: Bool

            if let hit = cache.lookup(ckey) {
                translation = hit.translation
                stableSource = hit.stableSource ?? blk.text
                isCached = true
            } else {
                translation = await translator.translate(blk.text, src: src, tgt: tgt)
                stableSource = blk.text
                isCached = false
            }

            guard let translation, !translation.isEmpty else { continue }
            commits.append((ckey, stableSource, translation))
            wasCached.append(isCached)

            let base = String(norm.prefix(32))
            let count = seenIds[base] ?? 0
            seenIds[base] = count + 1
            resolved.append(TranslatedCard(
                id: count == 0 ? base : "\(base)#\(count)",
                source: stableSource,
                translation: translation,
                normBox: blk.normBox,
                angle: blk.angle,
                surface: blk.surface
            ))
        }
        cache.commitFrame(commits, tgtLang: tgt, wasCached: wasCached)
        return resolved
    }
}
