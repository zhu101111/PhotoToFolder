import SwiftUI

/// A request with a site Referer is needed for protected image CDNs. Keep the original bytes for saving.
struct MediaPreviewImage<Content: View>: View {
    let url: URL
    let referer: String?
    let maxPixels: Int
    var fallback: URL? = nil
    @ViewBuilder let content: (AsyncImagePhase) -> Content
    @State private var phase: AsyncImagePhase = .empty

    var body: some View {
        if let referer {
            content(phase)
                .task(id: url) {
                    phase = .empty
                    var candidates = [url]
                    if let fallback, fallback != url { candidates.append(fallback) }
                    for candidate in candidates {
                        guard !Task.isCancelled else { return }
                        if let image = await Self.load(candidate, referer: referer, size: maxPixels) {
                            guard !Task.isCancelled else { return }
                            phase = .success(Image(uiImage: image))
                            return
                        }
                    }
                    if !Task.isCancelled { phase = .failure(URLError(.cannotDecodeContentData)) }
                }
        } else {
            AsyncImage(url: url, content: content)
        }
    }

    nonisolated private static func load(_ url: URL, referer: String, size: Int) async -> UIImage? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(referer, forHTTPHeaderField: "Referer")
        do {
            let (file, response) = try await URLSession.shared.download(for: request)
            defer { try? FileManager.default.removeItem(at: file) }
            guard !Task.isCancelled, (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return StudioItem.image(file, size: size)
        } catch { return nil }
    }
}
