import MarliaDiskAnalyzerUI
import SwiftUI

@main
struct MarliaDiskAnalyzerApp: App {
    @NSApplicationDelegateAdaptor(MarliaDiskAnalyzerAppDelegate.self) private var appDelegate

    var body: some Scene {
        MarliaDiskAnalyzerScenes()
    }
}
