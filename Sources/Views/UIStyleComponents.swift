import SwiftUI
import UIKit

// MARK: - Calibrated Subtle Haptics (iOS 16+ Native UIKit)

enum AppHaptics {
    @MainActor
    static func selection() {
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
    }

    @MainActor
    static func lightTap() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred(intensity: 0.72)
    }

    @MainActor
    static func mediumAction() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred(intensity: 0.76)
    }

    @MainActor
    static func success() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
    }
}

// MARK: - Subtle Tactile Button Styles

/// Refined press feedback for cards, pills, and compact action buttons:
/// noticeable under the thumb without feeling bouncy or distracting.
struct SubtlePressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var pressedScale: CGFloat = 0.965
    var pressedOpacity: Double = 0.86

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? pressedOpacity : 1.0)
            .animation(reduceMotion ? nil : .spring(response: configuration.isPressed ? 0.18 : 0.35, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

/// Gentle press feedback for full-width list rows (albums, folder rows, history items).
struct SubtleRowButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.986 : 1.0)
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: configuration.isPressed ? 0.18 : 0.35, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

/// Tactile prominent capsule CTA style for bottom bar primary actions.
struct SubtleProminentCapsuleStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    var tint: Color = Color(red: 0.01, green: 0.42, blue: 0.44)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: isEnabled
                                ? [tint.opacity(0.92), tint]
                                : [Color(.systemGray4), Color(.systemGray4)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(isEnabled ? 0.22 : 0), lineWidth: 0.5)
            )
            .shadow(color: isEnabled ? tint.opacity(configuration.isPressed ? 0.12 : 0.24) : .clear, radius: configuration.isPressed ? 3 : 6, y: configuration.isPressed ? 1 : 3)
            .scaleEffect(!reduceMotion && configuration.isPressed && isEnabled ? 0.96 : 1.0)
            .opacity(configuration.isPressed && isEnabled ? 0.9 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: configuration.isPressed ? 0.18 : 0.35, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

// MARK: - Unified Apple-Style Squircle Icons & Pills

struct AppIconBadge: View {
    let systemName: String
    let tint: Color
    var size: CGFloat = 32
    var iconSize: CGFloat = 15

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.84), tint],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5)
                )

            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: tint.opacity(0.22), radius: 3, y: 1.5)
    }
}

