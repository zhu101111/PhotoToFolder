import AVFoundation
import AVKit
import SwiftUI

struct FolderVideoPlaybackSheet: View {
    let session: VideoPlayerLaunchSession
    let savedProgressProvider: (FolderVideoItem) -> VideoPlaybackPositionRecord?
    let onSaveProgress: (FolderVideoItem, Double, Double) -> Void
    let onMarkCompleted: (FolderVideoItem, Double) -> Void
    let onClearProgress: (FolderVideoItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var currentIndex: Int
    @State private var player: AVPlayer?
    @State private var playbackRate: Float = 1.0
    @State private var autoPlayNext: Bool = true
    @State private var showPlaylistSheet: Bool = false

    @State private var transcodeProgress: VideoTranscodeProgress?
    @State private var didConvertForPreview: Bool = false
    @State private var statusHint: String = "正在加载视频…"
    @State private var errorMessage: String?
    @State private var retryToken: Int = 0
    @State private var resumeBannerText: String?

    @State private var activeScopedURL: URL?
    @State private var loadedItemId: String?
    @State private var isPreparingPlayback: Bool = false
    @State private var didFinishInitialSeek: Bool = false

    private let progressTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()
    private static let availableRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0]

    init(
        session: VideoPlayerLaunchSession,
        savedProgressProvider: @escaping (FolderVideoItem) -> VideoPlaybackPositionRecord?,
        onSaveProgress: @escaping (FolderVideoItem, Double, Double) -> Void,
        onMarkCompleted: @escaping (FolderVideoItem, Double) -> Void,
        onClearProgress: @escaping (FolderVideoItem) -> Void
    ) {
        self.session = session
        self.savedProgressProvider = savedProgressProvider
        self.onSaveProgress = onSaveProgress
        self.onMarkCompleted = onMarkCompleted
        self.onClearProgress = onClearProgress
        self._currentIndex = State(initialValue: min(max(0, session.initialIndex), max(0, session.playlist.count - 1)))
    }

    private var currentItem: FolderVideoItem? {
        guard session.playlist.indices.contains(currentIndex) else { return nil }
        return session.playlist[currentIndex]
    }

    private var hasPrevious: Bool {
        currentIndex > 0
    }

