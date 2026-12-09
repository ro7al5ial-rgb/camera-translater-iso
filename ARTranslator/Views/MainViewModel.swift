import SwiftUI
import AVFoundation
import CoreImage

struct StatusMessage: Equatable {
    var key: String
    var args: [String] = []
    var text: String { L10n.trArgs(key, args) }
}

struct SelectedCard: Equatable {
    let source: String
    let translation: String
}

enum CameraState {
    case unknown, running, denied, failed
}

@MainActor
final class MainViewModel: ObservableObject {
    let prefs = AppPrefs.shared
    let camera = CameraController()
    let pipeline = LivePipeline()
    let arOverlay = ArOverlayView(frame: .zero)
    let roiOverlay = RoiOverlayView(frame: .zero)
    let overlayContainer: OverlayContainerView

    @Published var status = StatusMessage(key: "status_initializing")
    @Published var perfText = "AR"
    @Published var toast: String?
    @Published var cameraState: CameraState = .unknown
    @Published var isPaused = false
    @Published var isPhotoMode = false
    @Published var displayedPhoto: UIImage?
    @Published var isMirrored = false
    @Published var isTorchOn = false
    @Published var screenTorch = false
    @Published var roiMode = false
    @Published var selected: SelectedCard?
    @Published var showHistory = false
    @Published var history: [HistoryItem] = []
    @Published var showSettings = false

    private var capturedImage: CGImage?
    /// Size of the frozen photo while in photo mode (live frames may rotate meanwhile).
    private var photoSize: CGSize?
    private var imageSize = CGSize(width: 720, height: 1280)
    private var viewSize = CGSize(width: 390, height: 844)
    private var configReady = false
    private var started = false
    private var modelTaskId = 0
    private var toastTask: Task<Void, Never>?
    private let tts = TtsManager()

    private var geometry: FrameGeometry { FrameGeometry(imageSize: photoSize ?? imageSize, viewSize: viewSize) }

    init() {
        overlayContainer = OverlayContainerView(roi: roiOverlay, ar: arOverlay)

        arOverlay.onCardTapped = { [weak self] source, translation in
            self?.selected = SelectedCard(source: source, translation: translation)
        }
        roiOverlay.onRoiChanged = { [weak self] in
            guard let self else { return }
            self.pushRoi()
            self.pipeline.invalidateScene()
            self.arOverlay.clearAll()
            if self.isPhotoMode { self.reprocessCapturedPhoto() }
        }

        pipeline.onShift = { [weak self] dx, dy in
            Task { @MainActor in self?.arOverlay.shiftBy(dx, dy) }
        }
        pipeline.onLiveResult = { [weak self] result in
            Task { @MainActor in self?.applyLiveResult(result) }
        }
        pipeline.onFrameSize = { [weak self] size in
            Task { @MainActor in self?.frameSizeChanged(size) }
        }
        overlayContainer.onBackgroundTap = { [weak self] p in self?.tapToFocus(at: p) }
        let pipeline = self.pipeline
        camera.onFrame = { pb in pipeline.handle(pb) }
    }

    // MARK: Lifecycle

    func onAppear() {
        guard !started else { return }
        started = true
        syncPrefs()
        Task.detached(priority: .userInitiated) { [weak self, pipeline = self.pipeline] in
            ConfigRepository.shared.ensureLoaded()
            let cfg = ConfigRepository.shared.mobileConfig
            pipeline.setCache(TranslationCache(maxEntries: cfg.maxCacheEntries, maxHistory: cfg.maxHistory,
                                               threshold: cfg.similarityThreshold))
            pipeline.update { $0.ready = true }
            await self?.configLoaded()
        }
        checkCameraPermission()
    }

