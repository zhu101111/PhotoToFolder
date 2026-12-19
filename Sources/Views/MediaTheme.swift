import SwiftUI
import UIKit

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255, opacity: 1)
    }
}

enum MediaRadius {
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
}

enum MediaTheme {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static func adaptiveAlpha(_ light: UInt32, _ lightAlpha: CGFloat, _ dark: UInt32, _ darkAlpha: CGFloat) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let rgb = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: alpha)
        })
    }

    // Calibrated Mist/Slate neutral surface layering (shadcn/ui OKLCH-inspired hierarchy)
    static let canvas = adaptive(0xF6F7F9, 0x0E1114)
    static let surface = adaptive(0xFFFFFF, 0x161B1F)
    static let surfaceElevated = adaptive(0xFFFFFF, 0x1E242A)
    static let secondary = adaptive(0xEFF2F5, 0x222930)

    // Semantic foregrounds (WCAG AA+ on both canvas and surface)
    static let ink = adaptive(0x11181C, 0xF3F6F8)
    static let muted = adaptive(0x596570, 0x96A2AE)

    // Hairline borders & interactive rings (dark mode uses translucent white hairlines)
    static let border = adaptiveAlpha(0x11181C, 0.09, 0xFFFFFF, 0.11)
    static let inputBorder = adaptiveAlpha(0x11181C, 0.14, 0xFFFFFF, 0.16)
    static let line = border
    static let topHighlight = adaptiveAlpha(0xFFFFFF, 0.85, 0xFFFFFF, 0.07)
    static let shadow = adaptiveAlpha(0x0E151B, 0.055, 0x000000, 0.34)

    // Disciplined accent & semantic colors
    static let teal = adaptive(0x0A786D, 0x34D3B6)
    static let blue = adaptive(0x1D5FD1, 0x6AB8FF)
    static let violet = adaptive(0x6449C6, 0xB9A5FF)
    static let orange = adaptive(0xC25216, 0xFFA870)
    static let destructive = adaptive(0xD42A37, 0xF0525E)
    static let success = adaptive(0x15803D, 0x34D399)
    static let action = adaptive(0x0A7469, 0x0E8A7C)
    static let ring = adaptiveAlpha(0x0A786D, 0.28, 0x34D3B6, 0.34)
    static let mint = Color(rgb: 0x5AE2C6)
}

struct MediaHairlineDivider: View {
    var body: some View {
        Rectangle()
            .fill(MediaTheme.border)
            .frame(height: 0.65)
            .accessibilityHidden(true)
    }
}

/// Subtle animated highlight sweep for active loading labels; static under Reduce Motion.
struct MediaShimmerText: View {
    let text: String
    var font: Font = .subheadline
    var baseColor: Color = MediaTheme.muted
    var highlightColor: Color = MediaTheme.ink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if reduceMotion || scenePhase != .active {
            Text(text)
                .font(font)
                .foregroundStyle(baseColor)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let cycle = context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 2.0) / 2.0
                let center = -0.35 + cycle * 1.7
                Text(text)
                    .font(font)
                    .foregroundStyle(
                        LinearGradient(
                            stops: [
                                .init(color: baseColor, location: max(0, center - 0.28)),
                                .init(color: highlightColor, location: min(1, max(0, center))),
                                .init(color: baseColor, location: min(1, center + 0.28))
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            }
        }
    }
}

/// One large, tappable destination card at the start of a task.
struct MediaBanner: View {
    let kind: MediaMotion
    let title: String
    let detail: String
    let action: String
    var running = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var height
    @ScaledMetric(relativeTo: .body) private var artSize: CGFloat = 94

