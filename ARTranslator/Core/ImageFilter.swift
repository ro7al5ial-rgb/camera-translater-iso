import CoreImage
import CoreImage.CIFilterBuiltins

/// Port of ImageFilter.kt using Core Image (GPU accelerated).
enum ImageFilter {
    static let context = CIContext(options: [.cacheIntermediates: false])

    static func apply(_ input: CIImage, _ mode: FilterMode) -> CIImage {
        switch mode {
        case .normal:
            return input
        case .contrast:
            let f = CIFilter.colorControls()
            f.inputImage = input
            f.contrast = 1.55
            f.saturation = 1
            f.brightness = 0
            return f.outputImage ?? input
        case .documentBW:
            return documentBW(input)
        case .sharpen:
            let f = CIFilter.sharpenLuminance()
            f.inputImage = input
            f.sharpness = 1.2
            return f.outputImage ?? input
        }
    }

    private static func documentBW(_ input: CIImage) -> CIImage {
        let mono = CIFilter.colorControls()
        mono.inputImage = input
        mono.saturation = 0
        guard let gray = mono.outputImage else { return input }

        // Global mean luminance → adaptive threshold (same rule as Android: mean - 14, clamped 60...200)
        let avg = CIFilter.areaAverage()
        avg.inputImage = gray
        avg.extent = gray.extent
        var px = [UInt8](repeating: 0, count: 4)
        if let out = avg.outputImage {
            context.render(out, toBitmap: &px, rowBytes: 4,
                           bounds: CGRect(origin: out.extent.origin, size: CGSize(width: 1, height: 1)),
                           format: .RGBA8, colorSpace: nil)
        }
        let threshold = min(max(Double(px[0]) - 14, 60), 200) / 255

        let t = CIFilter.colorThreshold()
        t.inputImage = gray
        t.threshold = Float(threshold)
        return t.outputImage ?? gray
    }

    static func render(_ image: CIImage) -> CGImage? {
        context.createCGImage(image, from: image.extent)
    }

    static func apply(_ cg: CGImage, _ mode: FilterMode) -> CGImage {
        if mode == .normal { return cg }
        return render(apply(CIImage(cgImage: cg), mode)) ?? cg
    }

    /// Upright frame → optional downscale → optional mirror → optional ROI crop (ROI is normalized, top-left origin).
    static func prepare(_ input: CIImage, maxSide: CGFloat, mirrored: Bool, roi: CGRect?) -> CGImage? {
        var img = input.transformed(by: CGAffineTransform(translationX: -input.extent.minX, y: -input.extent.minY))
        let ext = img.extent
        let scale = min(1, maxSide / max(ext.width, ext.height))
        if scale < 1 {
            img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        if mirrored {
            img = img.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -img.extent.width, y: 0))
        }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        if let roi {
            let w = img.extent.width, h = img.extent.height
            // Core Image has a bottom-left origin.
            let r = CGRect(x: roi.minX * w, y: (1 - roi.maxY) * h, width: roi.width * w, height: roi.height * h)
                .integral.intersection(img.extent)
            guard r.width >= 16, r.height >= 16 else { return nil }
            img = img.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        return render(img)
    }
}
