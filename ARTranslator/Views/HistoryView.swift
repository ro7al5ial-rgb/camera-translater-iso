import SwiftUI

struct HistoryView: View {
    @ObservedObject var vm: MainViewModel
    @EnvironmentObject private var prefs: AppPrefs
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(vm.history) { item in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.translation)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(.textPrimary)
                            Text(item.source)
                                .font(.system(size: 13))
                                .foregroundColor(.textMuted)
                            Text(item.time)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.textMuted)
                        }
                        Spacer()
                        if prefs.ttsEnabled {
                            Button {
                                vm.speak(item.translation, lang: item.lang)
                            } label: {
                                Image(systemName: "speaker.wave.2.fill").foregroundColor(.accent)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        vm.copy(translation: item.translation, source: item.source)
                        dismiss()
                    }
                }
            }
            .navigationTitle(tr("history_title", vm.history.count))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("btn_close")) { dismiss() }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button(tr("btn_clear")) { vm.clearHistory() }
                        .disabled(vm.history.isEmpty)
                }
            }
        }
    }
}
