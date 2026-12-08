import SwiftUI

@main
struct ARTranslatorApp: App {
    @StateObject private var prefs = AppPrefs.shared

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(prefs)
                .environment(\.layoutDirection, Lang.isRTL(prefs.uiLang) ? .rightToLeft : .leftToRight)
                .preferredColorScheme(.dark)
        }
    }
}
