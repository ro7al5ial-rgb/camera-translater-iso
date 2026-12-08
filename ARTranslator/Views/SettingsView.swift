import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var prefs: AppPrefs
    @Environment(\.dismiss) private var dismiss

    @State private var downloaded: Set<String> = []
    @State private var busy: Set<String> = []
    @State private var message: String?
    @State private var tts = TtsManager()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(tr("sec_ui_lang"), selection: $prefs.uiLang) {
                        ForEach(Lang.all, id: \.self) { Text(Lang.label($0)).tag($0) }
                    }
                } header: {
                    Text(tr("sec_ui_lang"))
                } footer: {
                    Text(tr("sec_ui_lang_desc"))
                }

                Section {
                    ForEach(Lang.all, id: \.self) { code in languageRow(code) }
                } header: {
                    Text(tr("sec_lang_mgr"))
                } footer: {
                    Text(tr("sec_lang_mgr_desc"))
                }

                Section {
                    Picker(tr("perf_mode_title"), selection: $prefs.powerProfile) {
                        ForEach(PowerProfile.allCases) { Text(tr($0.labelKey)).tag($0) }
                    }
                    Toggle(tr("sw_smart_wake"), isOn: $prefs.smartWake)
                } header: {
                    Text(tr("sec_perf"))
                } footer: {
                    Text(tr("perf_mode_desc"))
                }

                Section {
                    Picker(tr("filter_title"), selection: $prefs.filterMode) {
                        ForEach(FilterMode.allCases) { Text(tr($0.labelKey)).tag($0) }
                    }
                } header: {
                    Text(tr("sec_filter"))
                } footer: {
                    Text(tr("filter_desc"))
                }

                Section {
                    Toggle(tr("sw_tts_enabled"), isOn: $prefs.ttsEnabled)
                    Picker(tr("dialog_pick_tts_speed"), selection: $prefs.ttsSpeed) {
                        Text(tr("speed_slow")).tag(0.75)
                        Text(tr("speed_normal")).tag(1.0)
                        Text(tr("speed_fast")).tag(1.25)
                    }
                    Button(tr("btn_test_voice")) { testVoice() }
                } header: {
                    Text(tr("sec_tts"))
                }

                Section {
                    Toggle(tr("sw_blend_mode"), isOn: $prefs.blendMode)
                } header: {
                    Text(tr("sec_display"))
                }
            }
            .navigationTitle(tr("settings_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("btn_back")) { dismiss() }
                }
            }
            .onAppear { refresh() }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            }
        }
    }

    private func languageRow(_ code: String) -> some View {
        let isDown = downloaded.contains(code)
        let isBusy = busy.contains(code)
        let ocrOk = OcrEngine.support(for: code) == .builtIn
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Lang.label(code)).font(.headline)
                Text(Lang.short(code)).font(.caption.monospaced()).foregroundColor(.textMuted)
                Spacer()
                if code != "en" {
                    if isBusy {
                        ProgressView()
                    } else {
                        Button(tr(isDown ? "btn_delete" : "btn_download")) { toggleModel(code, isDown: isDown) }
                            .buttonStyle(.bordered)
                            .tint(isDown ? Color.accentRed : Color.accent)
                    }
                }
            }
            Text(code == "en" ? tr("trans_builtin") : tr(isDown ? "trans_downloaded" : "trans_not_downloaded"))
                .font(.footnote)
                .foregroundColor(.textMuted)
            Text(tr(ocrOk ? "ocr_builtin" : "ocr_unsupported_ios"))
                .font(.footnote)
                .foregroundColor(ocrOk ? Color.textMuted : Color.accentAmber)
        }
        .padding(.vertical, 4)
    }

    private func refresh() {
        downloaded = OfflineTranslator.downloadedLanguages()
    }

    private func toggleModel(_ code: String, isDown: Bool) {
        busy.insert(code)
        Task {
            let ok = isDown ? await OfflineTranslator.deleteLanguage(code) : await OfflineTranslator.downloadLanguage(code)
            busy.remove(code)
            message = tr(ok ? "toast_updated" : "toast_check_internet")
            refresh()
        }
    }

    private func testVoice() {
        let tgt = prefs.targetLang
        let sample: String
        switch tgt {
        case "ar": sample = "مرحبًا، الصوت يعمل بنجاح"
        case "ur": sample = "خوش آمدید، آواز درست کام کر رہی ہے"
        case "hi": sample = "नमस्ते, आवाज़ सही काम कर रही है"
        case "bn": sample = "স্বাগতম, ভয়েস ঠিকঠাক কাজ করছে"
        default: sample = "Hello, voice reading works smoothly"
        }
        if !tts.speak(sample, lang: tgt, speed: prefs.ttsSpeed) {
            message = tr("toast_tts_error")
        }
    }
}