    var body: some View {
        let narrow = type >= .xxLarge || height == .compact
        let iconDimension = narrow ? 64 : min(104, artSize)
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(MediaTheme.ink)
                    .lineLimit(type.isAccessibilitySize ? nil : 2)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(MediaTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(action)
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(.white)
                .background(
                    Capsule()
                        .fill(MediaTheme.action)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75)
                        )
                )
                .shadow(color: MediaTheme.action.opacity(scheme == .dark ? 0.30 : 0.18), radius: 6, y: 2)
                .padding(.top, 6)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)

            if !type.isAccessibilitySize {
                ZStack {
                    RoundedRectangle(cornerRadius: MediaRadius.lg, style: .continuous)
                        .fill(kind.color.opacity(scheme == .dark ? 0.14 : 0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: MediaRadius.lg, style: .continuous)
                                .strokeBorder(kind.color.opacity(scheme == .dark ? 0.24 : 0.14), lineWidth: 0.75)
                        )
                    MotionIcon(kind: kind, size: iconDimension, running: running)
                }
                .frame(width: iconDimension + 16, height: iconDimension + 16)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, narrow ? 14 : 18)
        .background {
            ZStack {
                MediaTheme.surface
                LinearGradient(
                    colors: [
                        kind.color.opacity(scheme == .dark ? 0.12 : 0.06),
                        Color.clear
                    ],
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: MediaRadius.xl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MediaRadius.xl, style: .continuous)
                .strokeBorder(MediaTheme.border, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MediaRadius.xl, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [MediaTheme.topHighlight, .clear],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        )
        .shadow(color: MediaTheme.shadow, radius: scheme == .dark ? 10 : 8, y: 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct ToolIntroduction: View {
    let kind: MediaMotion
    let title: String
    let detail: String
    var running = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                    .fill(kind.color.opacity(scheme == .dark ? 0.14 : 0.09))
                    .overlay(
                        RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                            .strokeBorder(kind.color.opacity(scheme == .dark ? 0.22 : 0.14), lineWidth: 0.75)
                    )
                MotionIcon(kind: kind, size: 52, running: running)
            }
            .frame(width: 62, height: 62)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(MediaTheme.ink)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(MediaTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background {
            ZStack {
                MediaTheme.surface
                LinearGradient(
                    colors: [kind.color.opacity(scheme == .dark ? 0.10 : 0.05), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: MediaRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MediaRadius.lg, style: .continuous)
                .strokeBorder(MediaTheme.border, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
        .shadow(color: MediaTheme.shadow, radius: 5, y: 1.5)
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
            ZStack {
                RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                    .fill(kind.color.opacity(0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                            .strokeBorder(kind.color.opacity(0.18), lineWidth: 0.75)
                    )
                MotionIcon(kind: kind, size: 60, running: true)
            }
            .frame(width: 72, height: 72)

            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(value * 100))%")
                        .font(.system(.title, design: .rounded).bold())
                        .foregroundStyle(MediaTheme.ink)
                    Spacer()
                    Text("\(completed) / \(total)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(MediaTheme.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(MediaTheme.secondary, in: Capsule())
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(MediaTheme.secondary)
                        Capsule()
                            .fill(kind.color)
                            .frame(width: max(6, proxy.size.width * value))
                            .animation(reduced ? nil : .easeOut(duration: 0.22), value: value)
                    }
                }
                .frame(height: 7)
                Text("已处理 \(completed) / \(total) 项")
                    .font(.caption)
                    .foregroundStyle(MediaTheme.muted)
            }
            .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MediaSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let elevated: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(elevated ? MediaTheme.surfaceElevated : MediaTheme.surface, in: shape)
            .overlay(
                shape
                    .strokeBorder(MediaTheme.border, lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
            .overlay(
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [MediaTheme.topHighlight, .clear],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 0.65
                    )
                    .allowsHitTesting(false)
            )
            .shadow(
                color: MediaTheme.shadow,
                radius: elevated ? (scheme == .dark ? 14 : 10) : (scheme == .dark ? 6 : 4),
                y: elevated ? 4 : 1.5
            )
    }
}

extension View {
    func mediaFeatureRow() -> some View {
        listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }

    func mediaSurface(cornerRadius: CGFloat = MediaRadius.lg, elevated: Bool = false) -> some View {
        modifier(MediaSurfaceModifier(cornerRadius: cornerRadius, elevated: elevated))
    }

    func actionBarSurface() -> some View {
        background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                MediaTheme.surface.opacity(0.84)
            }
            .ignoresSafeArea(edges: .bottom)
        )
    }
}

struct TransferStat: View {
    let title: String
    let value: String
    let color: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MediaRadius.lg, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(MediaTheme.muted)
            Text(value)
                .font(.system(.title3, design: .rounded).bold())
                .monospacedDigit()
                .foregroundStyle(color)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background {
            ZStack {
                MediaTheme.surface
                LinearGradient(
                    colors: [color.opacity(scheme == .dark ? 0.08 : 0.045), .clear],
                    startPoint: .bottom,
                    endPoint: .top
                )
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(MediaTheme.border, lineWidth: 0.75).allowsHitTesting(false))
        .shadow(color: MediaTheme.shadow, radius: 4, y: 1.5)
        .accessibilityElement(children: .combine)
    }
}