    private func configLoaded() {
        configReady = true
        prepareModels()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            if started && cameraState == .running { camera.start { _ in } }
            if started && cameraState == .denied { checkCameraPermission() }
        case .background:
            camera.stop()
            isTorchOn = false
            screenTorch = false
        default:
            break
        }
    }

    func setViewSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let rotated = (size.width > size.height) != (viewSize.width > viewSize.height)
        viewSize = size
        updateGeometryInPipeline()
        if rotated { orientationChanged() }
    }

    private func frameSizeChanged(_ size: CGSize) {
        let rotated = (size.width > size.height) != (imageSize.width > imageSize.height)
        imageSize = size
        updateGeometryInPipeline()
        if rotated { orientationChanged() }
    }

    /// Portrait <-> landscape: old card positions are meaningless, start the scene over.
    private func orientationChanged() {
        selected = nil
        pipeline.invalidateScene()
        if isPhotoMode {
            reprocessCapturedPhoto()
        } else {
            arOverlay.clearAll()
        }
    }

    private func updateGeometryInPipeline() {
        let displayed = geometry.displayedSize
        pipeline.update { $0.displayedSize = displayed }
        pushRoi()
    }

    private func pushRoi() {
        let roi: CGRect? = roiMode ? geometry.viewNormToImageNorm(roiOverlay.roiNorm) : nil
        pipeline.update { $0.roi = roi }
    }

    /// Re-read preferences (after Settings, language swap, etc.).
    func syncPrefs() {
        let src = prefs.sourceLang, tgt = prefs.targetLang
        let filter = prefs.filterMode, power = prefs.powerProfile, smart = prefs.smartWake
        arOverlay.blendMode = prefs.blendMode
        pipeline.update {
            $0.src = src
            $0.tgt = tgt
            $0.filter = filter
            $0.power = power
            $0.smartWake = smart
        }
    }

    func settingsClosed() {
        syncPrefs()
        pipeline.invalidateScene()
        prepareModels()
    }

    // MARK: Camera

    func checkCameraPermission() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor [weak self] in
                    if granted { self?.startCamera() } else { self?.cameraState = .denied }
                }
            }
        default:
            cameraState = .denied
        }
    }

    private func startCamera() {
        camera.start { ok in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cameraState = ok ? .running : .failed
                if !ok { self.status = StatusMessage(key: "status_camera_error") }
            }
        }
    }

    // MARK: Focus

    private func tapToFocus(at p: CGPoint) {
        guard cameraState == .running, !isPhotoMode, let preview = camera.previewView else { return }
        // convert() accounts for the preview's mirror transform.
        camera.focus(atPreviewPoint: overlayContainer.convert(p, to: preview))
        overlayContainer.showFocusIndicator(at: p)
    }

    // MARK: Models

    func prepareModels() {
        guard configReady else { return }
        let src = prefs.sourceLang, tgt = prefs.targetLang
        modelTaskId += 1
        let taskId = modelTaskId
        Task {
            if OcrEngine.support(for: src) == .unsupported {
                status = StatusMessage(key: "status_ocr_unsupported", args: [Lang.label(src)])
                return
            }
            status = StatusMessage(key: "status_downloading_trans")
            let (_, key) = await pipeline.translator.ensureReady(src: src, tgt: tgt)
            if taskId == modelTaskId { status = StatusMessage(key: key) }
        }
    }

    // MARK: Results

    private func cardInputs(_ cards: [TranslatedCard]) -> [ArCardInput] {
        let g = geometry
        return cards.map {
            ArCardInput(id: $0.id, source: $0.source, translation: $0.translation,
                        frame: g.imageNormToView($0.normBox), angle: $0.angle, surface: $0.surface)
        }
    }

    private func applyLiveResult(_ r: PipelineResult) {
        guard !isPhotoMode, !isPaused else { return }
        if r.blockCount == 0 {
            perfText = "OCR \(r.ocrMs)ms • 0"
            return
        }
        arOverlay.updateBlocks(cardInputs(r.cards))
        perfText = "\(r.ocrMs)ms • \(r.transMs)ms"
    }

    // MARK: Controls

    func selectLanguage(_ code: String, isSource: Bool) {
        var src = prefs.sourceLang, tgt = prefs.targetLang
        if isSource {
            if code == tgt { tgt = src }
            src = code
        } else {
            if code == src { src = tgt }
            tgt = code
        }
        prefs.sourceLang = src
        prefs.targetLang = tgt
        languagesChanged()
    }

    func swapLanguages() {
        let s = prefs.sourceLang
        prefs.sourceLang = prefs.targetLang
        prefs.targetLang = s
        languagesChanged()
    }

    private func languagesChanged() {
        syncPrefs()
        arOverlay.clearAll()
        pipeline.invalidateScene()
        prepareModels()
        if isPhotoMode { reprocessCapturedPhoto() }
    }

    func setFilter(_ mode: FilterMode) {
        prefs.filterMode = mode
        syncPrefs()
        pipeline.invalidateScene()
        if isPhotoMode { reprocessCapturedPhoto() }
    }

    func toggleBlend() {
        prefs.blendMode.toggle()
        arOverlay.blendMode = prefs.blendMode
    }

    func toggleMirror() {
        isMirrored.toggle()
        let m = isMirrored
        pipeline.update { $0.mirrored = m }
        arOverlay.clearAll()
        pipeline.invalidateScene()
        if isPhotoMode { reprocessCapturedPhoto() }
    }

    func togglePause() {
        guard !isPhotoMode else { return }
        isPaused.toggle()
        let p = isPaused
        pipeline.update { $0.paused = p }
        arOverlay.setPaused(p)
        showToast(tr(p ? "toast_paused" : "toast_resumed"))
    }

    func toggleScanMode() {
        roiMode.toggle()
        roiOverlay.roiMode = roiMode
        pushRoi()
        arOverlay.clearAll()
        pipeline.invalidateScene()
        if isPhotoMode { reprocessCapturedPhoto() }
    }

    func toggleTorch() {
        isTorchOn.toggle()
        if camera.hasTorch {
            camera.setTorch(isTorchOn)
            screenTorch = false
        } else {
            screenTorch = isTorchOn
        }
    }

    // MARK: Photo mode

    func capturePressed() {
        if isPhotoMode { exitPhotoMode() } else { captureAndTranslatePhoto() }
    }

    private func captureAndTranslatePhoto() {
        guard cameraState == .running else {
            showToast(tr("toast_camera_not_ready"))
            return
        }
        pipeline.requestCapture { image in
            Task { @MainActor [weak self] in self?.didCapture(image) }
        }
    }

    private func didCapture(_ image: CGImage?) {
        guard let image else {
            showToast(tr("toast_camera_not_ready"))
            return
        }
        capturedImage = image
        photoSize = CGSize(width: image.width, height: image.height)
        updateGeometryInPipeline()
        isPhotoMode = true
        isPaused = true
        pipeline.update {
            $0.photoMode = true
            $0.paused = true
        }
        arOverlay.clearAll()
        displayedPhoto = UIImage(cgImage: image)
        showToast(tr("toast_analyzing_photo"))
        reprocessCapturedPhoto()
    }

    func reprocessCapturedPhoto() {
        guard let base = capturedImage, configReady else { return }
        var current = pipeline.settings
        current.paused = false
        let s = current
        let roi = s.roi
        let pipeline = self.pipeline
        let gen = pipeline.generation

        Task.detached(priority: .userInitiated) { [weak self] in
            let visual = ImageFilter.apply(base, s.filter)
            await self?.showPhoto(visual)

            guard let work = ImageFilter.prepare(CIImage(cgImage: base), maxSide: 1280, mirrored: s.mirrored, roi: roi) else {
                await self?.photoResult(nil, generation: gen)
                return
            }
            let r = await pipeline.recognizeAndTranslate(work, roi: roi, settings: s)
            await self?.photoResult(r, generation: gen)
        }
    }

    private func showPhoto(_ image: CGImage) {
        guard isPhotoMode else { return }
        displayedPhoto = UIImage(cgImage: image)
    }

    private func photoResult(_ r: PipelineResult?, generation: Int) {
        guard isPhotoMode, generation == pipeline.generation else { return }
        guard let r, r.blockCount > 0 else {
            arOverlay.clearAll()
            perfText = "0"
            showToast(tr("toast_no_text_photo"))
            return
        }
        arOverlay.setPaused(false)
        arOverlay.updateBlocks(cardInputs(r.cards))
        arOverlay.setPaused(true)
        perfText = "\(r.ocrMs)ms • \(r.transMs)ms"
    }

    private func exitPhotoMode() {
        isPhotoMode = false
        isPaused = false
        capturedImage = nil
        photoSize = nil
        updateGeometryInPipeline()
        displayedPhoto = nil
        selected = nil
        pipeline.update {
            $0.photoMode = false
            $0.paused = false
        }
        pipeline.invalidateScene()
        arOverlay.clearAll()
        arOverlay.setPaused(false)
    }

    // MARK: Selected card, history, speech

    func speak(_ text: String, lang: String) {
        guard prefs.ttsEnabled else {
            showToast(tr("toast_tts_disabled"))
            return
        }
        if !tts.speak(text, lang: lang, speed: prefs.ttsSpeed) {
            showToast(tr("toast_tts_error"))
        }
    }

    func speakSelected() {
        if let s = selected { speak(s.translation, lang: prefs.targetLang) }
    }

    func copy(translation: String, source: String) {
        UIPasteboard.general.string = translation
        showToast(tr("toast_copied", translation, source))
    }

    func closeSelected() {
        selected = nil
        tts.stop()
    }

    func openHistory() {
        history = pipeline.cache?.getHistory() ?? []
        showHistory = true
    }

    func clearHistory() {
        pipeline.cache?.clearHistory()
        history = []
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { toast = message }
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) { self?.toast = nil }
        }
    }
}
