import UIKit
import CoreVideo

struct SurfaceStyle {
    /// Opaque sampled surface colour; drawn with `bgAlpha`.
    let bgColor: UIColor
    let bgAlpha: CGFloat
    let textColor: UIColor

    static let defaultDark = SurfaceStyle(
        bgColor: UIColor(red: 12 / 255, green: 20 / 255, blue: 36 / 255, alpha: 1),
        bgAlpha: 230 / 255,
        textColor: .white
    )
}

/// Port of FrameAnalyzer.kt: tiny-gray motion tracking, blur gate and surface colour sampling.
enum FrameAnalyzer {
    static let flowW = 28
    static let flowH = 20
    private static let flowSearch = 3

    /// 28x20 grayscale thumbnail straight from the Y plane (~0.2 ms).
    static func extractTinyGray(_ pb: CVPixelBuffer) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: flowW * flowH)
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let raw = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return out }
        let base = raw.assumingMemoryBound(to: UInt8.self)
        let w = CVPixelBufferGetWidthOfPlane(pb, 0)
        let h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        for gy in 0..<flowH {
            let row = (gy * h / flowH) * stride
            for gx in 0..<flowW {
                out[gy * flowW + gx] = base[row + gx * w / flowW]
            }
        }
        return out
    }

    static func meanAbsDiff(_ a: [UInt8]?, _ b: [UInt8]?) -> Double {
        guard let a, let b, a.count == b.count else { return 999 }
        var sum = 0
        var count = 0
        var i = 0
        while i < a.count {
            sum += abs(Int(a[i]) - Int(b[i]))
            count += 1
            i += 2
        }
        return count == 0 ? 999 : Double(sum) / Double(count)
    }

    /// Block-matching optical shift (~0.25 ms) so AR cards follow the camera smoothly.
    static func estimateOpticalShift(prev: [UInt8]?, curr: [UInt8]?, viewW: CGFloat, viewH: CGFloat, mirrored: Bool) -> CGPoint? {
        guard let prev, let curr, prev.count == curr.count else { return nil }
        if meanAbsDiff(prev, curr) < 2.2 { return nil }

        let margin = flowSearch + 1
        var bestDx = 0, bestDy = 0
        var bestSad = Int.max, zeroSad = Int.max

        for dy in -flowSearch...flowSearch {
            for dx in -flowSearch...flowSearch {
                var sad = 0
                var y = margin
                while y < flowH - margin {
                    let rowPrev = y * flowW
                    let rowCurr = (y + dy) * flowW + dx
                    var x = margin
                    while x < flowW - margin {
                        sad += abs(Int(prev[rowPrev + x]) - Int(curr[rowCurr + x]))
                        x += 2
                    }
                    y += 2
                }
                if dx == 0 && dy == 0 { zeroSad = sad }
                if sad < bestSad {
                    bestSad = sad
                    bestDx = dx
                    bestDy = dy
                }
            }
        }

        if bestDx == 0 && bestDy == 0 { return nil }
        if Double(bestSad) > Double(zeroSad) * 0.80 { return nil }

        var sx = CGFloat(bestDx) / CGFloat(flowW) * viewW
        let sy = CGFloat(bestDy) / CGFloat(flowH) * viewH
        if mirrored { sx = -sx }
        if hypot(sx, sy) > 65 { return nil }
        return CGPoint(x: sx, y: sy)
    }

    /// Laplacian-variance blur gate on the Y plane (~1 ms).
    static func estimateSharpness(_ pb: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let raw = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return 100 }
        let base = raw.assumingMemoryBound(to: UInt8.self)
        let width = CVPixelBufferGetWidthOfPlane(pb, 0)
        let height = CVPixelBufferGetHeightOfPlane(pb, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        if width < 32 || height < 32 { return 100 }
        let step = max(1, min(width, height) / 160)
        let cols = width / step, rows = height / step
        if cols < 16 || rows < 16 { return 100 }

        @inline(__always) func luma(_ gx: Int, _ gy: Int) -> Int { Int(base[(gy * step) * stride + gx * step]) }

        var sum = 0.0, sumSq = 0.0
        var count = 0
        for y in 1..<(rows - 1) {
            for x in 1..<(cols - 1) {
                let lap = Double(luma(x, y - 1) + luma(x, y + 1) + luma(x - 1, y) + luma(x + 1, y) - 4 * luma(x, y))
                sum += lap
                sumSq += lap * lap
                count += 1
            }
        }
        if count == 0 { return 100 }
        let mean = sum / Double(count)
        return sumSq / Double(count) - mean * mean
    }
}

/// RGBA copy of an image for border colour sampling (Google Lens style blending).
final class PixelSampler {
    let width: Int
    let height: Int
    private let data: [UInt8]

    init?(cgImage: CGImage) {
        let w = cgImage.width, h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = buf.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        width = w
        height = h
        data = buf
    }

    private func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    /// Median border colour around a normalized (top-left origin) box.
    func sampleSurfaceStyle(_ normBox: CGRect) -> SurfaceStyle {
        let cw = width, ch = height
        if cw < 16 || ch < 16 { return .defaultDark }
        let bx = max(0, Int(normBox.minX * CGFloat(cw)))
        let by = max(0, Int(normBox.minY * CGFloat(ch)))
        let bw = max(4, Int(normBox.width * CGFloat(cw)))
        let bh = max(4, Int(normBox.height * CGFloat(ch)))

        let pad = 3
        let sx = max(0, bx - pad), sy = max(0, by - pad)
        let sw = min(cw - sx, bw + pad * 2)
        let sh = min(ch - sy, bh + pad * 2)
        if sw < 4 || sh < 4 { return .defaultDark }

        var rs: [Int] = [], gs: [Int] = [], bs: [Int] = []
        func push(_ px: Int, _ py: Int) {
            let (r, g, b) = rgb(sx + px, sy + py)
            rs.append(r); gs.append(g); bs.append(b)
        }
        let stepsX = min(6, sw)
        for i in 0..<stepsX {
            let px = (i * (sw - 1)) / max(1, stepsX - 1)
            push(px, 0)
            push(px, sh - 1)
        }
        let stepsY = min(4, sh)
        if stepsY > 2 {
            for j in 1..<(stepsY - 1) {
                let py = (j * (sh - 1)) / max(1, stepsY - 1)
                push(0, py)
                push(sw - 1, py)
            }
        }
        rs.sort(); gs.sort(); bs.sort()
        let r = rs[rs.count / 2], g = gs[gs.count / 2], b = bs[bs.count / 2]
        let lum = (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) / 255
        let text = lum > 0.52 ? UIColor(red: 11 / 255, green: 18 / 255, blue: 32 / 255, alpha: 1) : UIColor.white
        return SurfaceStyle(
            bgColor: UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1),
            bgAlpha: 240 / 255,
            textColor: text
        )
    }
}
