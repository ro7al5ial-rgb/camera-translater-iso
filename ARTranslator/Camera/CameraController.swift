import AVFoundation
import SwiftUI

/// Replaces CameraX: back camera at 1280x720, YUV frames kept upright for the current
/// interface orientation (portrait or landscape), latest-frame-only delivery, tap-to-focus.
final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let videoQueue = DispatchQueue(label: "camera.frames", qos: .userInitiated)
    private var device: AVCaptureDevice?
    private var videoOutput: AVCaptureVideoDataOutput?
    private var configured = false
    /// Interface orientation the frames should be upright for (touched on the session queue only).
    private var orientation: UIInterfaceOrientation = .portrait
    private var subjectObserver: NSObjectProtocol?

    /// The on-screen preview, so taps can be converted to device coordinates.
    weak var previewView: PreviewUIView?

    /// Called on the camera queue for every frame.
    var onFrame: (@Sendable (CVPixelBuffer) -> Void)?

    var hasTorch: Bool { device?.hasTorch ?? false }

    func start(completion: @escaping @Sendable (Bool) -> Void) {
        sessionQueue.async {
            if !self.configured { self.configured = self.configure() }
            if self.configured && !self.session.isRunning { self.session.startRunning() }
            completion(self.configured)
            DispatchQueue.main.async { self.previewView?.applyOrientation() }
        }
    }

    func stop() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func configure() -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard let dev = Self.bestBackCamera(),
              let input = try? AVCaptureDeviceInput(device: dev),
              session.canAddInput(input) else { return false }
        session.addInput(input)
        device = dev

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.alwaysDiscardsLateVideoFrames = true // == STRATEGY_KEEP_ONLY_LATEST
        output.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        videoOutput = output
        if let conn = output.connection(with: .video) { Self.rotate(conn, to: orientation) }

        do {
            try dev.lockForConfiguration()
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            // Smooth AF is meant for video recording; it makes refocusing slow and hesitant.
            if dev.isSmoothAutoFocusSupported { dev.isSmoothAutoFocusEnabled = false }
            // Multi-camera devices start at the ultra-wide lens (zoom 1). Zoom to the wide lens so
            // the framing matches a normal camera; iOS still switches to ultra-wide (macro) up close.
            if dev.deviceType == .builtInTripleCamera || dev.deviceType == .builtInDualWideCamera,
               let wide = dev.virtualDeviceSwitchOverVideoZoomFactors.first {
                dev.videoZoomFactor = min(max(CGFloat(truncating: wide), dev.minAvailableVideoZoomFactor),
                                          dev.maxAvailableVideoZoomFactor)
            }
            dev.unlockForConfiguration()
        } catch {}

        // After a tap-to-focus, keep tracking that point once the scene moves (see subjectAreaChanged).
        subjectObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.subjectAreaDidChangeNotification, object: dev, queue: nil
        ) { [weak self] _ in
            self?.sessionQueue.async { self?.subjectAreaChanged() }
        }
        return true
    }

    /// Prefers a multi-lens camera so close text (< ~20 cm) can be focused via automatic macro switching
    /// (the plain wide lens on iPhone 13 Pro and later cannot focus that close).
    private static func bestBackCamera() -> AVCaptureDevice? {
        for type: AVCaptureDevice.DeviceType in [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera] {
            if let d = AVCaptureDevice.default(type, for: .video, position: .back) { return d }
        }
        return nil
    }

    // MARK: Orientation

    /// Rotation that makes the back-camera image upright for an interface orientation.
    static func rotationAngle(for o: UIInterfaceOrientation) -> CGFloat {
        switch o {
        case .landscapeRight: return 0
        case .landscapeLeft: return 180
        case .portraitUpsideDown: return 270
        default: return 90
        }
    }

    static func rotate(_ conn: AVCaptureConnection, to o: UIInterfaceOrientation) {
        if #available(iOS 17.0, *) {
            let angle = rotationAngle(for: o)
            if conn.isVideoRotationAngleSupported(angle) { conn.videoRotationAngle = angle }
        } else if conn.isVideoOrientationSupported,
                  let vo = AVCaptureVideoOrientation(rawValue: o.rawValue) {
            // UIInterfaceOrientation and AVCaptureVideoOrientation share raw values.
            conn.videoOrientation = vo
        }
    }

    /// Re-orients the analysed frames; the pipeline picks up the new frame size by itself.
    func setInterfaceOrientation(_ o: UIInterfaceOrientation) {
        guard o != .unknown else { return }
        sessionQueue.async {
            guard o != self.orientation else { return }
            self.orientation = o
            if let conn = self.videoOutput?.connection(with: .video) { Self.rotate(conn, to: o) }
        }
    }

    // MARK: Focus

    /// Focus and expose at a point given in the preview view's own coordinates.
    func focus(atPreviewPoint p: CGPoint) {
        guard let pv = previewView else { return }
        let devicePoint = pv.previewLayer.captureDevicePointConverted(fromLayerPoint: p)
        sessionQueue.async { self.focus(atDevicePoint: devicePoint) }
    }

    private func focus(atDevicePoint p: CGPoint) {
        guard let dev = device else { return }
        do {
            try dev.lockForConfiguration()
            if dev.isFocusPointOfInterestSupported {
                dev.focusPointOfInterest = p
                if dev.isFocusModeSupported(.autoFocus) {
                    dev.focusMode = .autoFocus
                } else if dev.isFocusModeSupported(.continuousAutoFocus) {
                    dev.focusMode = .continuousAutoFocus
                }
            }
            if dev.isExposurePointOfInterestSupported {
                dev.exposurePointOfInterest = p
                if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            }
            dev.isSubjectAreaChangeMonitoringEnabled = true
            dev.unlockForConfiguration()
            lastTapFocus = CACurrentMediaTime()
        } catch {}
    }

    private var lastTapFocus: CFTimeInterval = 0

    /// Handheld, this fires on the slightest shake. Don't jump back to the centre: keep the tapped
    /// point but let focus follow it continuously, after the one-shot autofocus has had time to finish.
    private func subjectAreaChanged() {
        guard let dev = device, CACurrentMediaTime() - lastTapFocus > 1.5 else { return }
        do {
            try dev.lockForConfiguration()
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            dev.isSubjectAreaChangeMonitoringEnabled = false
            dev.unlockForConfiguration()
        } catch {}
    }

    @discardableResult
    func setTorch(_ on: Bool) -> Bool {
        guard let dev = device, dev.hasTorch else { return false }
        do {
            try dev.lockForConfiguration()
            dev.torchMode = on ? .on : .off
            dev.unlockForConfiguration()
            return true
        } catch {
            return false
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(pb)
    }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    weak var camera: CameraController?

    override func layoutSubviews() {
        super.layoutSubviews()
        applyOrientation()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyOrientation()
    }

    /// Keeps the preview and the analysed frames upright for the current interface orientation.
    func applyOrientation() {
        guard let o = window?.windowScene?.interfaceOrientation, o != .unknown else { return }
        if let conn = previewLayer.connection { CameraController.rotate(conn, to: o) }
        camera?.setInterfaceOrientation(o)
    }
}

struct CameraPreview: UIViewRepresentable {
    let camera: CameraController
    let mirrored: Bool

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.backgroundColor = .black
        v.camera = camera
        v.previewLayer.session = camera.session
        v.previewLayer.videoGravity = .resizeAspectFill
        camera.previewView = v
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.transform = mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity
    }
}
