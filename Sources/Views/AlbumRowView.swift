import SwiftUI
import UIKit

struct AlbumRowView: View {
    let album: AlbumItem
    let isSelected: Bool
    let loadThumbnail: (String, CGSize) async -> UIImage?
    let onToggle: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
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
                .frame(width: 50, height: 50)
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
                        .lineLimit(1)
                    Text("\(album.assetCount) 个项目")
                        .font(.footnote)
                        .foregroundStyle(MediaTheme.muted)
                        .monospacedDigit()
                }

                Spacer(minLength: 8)

                MediaSelectionMark(selected: isSelected)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleRowButtonStyle())
        .listRowBackground(isSelected ? MediaTheme.teal.opacity(0.10) : MediaTheme.surface)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: album.coverAssetId) {
            thumbnail = nil
            guard let assetId = album.coverAssetId else { return }
            let image = await loadThumbnail(assetId, CGSize(width: 120, height: 120))
            if !Task.isCancelled { thumbnail = image }
        }
    }
}
