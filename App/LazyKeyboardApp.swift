import SwiftUI

@main
struct LazyKeyboardApp: App {
    @StateObject private var dictation = DictationService.shared
    @StateObject private var life = LifeLog.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(dictation)
                .onOpenURL { url in
                    // lazykeyboard://dictate — sent by the keyboard's mic key.
                    guard url.scheme == "lazykeyboard", url.host == "dictate" else { return }
                    dictation.startedFromKeyboard = true
                    Task { await dictation.startRecording() }
                    Task { await ReturnToHost.run(dictation) }
                }
        }
    }
}
