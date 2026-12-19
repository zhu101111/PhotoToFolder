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

struct MediaActionStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        let fill = tint ?? MediaTheme.action
        let shape = RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
        return configuration.label
            .frame(minWidth: 44, minHeight: 46)
            .foregroundStyle(isEnabled ? .white : MediaTheme.muted)
            .background(isEnabled ? fill : MediaTheme.secondary, in: shape)
            .overlay(
                shape.strokeBorder(
                    isEnabled ? Color.white.opacity(0.18) : MediaTheme.border,
                    lineWidth: 0.75
                )
            )
            .shadow(
                color: isEnabled ? fill.opacity(scheme == .dark ? 0.28 : 0.18) : .clear,
                radius: configuration.isPressed ? 2 : 6,
                y: configuration.isPressed ? 1 : 2
            )
            .brightness(configuration.isPressed && isEnabled ? -0.06 : 0)
            .scaleEffect(!reduceMotion && configuration.isPressed && isEnabled ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct MediaOutlineButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    var foreground: Color = MediaTheme.ink

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
        return configuration.label
            .frame(minWidth: 44, minHeight: 40)
            .foregroundStyle(isEnabled ? foreground : MediaTheme.muted)
            .background(
                configuration.isPressed ? MediaTheme.secondary : MediaTheme.surface,
                in: shape
            )
            .overlay(
                shape.strokeBorder(MediaTheme.inputBorder, lineWidth: 0.85)
            )
            .scaleEffect(!reduceMotion && configuration.isPressed && isEnabled ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Unified Apple-Style Squircle Icons & Pills

struct AppIconBadge: View {
    let systemName: String
    let tint: Color
    var size: CGFloat = 32
    var iconSize: CGFloat = 15

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
        Image(systemName: systemName)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [tint.opacity(0.20), tint.opacity(0.08)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: shape
            )
            .overlay(shape.strokeBorder(tint.opacity(0.18), lineWidth: 0.65))
    }
}

struct AppPlatformBadge: View {
    let platform: SupportedWebPlatform
    var size: CGFloat = 34

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        ZStack {
            shape
                .fill(platform == .xiaohongshu ? Color(rgb: 0xE12D4F) : Color(rgb: 0x161B22))
                .overlay(shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
            switch platform {
            case .x:
                Text("𝕏")
                    .font(.system(size: size * 0.54, weight: .bold))
                    .foregroundStyle(.white)
            case .douyin:
                Image(systemName: "music.note")
                    .shadow(color: .cyan, radius: 0, x: -1.4, y: -0.8)
                    .shadow(color: .pink, radius: 0, x: 1.4, y: 0.8)
                    .font(.system(size: size * 0.48, weight: .bold))
                    .foregroundStyle(.white)
            case .xiaohongshu:
                Image(systemName: "book.closed.fill")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: MediaTheme.shadow, radius: 3, y: 1)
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
        .background(tint.opacity(0.10), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.18), lineWidth: 0.65))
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
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(MediaTheme.ink)
            .textCase(nil)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }
}

struct MediaShortcut: View {
    let kind: MediaMotion
    let title: String
    let detail: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                ZStack {
                    RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                        .fill(kind.color.opacity(scheme == .dark ? 0.14 : 0.09))
                        .overlay(
                            RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                                .strokeBorder(kind.color.opacity(scheme == .dark ? 0.22 : 0.14), lineWidth: 0.65)
                        )
                    MotionIcon(kind: kind, size: 38)
                }
                .frame(width: 46, height: 46)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(MediaTheme.muted.opacity(0.75))
                    .padding(.top, 4)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(MediaTheme.ink)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(MediaTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .mediaSurface(cornerRadius: MediaRadius.lg)
        .contentShape(Rectangle())
    }
}

struct MediaBackdrop: View {
    var body: some View {
        MediaTheme.canvas.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct MediaPreviewButton: View {
    let isVideo: Bool
    let action: () -> Void

    var body: some View {
        Button {
            AppHaptics.lightTap()
            action()
        } label: {
            Image(systemName: isVideo ? "play.fill" : "eye.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.black.opacity(0.64), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtlePressButtonStyle())
        .accessibilityLabel(isVideo ? "播放视频" : "预览照片")
    }
}

struct MediaSelectionMark: View {
    let selected: Bool
    var onThumbnail = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().fill(onThumbnail ? Color.black.opacity(0.28) : (selected ? .clear : MediaTheme.surface))
            Circle().fill(MediaTheme.action)
                .overlay(Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white))
                .scaleEffect(reduceMotion || selected ? 1 : 0.45)
                .opacity(selected ? 1 : 0)
        }
        .frame(width: 24, height: 24)
        .overlay(
            Circle().strokeBorder(
                onThumbnail ? Color.white.opacity(0.92) : (selected ? MediaTheme.action : MediaTheme.inputBorder),
                lineWidth: 1.4
            )
        )
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72), value: selected)
        .accessibilityHidden(true)
    }
}

extension View {
    func mediaListBackground() -> some View {
        scrollContentBackground(.hidden).background(MediaBackdrop())
            .environment(\.defaultMinListRowHeight, 48)
    }
}
