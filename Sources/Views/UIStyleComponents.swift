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
    var pressedOpacity: Double = 0.92

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? pressedOpacity : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: configuration.isPressed ? 0.12 : 0.20), value: configuration.isPressed)
    }
}

/// Gentle press feedback for full-width list rows (albums, folder rows, history items).
struct SubtleRowButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.986 : 1.0)
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: configuration.isPressed ? 0.12 : 0.20), value: configuration.isPressed)
    }
}

/// Reserve space for the action, then wrap the summary. At large sizes stack
/// both, so a long destination or a large count cannot push the button offscreen.
struct MediaActionRow<Summary: View, Actions: View>: View {
    @ViewBuilder let summary: () -> Summary
    @ViewBuilder let actions: () -> Actions
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let stacked = type >= .xxLarge
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            summary().frame(maxWidth: .infinity, alignment: .leading)
            actions().layoutPriority(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .fixedSize(horizontal: false, vertical: true)
        .actionBarSurface()
        .overlay(alignment: .top) { MediaHairlineDivider() }
    }
}

struct MediaActionStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        let fill = tint ?? MediaTheme.action
        let pressed = configuration.isPressed && isEnabled
        let shape = RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
        return configuration.label
            .frame(minWidth: 44, minHeight: 46)
            .foregroundStyle(isEnabled ? .white : MediaTheme.muted)
            .background {
                shape.fill(isEnabled ? fill : MediaTheme.secondary)
                    .overlay {
                        if isEnabled {
                            shape.fill(LinearGradient(colors: [.white.opacity(pressed ? 0 : 0.08), .clear],
                                                      startPoint: .top, endPoint: .bottom))
                        }
                    }
            }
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
            .brightness(pressed ? -0.06 : 0)
            .offset(y: !reduceMotion && pressed ? 1.5 : 0)
            .scaleEffect(!reduceMotion && pressed ? 0.965 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: pressed ? 0.12 : 0.20), value: pressed)
    }
}

struct MediaOutlineButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    var foreground: Color = MediaTheme.ink

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
        return configuration.label
            .frame(minWidth: 44, minHeight: 44)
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

    private var badgeColor: Color {
        switch platform {
        case .xiaohongshu: return Color(rgb: 0xE12D4F)
        case .pixiv: return Color(rgb: 0x0089DC)
        case .pinterest: return Color(rgb: 0xC81737)
        case .bilibili: return Color(rgb: 0xE45888)
        case .wallhaven: return Color(rgb: 0x167A70)
        case .x, .douyin: return Color(rgb: 0x161B22)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        ZStack {
            shape
                .fill(badgeColor)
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
            case .xiaohongshu, .pixiv, .pinterest, .bilibili, .wallhaven:
                Image(systemName: platform.iconSystemName)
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
    var referer: String? = nil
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
            MediaPreviewImage(url: item.imageURL, referer: item.referer, maxPixels: 3200) { phase in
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
            .foregroundStyle(MediaTheme.ink)
            .textCase(nil)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Shared by shortcuts and the toolbox. The last odd tool spans both columns.
struct MediaShortcut: View {
    let kind: MediaMotion
    let title: String
    let detail: String
    var wide = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let row = wide || type >= .xxLarge
        let layout = row
            ? AnyLayout(HStackLayout(spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        layout {
            HStack {
                MotionIcon(kind: kind, size: 46)
                if !row {
                    Spacer(minLength: 0)
                    arrow
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(MediaTheme.ink)
                Text(detail).font(.caption).foregroundStyle(MediaTheme.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if row { arrow }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(MediaIllustrationSurface(kind: kind))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var arrow: some View {
        Image(systemName: "arrow.up.right")
            .font(.system(size: 11, weight: .bold))
            .frame(width: 25, height: 25)
            .foregroundStyle(kind.color)
            .background(kind.color.opacity(0.09), in: Circle())
            .accessibilityHidden(true)
    }
}

/// The selected background follows the binding, even for programmatic changes.
/// Keep the two buttons independent inside List rows and when using VoiceOver.
struct MediaModePicker<Option: Hashable>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option
    let name: (Option) -> String
    let symbol: (Option) -> String
    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let layout = type >= .xxLarge
            ? AnyLayout(VStackLayout(spacing: 3))
            : AnyLayout(HStackLayout(spacing: 3))
        layout {
            ForEach(options, id: \.self) { option in
                let active = option == selection
                Button {
                    guard !active else { return }
                    AppHaptics.selection()
                    selection = option
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: symbol(option))
                            .symbolVariant(active ? .fill : .none)
                        Text(name(option)).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(active ? MediaTheme.teal : MediaTheme.muted)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background {
                        if active {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(MediaTheme.surfaceElevated)
                                .shadow(color: MediaTheme.shadow, radius: 3, y: 1)
                                .matchedGeometryEffect(id: "option", in: indicator)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtlePressButtonStyle())
                .accessibilityLabel(name(option))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(4)
        .background(MediaTheme.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(reduced ? nil : .spring(response: 0.29, dampingFraction: 0.88), value: selection)
        .opacity(enabled ? 1 : 0.65)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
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
    var tint = MediaTheme.action
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().fill(onThumbnail ? Color.black.opacity(0.28) : (selected ? .clear : MediaTheme.surface))
            Circle().fill(tint)
                .overlay(Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white))
                .scaleEffect(reduceMotion || selected ? 1 : 0.45)
                .opacity(selected ? 1 : 0)
        }
        .frame(width: 24, height: 24)
        .overlay(
            Circle().strokeBorder(
                onThumbnail ? Color.white.opacity(0.92) : (selected ? tint : MediaTheme.inputBorder),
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
