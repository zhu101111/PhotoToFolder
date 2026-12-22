import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private struct ImagePNGDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.png] }
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw GilbertImage.Failure.read }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ImageScramblerView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var original: GilbertImage?
    @State private var current: GilbertImage?
    @State private var preview: CGImage?
    @State private var steps = 0
    @State private var photo: PhotosPickerItem?
    @State private var chooseFile = false
    @State private var choosePhoto = false
    @State private var dropping = false
    @State private var showPreview = false
    @State private var exportDocument: ImagePNGDocument?
    @State private var exportFile = false
    @State private var job: Task<Void, Never>?
    @State private var activity = ""
    @State private var notice: String?
    @State private var mood: DumplingMood = .failure

    private var busy: Bool { job != nil }
    private var status: String {
        if current == nil { return "等待选择图片" }
        if steps == 0 { return "载入原图" }
        return steps > 0 ? "已混淆 \(steps) 次" : "已解混淆 \(-steps) 次"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ToolIntroduction(kind: .scramble, title: "小番茄图片混淆",
                    detail: "兼容 Gilbert 曲线混淆图，处理过程在本机完成。", running: busy)
                imagePanel
                controls
                instructions
            }
            .frame(maxWidth: 640)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(MediaTheme.canvas)
        .navigationTitle("图片混淆")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if current != nil {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { choosePhoto = true } label: { Label("从相册选择", systemImage: "photo") }
                        Button { chooseFile = true } label: { Label("从文件打开", systemImage: "folder") }
                        Button("清空画布", role: .destructive) {
                            original = nil
                            current = nil
                            preview = nil
                            steps = 0
                        }
                    } label: { Text("换图") }
                    .disabled(busy)
                }
            }
        }
        .photosPicker(isPresented: $choosePhoto, selection: $photo, matching: .images,
                      preferredItemEncoding: .current)
        .onChange(of: photo) { item in
            guard let item else { return }
            photo = nil
            load {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw GilbertImage.Failure.read }
                return try GilbertImage.read(data: data)
            }
        }
        .fileImporter(isPresented: $chooseFile, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): load { try GilbertImage.read(file: url) }
            case .failure(let error): report(error.localizedDescription)
            }
        }
        .fileExporter(isPresented: $exportFile, document: exportDocument, contentType: .png,
                      defaultFilename: "小番茄_\(status)") { result in
            exportDocument = nil
            switch result {
            case .success: report("PNG 已存到文件。", success: true)
            case .failure(let error): report(error.localizedDescription)
            }
        }
        .onChange(of: exportFile) { showing in
            if !showing { exportDocument = nil }
        }
        .fullScreenCover(isPresented: $showPreview) {
            if let preview { ScramblePreview(image: preview) }
        }
        .petNotice($notice, mood: mood, title: "图片混淆")
        .onDisappear { job?.cancel() }
        #if DEBUG && targetEnvironment(simulator)
        .task {
            guard current == nil, SimulatorGallery.shows("scramble-ready") || SimulatorGallery.shows("scramble-result") else { return }
            let renderer = ImageRenderer(content: Postcard().padding(8).background(.white))
            renderer.scale = 6
            guard let sample = renderer.uiImage?.pngData() else { return }
            load { try GilbertImage.read(data: sample) }
            await job?.value
            if SimulatorGallery.shows("scramble-result") { transform(.scramble) }
        }
        #endif
    }

    private var imagePanel: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: MediaRadius.md)
                    .fill(dropping ? MediaTheme.teal.opacity(0.12) : MediaTheme.secondary)
                if let preview {
                    Button { showPreview = true } label: {
                        Image(decorative: preview, scale: 1)
                            .resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.subheadline.bold()).foregroundStyle(.white)
                                    .padding(10).background(.black.opacity(0.6), in: Circle()).padding(8)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("全屏预览")
                    .accessibilityIdentifier("scramble.preview")
                } else {
                    Button { choosePhoto = true } label: {
                        VStack(spacing: 10) {
                            MotionIcon(kind: .scramble, size: 78)
                            Text("轻点或拖入图片").font(.headline).foregroundStyle(MediaTheme.ink)
                            Text("PNG、JPEG、HEIC 等").font(.subheadline).foregroundStyle(MediaTheme.muted)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if busy {
                    ProgressView(activity).font(.subheadline)
                        .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: MediaRadius.md))
                }
            }
            .frame(height: typeSize.isAccessibilitySize ? 290 : 230)
            .clipShape(RoundedRectangle(cornerRadius: MediaRadius.md))
            .overlay {
                if dropping || current == nil {
                    RoundedRectangle(cornerRadius: MediaRadius.md)
                        .strokeBorder(dropping ? MediaTheme.teal : MediaTheme.muted.opacity(0.4),
                                      style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [UTType.image], isTargeted: $dropping) { providers in
                guard !busy, let item = providers.first else { return false }
                load {
                    let data: Data = try await withCheckedThrowingContinuation { continuation in
                        item.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                            if let data { continuation.resume(returning: data) }
                            else { continuation.resume(throwing: GilbertImage.Failure.read) }
                        }
                    }
                    return try GilbertImage.read(data: data)
                }
                return true
            }
            .disabled(busy)

            if let current {
                HStack {
                    Text(status).font(.subheadline.bold()).foregroundStyle(MediaTheme.teal)
                        .accessibilityIdentifier("scramble.status")
                    Spacer()
                    Text(verbatim: "\(current.width) × \(current.height)")
                        .font(.caption.monospacedDigit()).foregroundStyle(MediaTheme.muted)
                }
                if current.resized || current.firstFrameOnly {
                    Text([current.resized ? "已按网页限制缩小" : nil, current.firstFrameOnly ? "仅处理第一帧" : nil]
                        .compactMap { $0 }.joined(separator: "，"))
                        .font(.footnote).foregroundStyle(MediaTheme.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                buttonLayout {
                    Button { choosePhoto = true } label: {
                        Label("选照片", systemImage: "photo").frame(maxWidth: .infinity)
                    }.buttonStyle(MediaActionStyle())
                    Button { chooseFile = true } label: {
                        Label("打开文件", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 46)
                    }.buttonStyle(MediaOutlineButtonStyle())
                }
                .disabled(busy)
            }
        }
        .padding(12).mediaSurface()
    }

    private var buttonLayout: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
    }

    private var controls: some View {
        VStack(spacing: 12) {
            buttonLayout {
                Button { transform(.unscramble) } label: {
                    Label("解混淆", systemImage: "square.grid.3x3").frame(maxWidth: .infinity)
                }
                .buttonStyle(MediaActionStyle())
                .accessibilityIdentifier("scramble.decode")
                Button { transform(.scramble) } label: {
                    Label("混淆", systemImage: "shuffle").frame(maxWidth: .infinity, minHeight: 46)
                }
                .buttonStyle(MediaOutlineButtonStyle(foreground: MediaTheme.teal))
                .accessibilityIdentifier("scramble.encode")
            }
            .font(.headline)
            buttonLayout {
                Button {
                    guard let original else { return }
                    apply(title: "正在还原…", steps: 0) { original }
                } label: {
                    Label("还原原图", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(steps == 0)
                .accessibilityIdentifier("scramble.restore")
                Menu {
                    Button { save(toPhotos: false) } label: { Label("存到文件", systemImage: "folder") }
                    Button { save(toPhotos: true) } label: { Label("存入相册", systemImage: "photo.on.rectangle") }
                } label: {
                    Label("保存 PNG", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier("scramble.save")
            }
            .font(.subheadline.weight(.semibold))
            .background(MediaTheme.surface, in: RoundedRectangle(cornerRadius: MediaRadius.md))
        }
        .disabled(current == nil || busy)
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("如何还原混淆图", systemImage: "info.circle").font(.subheadline.bold()).foregroundStyle(MediaTheme.ink)
            Text("选取小番茄生成的 PNG，混淆过几次就点几次「解混淆」。「还原原图」会撤销本次载入后的所有操作。")
            Text("请保留原始尺寸。裁剪、缩放或 JPEG 压缩会影响还原。超过 800 万像素或单边 4000 像素时会自动缩小。")
            Text("混淆只能改变图片外观，不能用来保护机密内容。")
        }
        .font(.footnote).foregroundStyle(MediaTheme.muted)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
    }

    private func load(_ read: @escaping () async throws -> GilbertImage) {
        apply(title: "正在读取…", steps: 0, replaceOriginal: true, operation: read)
    }

    private func transform(_ direction: GilbertPixels.Direction) {
        guard let current else { return }
        let forward = direction == .scramble
        apply(title: forward ? "正在混淆…" : "正在解混淆…", steps: steps + (forward ? 1 : -1)) {
            try current.applying(direction)
        }
    }

    private func apply(title: String, steps newSteps: Int, replaceOriginal: Bool = false,
                       operation: @escaping () async throws -> GilbertImage) {
        guard !busy else { return }
        activity = title
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let work = Task.detached(priority: .userInitiated) {
                    let result = try await operation()
                    try Task.checkCancellation()
                    return (result, try result.cgImage())
                }
                let (result, image) = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                try Task.checkCancellation()
                if replaceOriginal { original = result }
                current = result
                preview = image
                steps = newSteps
                AppHaptics.success()
            } catch is CancellationError {
                return
            } catch { report(error.localizedDescription) }
        }
    }

    private func save(toPhotos: Bool) {
        guard let current, !busy else { return }
        activity = "正在生成 PNG…"
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let bytes = try await Task.detached(priority: .userInitiated) { try current.png() }.value
                try Task.checkCancellation()
                if toPhotos {
                    try await PHPhotoLibrary.shared().performChanges {
                        let options = PHAssetResourceCreationOptions()
                        options.originalFilename = "小番茄_\(UUID().uuidString).png"
                        options.uniformTypeIdentifier = UTType.png.identifier
                        PHAssetCreationRequest.forAsset().addResource(with: .photo, data: bytes, options: options)
                    }
                    report("已将 PNG 副本存入相册。", success: true)
                } else {
                    exportDocument = ImagePNGDocument(data: bytes)
                    exportFile = true
                }
            } catch is CancellationError {
                return
            } catch { report(error.localizedDescription) }
        }
    }

    private func report(_ message: String, success: Bool = false) {
        mood = success ? .success : .failure
        notice = message
    }
}

private struct ScramblePreview: View {
    let image: CGImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let zoom = min(6, max(1, scale * magnification))
                ScrollView([.horizontal, .vertical], showsIndicators: false) {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .frame(width: geometry.size.width * zoom, height: geometry.size.height * zoom)
                        .onTapGesture(count: 2) { scale = scale == 1 ? 2 : 1 }
                }
                .simultaneousGesture(MagnificationGesture()
                    .updating($magnification) { value, state, _ in state = value }
                    .onEnded { scale = min(6, max(1, scale * $0)) })
            }
            .background(Color.black.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar { Button("关闭") { dismiss() }.accessibilityIdentifier("scramble.close") }
        }
    }
}
