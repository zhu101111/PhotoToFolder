import Photos
import PhotosUI
import SwiftUI

struct AssetPicker: UIViewControllerRepresentable {
    let mediaFilter: MediaFilterMode
    let onPickAssetIds: ([String]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPickAssetIds: onPickAssetIds)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        // Passing PHPhotoLibrary.shared() is required on iOS to receive non-nil assetIdentifier values.
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = 0
        config.preferredAssetRepresentationMode = .current
        switch mediaFilter {
        case .all:
            config.filter = .any(of: [.images, .videos])
        case .photosOnly:
            config.filter = .images
        case .videosOnly:
            config.filter = .videos
        }

        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onPickAssetIds: ([String]) -> Void

        init(onPickAssetIds: @escaping ([String]) -> Void) {
            self.onPickAssetIds = onPickAssetIds
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            let ids = results.compactMap(\.assetIdentifier)
            guard !ids.isEmpty else { return }
            onPickAssetIds(ids)
        }
    }
}

enum StudioAssetPickerFilter {
    case videosOnly
    case livePhotosOnly
    case livePhotosAndVideos
}

struct StudioAssetPicker: UIViewControllerRepresentable {
    let filter: StudioAssetPickerFilter
    let selectionLimit: Int
    let onPickAssetIds: ([String]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPickAssetIds: onPickAssetIds)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = selectionLimit
        config.preferredAssetRepresentationMode = .current
        switch filter {
        case .videosOnly:
            config.filter = .videos
        case .livePhotosOnly:
            config.filter = .livePhotos
        case .livePhotosAndVideos:
            config.filter = .any(of: [.livePhotos, .videos])
        }

        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onPickAssetIds: ([String]) -> Void

        init(onPickAssetIds: @escaping ([String]) -> Void) {
            self.onPickAssetIds = onPickAssetIds
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            let ids = results.compactMap(\.assetIdentifier)
            guard !ids.isEmpty else { return }
            onPickAssetIds(ids)
        }
    }
}
