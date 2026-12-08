import SwiftUI

struct MainView: View {
    @EnvironmentObject private var prefs: AppPrefs
    @StateObject private var vm = MainViewModel()
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSourcePicker = false
    @State private var showTargetPicker = false
    @State private var showFilterPicker = false

    var body: some View {
        ZStack {
            cameraLayer
            controlsLayer
            if vm.cameraState == .denied { permissionOverlay }
        }
        .background(Color.bgDark.ignoresSafeArea())
        .onAppear { vm.onAppear() }
        .onChange(of: scenePhase) { vm.scenePhaseChanged($0) }
        .confirmationDialog(tr("dialog_pick_source"), isPresented: $showSourcePicker, titleVisibility: .visible) {
            ForEach(Lang.all, id: \.self) { code in
                Button(Lang.label(code) + (code == prefs.sourceLang ? "  ✓" : "")) { vm.selectLanguage(code, isSource: true) }
            }
            Button(tr("cancel"), role: .cancel) {}
        }
        .confirmationDialog(tr("dialog_pick_target"), isPresented: $showTargetPicker, titleVisibility: .visible) {
            ForEach(Lang.all, id: \.self) { code in
                Button(Lang.label(code) + (code == prefs.targetLang ? "  ✓" : "")) { vm.selectLanguage(code, isSource: false) }
            }
            Button(tr("cancel"), role: .cancel) {}
        }
        .confirmationDialog(tr("dialog_pick_filter"), isPresented: $showFilterPicker, titleVisibility: .visible) {
            ForEach(FilterMode.allCases) { mode in
                Button(tr(mode.labelKey) + (mode == prefs.filterMode ? "  ✓" : "")) { vm.setFilter(mode) }
            }
            Button(tr("cancel"), role: .cancel) {}
        }
        .sheet(isPresented: $vm.showSettings, onDismiss: { vm.settingsClosed() }) {
            SettingsView()
                .environmentObject(prefs)
                .environment(\.layoutDirection, Lang.isRTL(prefs.uiLang) ? .rightToLeft : .leftToRight)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $vm.showHistory) {
            HistoryView(vm: vm)
                .environmentObject(prefs)
                .environment(\.layoutDirection, Lang.isRTL(prefs.uiLang) ? .rightToLeft : .leftToRight)
                .preferredColorScheme(.dark)
        }
    }

    // MARK: Camera + overlays (full screen)

    private var cameraLayer: some View {
        GeometryReader { geo in
            ZStack {
                CameraPreview(session: vm.camera.session, mirrored: vm.isMirrored)
                if vm.isPhotoMode, let photo = vm.displayedPhoto {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .scaleEffect(x: vm.isMirrored ? -1 : 1, y: 1)
                        .background(Color.bgDark)
                }
                if vm.screenTorch {
                    Color.white.opacity(0.9).allowsHitTesting(false)
                }
                OverlayHost(view: vm.overlayContainer)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { vm.setViewSize(geo.size) }
            .onChange(of: geo.size) { vm.setViewSize($0) }
        }
        .ignoresSafeArea()
    }

    // MARK: HUD + dock

    private var controlsLayer: some View {
        VStack(spacing: 8) {
            topHud
            quickControls
            Spacer(minLength: 0)
            if let sel = vm.selected { selectedCardBar(sel) }
            if let toast = vm.toast {
                Text(toast)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.textPrimary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .glassPill(radius: 18)
                    .transition(.opacity)
            }
            Text(tr(vm.roiMode ? "hint_roi" : "hint_default"))
                .font(.system(size: 12))
                .foregroundColor(.textMuted)
                .multilineTextAlignment(.center)
                .shadow(color: .black.opacity(0.6), radius: 2)
            bottomDock
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private var topHud: some View {
        HStack(spacing: 8) {
            Text(vm.status.text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.textPrimary)
                .lineLimit(2)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .glassPill()
            Spacer(minLength: 4)
            Text(vm.perfText)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(.accentGreen)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .glassPill()
            Button { vm.showSettings = true } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.textPrimary)
                    .frame(width: 40, height: 36)
                    .glassPill()
            }
            .buttonStyle(.plain)
        }
    }

    private var quickControls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ChipButton(title: tr("btn_from", Lang.short(prefs.sourceLang))) { showSourcePicker = true }
                ChipButton(title: "⇄") { vm.swapLanguages() }
                ChipButton(title: tr("btn_to", Lang.label(prefs.targetLang))) { showTargetPicker = true }
                ChipButton(title: tr("btn_filter", tr(prefs.filterMode.labelKey))) { showFilterPicker = true }
                ChipButton(title: tr(prefs.blendMode ? "style_blend" : "style_glass")) { vm.toggleBlend() }
                ChipButton(title: tr(vm.isMirrored ? "btn_mirror_on" : "btn_mirror")) { vm.toggleMirror() }
            }
            .padding(.horizontal, 1)
        }
    }

    private func selectedCardBar(_ sel: SelectedCard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(sel.translation)
                .font(.system(size: 19, weight: .semibold))
                .foregroundColor(.textPrimary)
                .textSelection(.enabled)
            Text(sel.source)
                .font(.system(size: 13))
                .foregroundColor(.textMuted)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                if prefs.ttsEnabled {
                    ChipButton(title: tr("btn_listen"), primary: true) { vm.speakSelected() }
                }
                ChipButton(title: tr("btn_copy")) { vm.copy(translation: sel.translation, source: sel.source) }
                Spacer()
                ChipButton(title: tr("btn_close")) { vm.closeSelected() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassPill(radius: 18)
    }

    private var bottomDock: some View {
        HStack(spacing: 6) {
            ChipButton(title: tr(vm.isPhotoMode ? "btn_back_live" : "btn_capture"), primary: true) { vm.capturePressed() }
            ChipButton(title: tr(vm.isPaused && !vm.isPhotoMode ? "btn_resume" : "btn_pause"), disabled: vm.isPhotoMode) { vm.togglePause() }
            ChipButton(title: tr(vm.roiMode ? "btn_full" : "btn_frame")) { vm.toggleScanMode() }
            ChipButton(title: tr(vm.isTorchOn ? "btn_torch_off" : "btn_torch")) { vm.toggleTorch() }
            ChipButton(title: tr("btn_history")) { vm.openHistory() }
        }
        .padding(8)
        .glassPill(radius: 18)
    }

    private var permissionOverlay: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 54))
                .foregroundColor(.accent)
            Text(tr("camera_permission_title"))
                .font(.title3.weight(.bold))
                .foregroundColor(.textPrimary)
            Text(tr("camera_permission_desc") + "\n\n" + tr("camera_denied_desc"))
                .font(.body)
                .foregroundColor(.textMuted)
                .multilineTextAlignment(.center)
            ChipButton(title: tr("open_settings"), primary: true) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.bgDark.opacity(0.96).ignoresSafeArea())
    }
}