    private var hasNext: Bool {
        currentIndex + 1 < session.playlist.count
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()

                if let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea(edges: .horizontal)

                    VStack(spacing: 8) {
                        if didConvertForPreview {
                            HStack(spacing: 5) {
                                Image(systemName: "wand.and.stars")
                                    .font(.caption2)
                                Text("已通过内置 FFmpeg 转换兼容播放")
                                    .font(.caption2.weight(.medium))
                            }
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.indigo.opacity(0.84), in: Capsule())
                        }

                        if let resumeBannerText {
                            HStack(spacing: 8) {
                                Text(resumeBannerText)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.white)
                                Button("从头播放") {
                                    AppHaptics.lightTap()
                                    restartFromBeginning()
                                }
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.teal)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .environment(\.colorScheme, .dark)
                        }
                    }
                    .padding(.top, 10)
                } else if let errorMessage {
                    VStack(spacing: 14) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 44))
                            .foregroundStyle(.white.opacity(0.78))
                        Text("无法播放该视频")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.74))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        HStack(spacing: 12) {
                            Button("重试") {
                                AppHaptics.lightTap()
                                retryToken += 1
                            }
                            .buttonStyle(.borderedProminent)
                            if hasNext {
                                Button("播放下一个") {
                                    AppHaptics.lightTap()
                                    currentIndex += 1
                                }
                                .buttonStyle(.bordered)
                                .tint(.white)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 14) {
                        if let tp = transcodeProgress, let fraction = tp.fraction {
                            Image(systemName: "film.stack")
                                .font(.system(size: 36))
                                .foregroundStyle(.indigo)
                            Text(tp.phase.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            ProgressView(value: fraction)
                                .progressViewStyle(.linear)
                                .tint(.indigo)
                                .frame(maxWidth: 240)
                            Text(tp.formattedSummary)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.82))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        } else {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(1.15)
                            Text(transcodeProgress?.phase.rawValue ?? statusHint)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.85))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(currentItem?.fileName ?? "视频播放器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") {
                        AppHaptics.lightTap()
                        persistCurrentPosition()
                        dismiss()
                    }
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Menu {
                        ForEach(Self.availableRates, id: \.self) { rate in
                            Button {
                                AppHaptics.selection()
                                playbackRate = rate
                                player?.defaultRate = rate
                                if let player, player.timeControlStatus != .paused {
                                    player.rate = rate
                                }
                            } label: {
                                HStack {
                                    Text(formatRate(rate))
                                    if abs(playbackRate - rate) < 0.01 {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(formatRate(playbackRate))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }

                    if session.playlist.count > 1 {
                        Button {
                            AppHaptics.lightTap()
                            showPlaylistSheet = true
                        } label: {
                            Image(systemName: "list.bullet")
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                bottomControlBar
            }
        }
        .onAppear {
            configureAudioSession()
        }
        .onDisappear {
            persistCurrentPosition()
            if isPreparingPlayback {
                VideoTranscoderService.cancelActiveTranscode()
                isPreparingPlayback = false
            }
            teardownCurrentPlayer()
            releaseActiveSecurityScope()
            if !BackgroundKeepAliveCoordinator.shared.isKeepAliveAudioActive {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                persistCurrentPosition()
            }
        }
        .onReceive(progressTimer) { _ in
            guard let player, player.timeControlStatus == .playing else { return }
            persistCurrentPosition()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            guard let endedItem = notification.object as? AVPlayerItem,
                  let currentAVItem = player?.currentItem,
                  endedItem === currentAVItem,
                  let videoItem = currentItem else {
                return
            }
            let duration = endedItem.duration.isNumeric ? CMTimeGetSeconds(endedItem.duration) : 0
            onMarkCompleted(videoItem, duration)
            if autoPlayNext && hasNext {
                currentIndex += 1
            }
        }
        .task(id: "\(currentIndex)#\(retryToken)") {
            await loadCurrentVideo()
        }
        .sheet(isPresented: $showPlaylistSheet) {
            playlistSheet
        }
    }

    private var bottomControlBar: some View {
        VStack(spacing: 8) {
            if let currentItem {
                HStack(spacing: 6) {
                    Text("\(currentIndex + 1) / \(session.playlist.count)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.82), in: Capsule())

                    if currentItem.isExtendedFormat {
                        Text(currentItem.fileExtensionBadge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.indigo.opacity(0.88), in: Capsule())
                    }

                    if let saved = savedProgressProvider(currentItem) {
                        Text(saved.shortProgressLabel)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (saved.isCompleted ? Color.green : Color.teal).opacity(0.85),
                                in: Capsule()
                            )
                    }

                    if let sub = currentItem.subfolderName {
                        Text(sub)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }

                    Spacer()

                    Text(currentItem.formattedSize)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                }
            }

            HStack(spacing: 20) {
                Button {
                    AppHaptics.lightTap()
                    if hasPrevious {
                        persistCurrentPosition()
                        currentIndex -= 1
                    }
                } label: {
                    Label("上一集", systemImage: "backward.end.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(!hasPrevious)

                Spacer()

                if session.playlist.count > 1 {
                    Button {
                        AppHaptics.selection()
                        autoPlayNext.toggle()
                    } label: {
                        Label(autoPlayNext ? "自动连播: 开" : "自动连播: 关", systemImage: autoPlayNext ? "repeat.circle.fill" : "repeat.circle")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                autoPlayNext ? Color.teal.opacity(0.28) : Color.white.opacity(0.12),
                                in: Capsule()
                            )
                    }
                }

                Spacer()

                Button {
                    AppHaptics.lightTap()
                    if hasNext {
                        persistCurrentPosition()
                        currentIndex += 1
                    }
                } label: {
                    Label("下一集", systemImage: "forward.end.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(!hasNext)
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
        .environment(\.colorScheme, .dark)
    }

    private var playlistSheet: some View {
        NavigationStack {
            List {
                ForEach(Array(session.playlist.enumerated()), id: \.element.id) { idx, item in
                    Button {
                        AppHaptics.lightTap()
                        showPlaylistSheet = false
                        if idx != currentIndex {
                            persistCurrentPosition()
                            currentIndex = idx
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: idx == currentIndex ? "speaker.wave.2.fill" : "play.circle")
                                .foregroundStyle(idx == currentIndex ? Color.blue : Color.secondary)
                                .frame(width: 22)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.fileName)
                                    .font(.subheadline.weight(idx == currentIndex ? .bold : .medium))
                                    .foregroundStyle(idx == currentIndex ? Color.blue : Color.primary)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    if let sub = item.subfolderName {
                                        Text(sub)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Text(item.formattedSize)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer()

                            if let saved = savedProgressProvider(item) {
                                Text(
                                    saved.isCompleted
                                        ? "已看完"
                                        : "\(saved.shortProgressLabel) · \(FolderVideoLibraryService.formatDuration(saved.positionSeconds))"
                                )
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(saved.isCompleted ? Color.green : Color.teal)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .trailing) {
                        if savedProgressProvider(item) != nil {
                            Button(role: .destructive) {
                                onClearProgress(item)
                            } label: {
                                Label("清除进度", systemImage: "arrow.counterclockwise")
                            }
                        }
                    }
                }
            }
            .navigationTitle("播放列表（\(session.playlist.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        showPlaylistSheet = false
                    }
                }
            }
        }
    }

    private func loadCurrentVideo() async {
        if isPreparingPlayback {
            VideoTranscoderService.cancelActiveTranscode()
            isPreparingPlayback = false
        }
        teardownCurrentPlayer()
        guard let item = currentItem else { return }

        loadedItemId = item.id
        isPreparingPlayback = true
        didFinishInitialSeek = false
        errorMessage = nil
        transcodeProgress = nil
        didConvertForPreview = false
        resumeBannerText = nil
        statusHint = item.isExtendedFormat
            ? "正在用内置 FFmpeg 转换 \(item.fileExtensionBadge) 以便播放…"
            : "正在加载视频…"

        let scopeTarget = session.isAdHocFileSelection ? item.fileURL : item.rootFolderURL
        if activeScopedURL != scopeTarget {
            releaseActiveSecurityScope()
            if scopeTarget.startAccessingSecurityScopedResource() {
                activeScopedURL = scopeTarget
            }
        }

        do {
            let playableURL = try await VideoTranscoderService.preparePlayablePreviewURL(
                for: item.fileURL,
                fileSize: item.fileSize,
                onProgress: { tp in
                    Task { @MainActor in
                        transcodeProgress = tp
                    }
                }
            )
            isPreparingPlayback = false
            guard !Task.isCancelled, loadedItemId == item.id else { return }

            didConvertForPreview = (playableURL != item.fileURL)
            transcodeProgress = nil

            let avItem = AVPlayerItem(url: playableURL)
            let newPlayer = AVPlayer(playerItem: avItem)
            newPlayer.defaultRate = playbackRate
            player = newPlayer

            if let saved = savedProgressProvider(item),
               !saved.isCompleted,
               saved.positionSeconds >= 3 {
                let targetTime = CMTime(seconds: saved.positionSeconds, preferredTimescale: 600)
                await newPlayer.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
                resumeBannerText = "已从 \(FolderVideoLibraryService.formatDuration(saved.positionSeconds)) 续播（\(saved.shortProgressLabel)）"
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 4_500_000_000)
                    if loadedItemId == item.id {
                        resumeBannerText = nil
                    }
                }
            }
            didFinishInitialSeek = true

            newPlayer.play()
            if abs(playbackRate - 1.0) > 0.01 {
                newPlayer.rate = playbackRate
            }
        } catch {
            isPreparingPlayback = false
            guard !Task.isCancelled else { return }
            transcodeProgress = nil
            errorMessage = error.localizedDescription
        }
    }

    private func releaseActiveSecurityScope() {
        if let scoped = activeScopedURL {
            scoped.stopAccessingSecurityScopedResource()
            activeScopedURL = nil
        }
    }

    private func teardownCurrentPlayer() {
        didFinishInitialSeek = false
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    private func persistCurrentPosition() {
        guard didFinishInitialSeek, let item = currentItem, let player, let avItem = player.currentItem else { return }
        let seconds = CMTimeGetSeconds(player.currentTime())
        let duration = avItem.duration.isNumeric ? CMTimeGetSeconds(avItem.duration) : 0
        if seconds.isFinite && duration.isFinite && duration > 5 {
            onSaveProgress(item, seconds, duration)
        }
    }

    private func restartFromBeginning() {
        guard let player else { return }
        resumeBannerText = nil
        Task { @MainActor in
            await player.seek(to: .zero)
            player.play()
            if abs(playbackRate - 1.0) > 0.01 {
                player.rate = playbackRate
            }
        }
    }

    private func configureAudioSession() {
        let options: AVAudioSession.CategoryOptions = BackgroundKeepAliveCoordinator.shared.isKeepAliveAudioActive
            ? [.mixWithOthers]
            : []
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: options)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func formatRate(_ rate: Float) -> String {
        if abs(rate - Float(Int(rate))) < 0.01 {
            return "\(Int(rate)).0x"
        }
        if abs(rate * 10 - Float(Int(rate * 10))) < 0.01 {
            return String(format: "%.1fx", rate)
        }
        return String(format: "%.2gx", rate)
    }
}
