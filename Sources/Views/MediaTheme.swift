import SwiftUI
import UIKit

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255, opacity: 1)
    }
}

enum MediaTheme {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let canvas = adaptive(0xF2F7F6, 0x0C191D)
    static let surface = adaptive(0xFFFFFF, 0x17292D)
    static let ink = adaptive(0x102E32, 0xF0FBF8)
    static let muted = adaptive(0x50686B, 0xABC0C2)
    static let teal = adaptive(0x006E62, 0x63E4C8)
    static let blue = adaptive(0x185BAC, 0x83CFFF)
    static let violet = adaptive(0x674CB4, 0xC1B1FF)
    static let orange = adaptive(0xAB4819, 0xFFAD7B)
    static let action = Color(rgb: 0x007267)
    static let line = ink.opacity(0.10)
    static let mint = Color(rgb: 0x66E5CD)
}

/// One large, tappable destination at the start of a task.
struct MediaBanner: View {
    let kind: MediaMotion
    let title: String
    let detail: String
    let action: String
    var running = false
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var height
    @ScaledMetric(relativeTo: .body) private var artSize: CGFloat = 110

    var body: some View {
        let narrow = type >= .xxLarge || height == .compact
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title3.bold()).foregroundStyle(MediaTheme.ink)
                    .lineLimit(type.isAccessibilitySize ? nil : 2).truncationMode(.middle)
                Text(detail).font(.subheadline).foregroundStyle(MediaTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(action).font(.subheadline.bold())
                    Image(systemName: "arrow.right").font(.caption.bold())
                }
                .padding(.horizontal, 15).padding(.vertical, 9)
                .foregroundStyle(.white)
                .background(MediaTheme.action, in: Capsule())
                .padding(.top, 7)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !type.isAccessibilitySize {
                MotionIcon(kind: kind, size: narrow ? 70 : min(122, artSize), running: running)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, narrow ? 12 : 17)
        .background {
            ZStack(alignment: .trailing) {
                LinearGradient(colors: [kind.color.opacity(0.075), kind.color.opacity(0.20)],
                               startPoint: .leading, endPoint: .trailing)
                if !type.isAccessibilitySize {
                    ZStack {
                        Circle().stroke(.white.opacity(0.32), lineWidth: 1)
                        Circle().fill(.white.opacity(0.22)).padding(14)
                    }
                    .frame(width: narrow ? 105 : 162, height: narrow ? 105 : 162)
                    .offset(x: 7, y: 8)
                }
            }
            .background(MediaTheme.surface)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct ToolIntroduction: View {
    let kind: MediaMotion
    let title: String
    let detail: String
    var running = false

    var body: some View {
        HStack(spacing: 12) {
            MotionIcon(kind: kind, size: 62, running: running)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(MediaTheme.ink)
                Text(detail).font(.subheadline).foregroundStyle(MediaTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(kind.color.opacity(0.085), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        .mediaFeatureRow()
    }
}

struct TransferMeter: View {
    let kind: MediaMotion
    let fraction: Double
    let completed: Int
    let total: Int
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let value = min(max(fraction, 0), 1)
        HStack(spacing: 16) {
            MotionIcon(kind: kind, size: 72, running: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("\(Int(value * 100))%")
                    .font(.system(.title, design: .rounded).bold()).foregroundStyle(MediaTheme.ink)
                Text("已处理 \(completed) / \(total) 项").font(.subheadline).foregroundStyle(MediaTheme.muted)
                ProgressView(value: value).tint(kind.color)
                    .animation(reduced ? nil : .easeOut(duration: 0.22), value: value)
            }.monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    func mediaFeatureRow() -> some View {
        listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }

    func mediaSurface() -> some View {
        background(MediaTheme.surface, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous)
                .strokeBorder(MediaTheme.line, lineWidth: 0.6).allowsHitTesting(false))
    }

    func actionBarSurface() -> some View {
        background(MediaTheme.surface.ignoresSafeArea(edges: .bottom))
    }
}

struct TransferStat: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(MediaTheme.muted)
            Text(value).font(.system(.title3, design: .rounded).bold()).monospacedDigit()
                .foregroundStyle(color).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(15).mediaSurface()
        .accessibilityElement(children: .combine)
    }
}
