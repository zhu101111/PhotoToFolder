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

    static let canvas = adaptive(0xF1F5F6, 0x0C1216)
    static let surface = adaptive(0xFFFFFF, 0x182126)
    static let surfaceElevated = adaptive(0xFFFFFF, 0x223036)
    static let secondary = adaptive(0xEAF0F2, 0x253238)
    static let ink = adaptive(0x102C33, 0xF2F8F8)
    static let muted = adaptive(0x536872, 0xA6BAC1)
    static let border = adaptiveAlpha(0x123B47, 0.09, 0xFFFFFF, 0.12)
    static let inputBorder = adaptiveAlpha(0x10343D, 0.22, 0xFFFFFF, 0.26)
    static let line = border
    static let topHighlight = adaptiveAlpha(0xFFFFFF, 0.85, 0xFFFFFF, 0.07)
    static let shadow = adaptiveAlpha(0x123843, 0.07, 0x000000, 0.28)

    static let teal = adaptive(0x006F64, 0x56E0C3)
    static let blue = adaptive(0x205DC0, 0x80BFFF)
    static let violet = adaptive(0x6449C6, 0xB9A5FF)
    static let orange = adaptive(0xAA4712, 0xFFB17B)
    static let destructive = adaptive(0xBE233D, 0xFF8999)
    static let destructiveFill = adaptive(0xBE233D, 0xBD2645)
    static let success = adaptive(0x15803D, 0x34D399)
    static let action = adaptive(0x006F64, 0x057568)
    static let highlight = Color(rgb: 0xA4F3D9)
    static let night = Color(rgb: 0x10343D)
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

/// The artwork stays at the trailing edge so the text always sits on dark ink.
struct MediaCover: View {
    let kind: MediaMotion

    private var horizon: Color {
        switch kind {
        case .library, .player, .photos, .split: return Color(rgb: 0x3869AE)
        case .download, .converter, .scramble, .duplicates, .diagnostics: return Color(rgb: 0x6957A5)
        case .recent, .dates, .live, .gif: return Color(rgb: 0xAD5740)
        default: return Color(rgb: 0x008F85)
        }
    }

    var body: some View {
        LinearGradient(stops: [
            .init(color: MediaTheme.night, location: 0),
            .init(color: Color(rgb: 0x173B49), location: 0.46),
            .init(color: horizon, location: 1)
        ], startPoint: .leading, endPoint: .trailing)
        .overlay(alignment: .trailing) {
            // Fine contour lines, drawn once. Only the task illustration moves.
            ZStack {
                ForEach(0..<6, id: \.self) { i in
                    Ellipse()
                        .stroke(.white.opacity(0.16), lineWidth: 0.8)
                        .frame(width: 126 + CGFloat(i) * 22, height: 184 + CGFloat(i) * 16)
                        .rotationEffect(.degrees(35))
                        .offset(x: CGFloat(i) * 3)
                }
                Image(systemName: "sparkle").font(.system(size: 11)).offset(x: -61, y: -35)
                Image(systemName: "sparkle").font(.system(size: 8)).offset(x: 57, y: 28)
            }
            .foregroundStyle(.white.opacity(0.8))
            .frame(width: 140)
        }
        .overlay {
            LinearGradient(colors: [MediaTheme.night.opacity(0.22), .clear],
                           startPoint: .leading, endPoint: .trailing)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct MediaBanner: View {
    let kind: MediaMotion
    let title: String
    let detail: String
    let action: String
    var running = false
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        let narrow = type >= .xxLarge || height == .compact
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.title2.bold())
                    .minimumScaleFactor(0.88)
                    .lineLimit(type.isAccessibilitySize ? nil : 2)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 7) {
                    Text(action)
                    Image(systemName: "arrow.right").font(.caption.bold())
                }
                .font(.subheadline.bold())
                .foregroundStyle(MediaTheme.night)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Color.white, in: Capsule())
                .padding(.top, 8)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !type.isAccessibilitySize {
                MotionIcon(kind: kind, size: narrow ? 68 : 102, running: running)
                    .shadow(color: .black.opacity(0.19), radius: 8, y: 6)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, narrow ? 14 : 18)
        .background(MediaCover(kind: kind))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.15), lineWidth: 1))
        .shadow(color: MediaTheme.shadow, radius: 9, y: 4)
        .compositingGroup()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A shared softly lit surface for feature cards, shortcuts and tool headings.
struct MediaIllustrationSurface: ViewModifier {
    let kind: MediaMotion
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: MediaRadius.xl, style: .continuous)
        content
            .background {
                RadialGradient(colors: [kind.color.opacity(scheme == .dark ? 0.19 : 0.11), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 120)
                    .background(MediaTheme.surface)
                    .clipShape(shape)
            }
            .overlay(shape.strokeBorder(MediaTheme.border, lineWidth: 0.75).allowsHitTesting(false))
            .shadow(color: MediaTheme.shadow, radius: 5, y: 2)
    }
}

struct ToolIntroduction: View {
    let kind: MediaMotion
    let title: String
    let detail: String
    var running = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(spacing: 14) {
            if !type.isAccessibilitySize {
                MotionIcon(kind: kind, size: 56, running: running)
            }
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
        .modifier(MediaIllustrationSurface(kind: kind))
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
    @Environment(\.dynamicTypeSize) private var type

    static func progress(_ fraction: Double) -> Double {
        fraction.isFinite ? min(max(fraction, 0), 1) : 0
    }

    var body: some View {
        let value = Self.progress(fraction)
        let percent = Int(value * 100)
        HStack(spacing: 14) {
            if !type.isAccessibilitySize {
                MotionIcon(kind: kind, size: 64, running: value < 1)
            }
            VStack(alignment: .leading, spacing: 8) {
                let layout = type >= .xxLarge
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
                layout {
                    Text("\(percent)%")
                        .font(.system(.title, design: .rounded).bold())
                        .foregroundStyle(MediaTheme.ink)
                    Text("已处理 \(completed) / \(total) 项")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(MediaTheme.muted)
                        .frame(maxWidth: .infinity, alignment: type >= .xxLarge ? .leading : .trailing)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        MediaTheme.secondary
                        Rectangle().fill(kind.color.gradient)
                            .frame(width: proxy.size.width * CGFloat(value))
                            .animation(reduced ? nil : .easeOut(duration: 0.22), value: value)
                    }
                    .mask {
                        HStack(spacing: 2) {
                            ForEach(0..<20) { _ in RoundedRectangle(cornerRadius: 2) }
                        }
                    }
                }
                .frame(height: 9)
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
