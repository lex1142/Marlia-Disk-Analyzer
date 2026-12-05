import AppKit
import SwiftUI

/// Делегат приложения: возвращает главное окно по клику на иконку в Dock.
///
/// Подключается в `App` через `@NSApplicationDelegateAdaptor(MarliaDiskAnalyzerAppDelegate.self)`.
@MainActor
public final class MarliaDiskAnalyzerAppDelegate: NSObject, NSApplicationDelegate {
    static let mainWindowID = "main"
    /// Регистрируется главным окном при первом появлении (`openWindow` из окружения SwiftUI).
    static var reopenMainWindow: (() -> Void)?

    public override init() {
        super.init()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag, let reopen = Self.reopenMainWindow else { return true }
        reopen()
        return false
    }

    /// Окно, закрытое крестиком, не завершает приложение: сканирование и результаты сохраняются.
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
