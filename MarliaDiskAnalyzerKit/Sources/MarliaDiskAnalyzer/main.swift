import AppKit
import MarliaDiskAnalyzerUI
import SwiftUI

/// Точка входа исполняемого таргета: `swift run MarliaDiskAnalyzer` и `scripts/build-app.sh`.
/// Без .app-бандла (при `swift run`) процесс нужно вручную сделать обычным GUI-приложением.
struct MarliaDiskAnalyzerMain: App {
    @NSApplicationDelegateAdaptor(MarliaDiskAnalyzerAppDelegate.self) private var appDelegate

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        MarliaDiskAnalyzerScenes()
    }
}

MarliaDiskAnalyzerMain.main()
