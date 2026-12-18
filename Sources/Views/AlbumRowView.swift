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
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(.tertiarySystemFill))
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity.animation(.easeOut(duration: 0.16)))
                    } else {
                        Image(systemName: "photo.on.rectangle")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor.opacity(0.6) : Color(.separator).opacity(0.28),
                            lineWidth: isSelected ? 1.5 : 0.5
                        )
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(album.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(album.assetCount) 个项目")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Spacer(minLength: 8)

                MediaSelectionMark(selected: isSelected)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleRowButtonStyle())
        .listRowBackground(isSelected ? MediaTheme.teal.opacity(0.12) : MediaTheme.surface)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: album.coverAssetId) {
            thumbnail = nil
            guard let assetId = album.coverAssetId else { return }
            let image = await loadThumbnail(assetId, CGSize(width: 120, height: 120))
            if !Task.isCancelled { thumbnail = image }
        }
    }
}