struct AppPlatformBadge: View {
    let platform: SupportedWebPlatform
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(backgroundGradient)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
                )

            switch platform {
            case .x:
                Text("𝕏")
                    .font(.system(size: size * 0.54, weight: .bold))
                    .foregroundStyle(.white)
            case .douyin:
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.48, weight: .bold))
                    .foregroundStyle(.white)
            case .xiaohongshu:
                Image(systemName: "book.closed.fill")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: shadowColor.opacity(0.26), radius: 4, y: 2)
    }

    private var backgroundGradient: LinearGradient {
        switch platform {
        case .x:
            return LinearGradient(
                colors: [Color(red: 0.22, green: 0.24, blue: 0.28), Color(red: 0.08, green: 0.09, blue: 0.11)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .douyin:
            return LinearGradient(
                colors: [Color(red: 0.32, green: 0.28, blue: 0.85), Color(red: 0.14, green: 0.12, blue: 0.36)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .xiaohongshu:
            return LinearGradient(
                colors: [Color(red: 1.0, green: 0.26, blue: 0.36), Color(red: 0.88, green: 0.11, blue: 0.24)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var shadowColor: Color {
        switch platform {
        case .x: return Color.black
        case .douyin: return Color.indigo
        case .xiaohongshu: return Color.red
        }
    }
}

struct AppStatPill: View {
    let icon: String
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            Text(text)
                .font(.caption.weight(.medium).monospacedDigit())
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(0.11), in: Capsule())
    }
}

// MARK: - Full-Screen Swipeable & Zoomable Remote Image Quick Look

struct RemotePreviewItem: Identifiable, Equatable {
    let id: String
    let imageURL: URL
    let title: String
    let badgeText: String
    let isLivePhoto: Bool
    let isVideo: Bool
}

struct RemoteImageQuickLookSheet: View {
    let items: [RemotePreviewItem]
    let initialIndex: Int
    @Binding var selectedIds: Set<String>

    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int

    init(
        items: [RemotePreviewItem],
        initialIndex: Int,
        selectedIds: Binding<Set<String>>
    ) {
        self.items = items
        self.initialIndex = initialIndex
        self._selectedIds = selectedIds
        self._currentIndex = State(initialValue: min(max(0, initialIndex), max(0, items.count - 1)))
    }

    private var currentItem: RemotePreviewItem? {
        guard !items.isEmpty else { return nil }
        return items[min(max(0, currentIndex), items.count - 1)]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if !items.isEmpty {
                    TabView(selection: $currentIndex) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            RemoteZoomableImagePage(item: item)
                                .tag(idx)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
            .navigationTitle("\(currentIndex + 1) / \(max(1, items.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        AppHaptics.lightTap()
                        dismiss()
                    }
                }

                if let item = currentItem {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        let isSelected = selectedIds.contains(item.id)
                        Button {
                            AppHaptics.selection()
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.76)) {
                                if isSelected {
                                    selectedIds.remove(item.id)
                                } else {
                                    selectedIds.insert(item.id)
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                Text(isSelected ? "已选" : "选择")
                                    .font(.subheadline.weight(.medium))
                            }
                            .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let item = currentItem {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            HStack(spacing: 4) {
                                Image(systemName: item.isVideo ? "play.fill" : (item.isLivePhoto ? "livephoto" : "photo"))
                                    .font(.system(size: 10, weight: .semibold))
                                Text(item.badgeText)
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                item.isLivePhoto ? Color.orange.opacity(0.9) : Color.white.opacity(0.18),
                                in: Capsule()
                            )

                            Text(item.title)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.86))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        if items.count > 1 {
                            Text("左右滑动切换 · 双击或双指缩放预览")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        } else {
                            Text("双击或双指缩放预览")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
                }
            }
            .onChange(of: currentIndex) { _ in
                AppHaptics.selection()
            }
        }
    }
}

private struct RemoteZoomableImagePage: View {
    let item: RemotePreviewItem

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        ZStack {
            AsyncImage(url: item.imageURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { val in
                                    scale = min(5.0, max(1.0, lastScale * val))
                                }
                                .onEnded { _ in
                                    if scale < 1.05 {
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                            scale = 1.0
                                        }
                                        lastScale = 1.0
                                    } else {
                                        lastScale = scale
                                    }
                                }
                        )
                        .onTapGesture(count: 2) {
                            AppHaptics.lightTap()
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                                if scale > 1.05 {
                                    scale = 1.0
                                    lastScale = 1.0
                                } else {
                                    scale = 2.4
                                    lastScale = 2.4
                                }
                            }
                        }
                        .transition(.opacity.animation(.easeOut(duration: 0.18)))
                case .failure:
                    VStack(spacing: 10) {
                        Image(systemName: item.isVideo ? "video.slash" : "photo")
                            .font(.system(size: 36))
                            .foregroundStyle(.white.opacity(0.5))
                        Text("预览图加载失败")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                default:
                    ProgressView()
                        .tint(.white)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear {
            scale = 1.0
            lastScale = 1.0
        }
    }
}

struct MediaSectionTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.primary)
            .textCase(nil)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }
}

struct MediaShortcut: View {
    let symbol: String
    let title: String
    let detail: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.title2.weight(.medium))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title).font(.headline).foregroundStyle(.primary)
            Text(detail).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
    }
}

struct MediaBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let night = scheme == .dark
        LinearGradient(colors: night ? [Color(red: 0.035, green: 0.15, blue: 0.17),
                                        Color(red: 0.035, green: 0.055, blue: 0.075), Color.black]
                                      : [Color(red: 0.84, green: 0.95, blue: 0.93),
                                         Color(red: 0.945, green: 0.96, blue: 0.97),
                                         Color(red: 0.91, green: 0.93, blue: 0.96)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension View {
    func mediaListBackground() -> some View {
        scrollContentBackground(.hidden).background(MediaBackdrop())
    }
}
