import SwiftUI
import UIKit

struct AlbumRowView: View {
    let album: AlbumItem
    let isSelected: Bool
    let loadThumbnail: (String, CGSize) async -> UIImage?
    let onToggle: () -> Void
    var onPreview: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var type
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                AppHaptics.selection()
                onToggle()
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                            .fill(MediaTheme.secondary)
                        if let thumbnail {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                                .transition(.opacity.animation(.easeOut(duration: 0.16)))
                        } else {
                            Image(systemName: "photo.on.rectangle")
                                .font(.body)
                                .foregroundStyle(MediaTheme.muted)
                        }
                    }
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MediaRadius.md, style: .continuous)
                            .strokeBorder(
                                isSelected ? MediaTheme.teal.opacity(0.70) : MediaTheme.border,
                                lineWidth: isSelected ? 1.5 : 0.75
                            )
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(album.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(MediaTheme.ink)
                            .lineLimit(type.isAccessibilitySize ? nil : 2)
                            .truncationMode(.middle)
                        Text("\(album.assetCount) 个项目")
                            .font(.footnote)
                            .foregroundStyle(MediaTheme.muted)
                            .monospacedDigit()
                    }

                    Spacer(minLength: 4)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if let onPreview {
                Button {
                    AppHaptics.lightTap()
                    onPreview()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "eye")
                        if type < .xxLarge { Text("预览") }
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .foregroundStyle(MediaTheme.teal)
                    .background(MediaTheme.teal.opacity(0.10), in: Capsule())
                    .overlay(Capsule().strokeBorder(MediaTheme.teal.opacity(0.22), lineWidth: 0.65))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtlePressButtonStyle())
                .layoutPriority(1)
                .accessibilityLabel("预览 \(album.title)")
            }

            Button {
                AppHaptics.selection()
                onToggle()
            } label: {
                MediaSelectionMark(selected: isSelected)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isSelected ? "取消勾选 \(album.title)" : "勾选 \(album.title)")
        }
        .listRowBackground(isSelected ? MediaTheme.teal.opacity(0.10) : MediaTheme.surface)
        .task(id: album.coverAssetId) {
            thumbnail = nil
            guard let assetId = album.coverAssetId else { return }
            let image = await loadThumbnail(assetId, CGSize(width: 120, height: 120))
            if !Task.isCancelled { thumbnail = image }
        }
    }
}
