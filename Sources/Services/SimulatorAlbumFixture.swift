#if DEBUG && targetEnvironment(simulator)
import ImageIO
import Photos
import UIKit

/// Isolated, synthetic images for the disposable CI simulator. No delete operations.
enum SimulatorAlbumFixture {
    static var runScan: Bool {
        SimulatorGallery.shows("cleanup-album") && ProcessInfo.processInfo.arguments.contains("--check-photos")
    }

    static func image(closed: Bool = false, alternate: Bool = false) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: 800, height: 800), format: format).image { renderer in
            let context = renderer.cgContext
            let sky = alternate ? UIColor.systemIndigo : UIColor(red: 0.13, green: 0.56, blue: 0.63, alpha: 1)
            sky.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 800))
            UIColor.white.withAlphaComponent(0.14).setFill()
            for x in stride(from: -80, to: 820, by: 120) {
                context.fillEllipse(in: CGRect(x: x, y: 580 - x / 5, width: 340, height: 410))
            }
            UIColor(red: 1, green: 0.81, blue: 0.42, alpha: 1).setFill()
            context.fillEllipse(in: CGRect(x: 157, y: 157, width: 486, height: 486))
            let ink = UIColor(red: 0.14, green: 0.19, blue: 0.28, alpha: 1)
            ink.setFill()
            for x in [312, 456] {
                context.fillEllipse(in: CGRect(x: x, y: 355, width: 32, height: closed ? 5 : 42))
            }
            ink.setStroke()
            context.setLineWidth(15)
            context.setLineCap(.round)
            context.move(to: CGPoint(x: 348, y: 458))
            context.addQuadCurve(to: CGPoint(x: 452, y: 458), control: CGPoint(x: 400, y: 510))
            context.strokePath()
        }
    }

    static func png(_ image: UIImage, comment: String) throws -> Data {
        let data = NSMutableData()
        guard let cgImage = image.cgImage,
              let encoder = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        let metadata = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: comment]]
        CGImageDestinationAddImage(encoder, cgImage, metadata as CFDictionary)
        guard CGImageDestinationFinalize(encoder) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    static func scan() async throws -> DuplicateScanResult {
        guard runScan else {
            throw CocoaError(.fileReadNoPermission)
        }
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        let reportURL = URL.documentsDirectory.appendingPathComponent("album-check.txt")
        guard status == .authorized else {
            try? "auth_status=\(status.rawValue)\n".write(to: reportURL, atomically: true, encoding: .utf8)
            throw NSError(domain: "SimulatorAlbumFixture", code: status.rawValue,
                          userInfo: [NSLocalizedDescriptionKey: "照片权限未就绪（status=\(status.rawValue)）"])
        }
        let original = try png(image(), comment: "original")
        let second = image(alternate: true)
        let files = try [original, original, png(image(closed: true), comment: "blink"),
                         png(second, comment: "saved"), png(second, comment: "another save with a longer comment")]
        let title = "DuplicateFixture-\(UUID().uuidString)"
        try await PHPhotoLibrary.shared().performChanges {
            let album = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            var placeholders = [PHObjectPlaceholder]()
            for (index, data) in files.enumerated() {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = "IMG_120\(index + 1).PNG"
                request.addResource(with: .photo, data: data, options: options)
                if let item = request.placeholderForCreatedAsset { placeholders.append(item) }
            }
            album.addAssets(placeholders as NSArray)
        }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title == %@", title)
        guard let album = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options).firstObject
        else { throw CocoaError(.fileReadUnknown) }
        let result = await PhotoDuplicateScannerService().scanExactDuplicates(
            scope: .album(id: album.localIdentifier, title: title), mediaScope: .photosOnly, onProgress: { _ in })
        let summary = result.groups.map { group in
            group.items.map(\.fileName).sorted().joined(separator: "+") + (group.requiresReview ? " review" : " exact")
        }.sorted()
        let report = ["scanned \(result.totalAssetsScanned) selected \(result.suggestedIDs.count) unchecked \(result.uncheckedCount)"] + summary
        try report.joined(separator: "\n").write(to: reportURL,
                                                atomically: true, encoding: .utf8)
        return result
    }
}
#endif
