import DiskCore
import DiskVisualizer
import SwiftUI

extension FileCategory {
    /// Палитра категорий: различима и в светлой, и в тёмной теме.
    var color: Color {
        switch self {
        case .applications: Color(red: 0.36, green: 0.47, blue: 0.98)
        case .documents: Color(red: 0.20, green: 0.68, blue: 0.94)
        case .images: Color(red: 0.98, green: 0.62, blue: 0.20)
        case .videos: Color(red: 0.93, green: 0.33, blue: 0.42)
        case .audio: Color(red: 0.75, green: 0.42, blue: 0.95)
        case .archives: Color(red: 0.62, green: 0.52, blue: 0.40)
        case .developer: Color(red: 0.25, green: 0.78, blue: 0.55)
        case .systemData: Color(red: 0.55, green: 0.58, blue: 0.64)
        case .other: Color(red: 0.72, green: 0.74, blue: 0.78)
        }
    }
}

extension SegmentColor {
    func color(for scheme: ColorScheme) -> Color {
        let adjustedBrightness = scheme == .dark ? brightness * 0.86 : brightness
        return Color(hue: hue, saturation: saturation, brightness: adjustedBrightness)
    }
}

extension FileNode {
    var symbolName: String {
        switch kind {
        case .directory: flags.contains(.package) ? "shippingbox" : (flags.contains(.inaccessible) ? "lock.fill" : "folder.fill")
        case .symlink: "arrow.turn.up.right"
        case .aggregate: "square.stack"
        case .other: "gearshape"
        case .file: category.symbolName
        }
    }

    var tint: Color {
        switch kind {
        case .directory: flags.contains(.inaccessible) ? .secondary : .accentColor
        default: category.color
        }
    }
}

/// Карточка с «материалом» в стиле Системных настроек.
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}

/// Текст размера моноширинными цифрами — колонки не «прыгают» при обновлении.
struct SizeText: View {
    let bytes: UInt64
    var body: some View {
        Text(ByteFormat.string(bytes)).monospacedDigit()
    }
}

/// Заглушка «нет данных».
struct EmptyStateView: View {
    let title: String
    let systemImage: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.borderedProminent)
            }
        }
    }
}
