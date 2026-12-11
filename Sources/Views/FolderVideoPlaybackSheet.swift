import AVFoundation
import AVKit
import SwiftUI
import UIKit

enum FolderVideoFeedPagingMath {
    static func settledPage(contentOffsetY: CGFloat, pageHeight: CGFloat, pageCount: Int) -> Int {
        guard pageCount > 0, pageHeight > 0 else { return 0 }
        let raw = Int(round(contentOffsetY / pageHeight))
        return min(max(0, raw), pageCount - 1)
    }

    static func prefetchIndices(around index: Int, pageCount: Int) -> [Int] {
        guard pageCount > 0 else { return [] }
        let candidates = [index - 1, index, index + 1, index + 2]
        var result: [Int] = []
        for idx in candidates where idx >= 0 && idx < pageCount && !result.contains(idx) {
            result.append(idx)
        }
        return result
    }
}

private final class VideoFeedPreviewFrameCache {
    static let shared = VideoFeedPreviewFrameCache()
    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 48
        return c
    }()

    private init() {}

    func cachedImage(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, for key: String) {
        cache.setObject(image, forKey: key as NSString)
    }

    static func generateFrame(for url: URL) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1080, height: 1080)
        // Nearest-keyframe at 0.0s matches the opening frame of playback for seamless thumbnail -> video handoff.
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        if let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) {
            return UIImage(cgImage: cgImage)
        }
        let fallbackTime = CMTime(seconds: 0.25, preferredTimescale: 600)
        if let cgImage = try? generator.copyCGImage(at: fallbackTime, actualTime: nil) {
            return UIImage(cgImage: cgImage)
        }
        return nil
    }
}

private final class VideoFeedPreviewCardView: UIView {
    private let imageView = UIImageView()
    private var loadTask: Task<Void, Never>?
    private(set) var boundItemId: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.backgroundColor = .black
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
    }

    func setAspectFill(_ isAspectFill: Bool) {
        imageView.contentMode = isAspectFill ? .scaleAspectFill : .scaleAspectFit
    }

    func configure(with item: FolderVideoItem?, index: Int, totalCount: Int) {
        guard let item else {
            loadTask?.cancel()
            loadTask = nil
            boundItemId = nil
            imageView.image = nil
            isHidden = true
            return
        }

        isHidden = false

        guard boundItemId != item.id else { return }
        boundItemId = item.id
        loadTask?.cancel()

        let cacheKey = "\(item.id)#\(item.fileSize)"
        if let cached = VideoFeedPreviewFrameCache.shared.cachedImage(for: cacheKey) {
            imageView.image = cached
            return
        }

        imageView.image = nil
        let targetId = item.id
        let fileURL = item.fileURL
        loadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let image = VideoFeedPreviewFrameCache.generateFrame(for: fileURL)
            if let image {
                VideoFeedPreviewFrameCache.shared.store(image, for: cacheKey)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.boundItemId == targetId else { return }
                self.imageView.image = image
            }
        }
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        if newSuperview == nil {
            loadTask?.cancel()
            loadTask = nil
        }
    }
}

private final class VerticalVideoFeedScrollView: UIScrollView {
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            let refView = superview ?? self
            let location = panGestureRecognizer.location(in: refView)
            let height = refView.bounds.height
            // Keep top bar and bottom native AVPlayerViewController scrubber completely untouched.
            let topExclusion: CGFloat = 72
            let bottomExclusion: CGFloat = 105
            if location.y <= topExclusion || location.y >= max(topExclusion + 40, height - bottomExclusion) {
                return false
            }
            let velocity = panGestureRecognizer.velocity(in: refView)
            if abs(velocity.x) > abs(velocity.y) * 1.15 {
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

private final class VerticalVideoFeedViewController: UIViewController, UIScrollViewDelegate {
    private let scrollView = VerticalVideoFeedScrollView()
    private let playerVC = AVPlayerViewController()
    private let prevCard = VideoFeedPreviewCardView()
    private let currentBackdropCard = VideoFeedPreviewCardView()
    private let nextCard = VideoFeedPreviewCardView()

    private var playlist: [FolderVideoItem] = []
    private var currentIndex: Int = 0
    private var previewAnchorIndex: Int = 0
    private var isAspectFill: Bool = false
    private var lastLayoutSize: CGSize = .zero
    private var prefetchTasks: [String: Task<Void, Never>] = [:]
    private var isAwaitingNewItemDisplay: Bool = false
    private var readyForDisplayObservation: NSKeyValueObservation?
    private var currentItemObservation: NSKeyValueObservation?
    private var fallbackRevealWorkItem: DispatchWorkItem?
    var onPageSelected: ((Int) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        scrollView.backgroundColor = .black
        scrollView.isPagingEnabled = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.bounces = true
        scrollView.alwaysBounceVertical = true
        scrollView.isDirectionalLockEnabled = true
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.delegate = self
        view.addSubview(scrollView)

        scrollView.addSubview(prevCard)
        scrollView.addSubview(currentBackdropCard)
        scrollView.addSubview(nextCard)

        playerVC.showsPlaybackControls = true
        playerVC.allowsPictureInPicturePlayback = false
        playerVC.entersFullScreenWhenPlaybackBegins = false
        playerVC.exitsFullScreenWhenPlaybackEnds = false
        playerVC.view.backgroundColor = .black

        addChild(playerVC)
        scrollView.addSubview(playerVC.view)
        playerVC.didMove(toParent: self)

        readyForDisplayObservation = playerVC.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.revealPlayerIfReady()
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if readyForDisplayObservation == nil {
            readyForDisplayObservation = playerVC.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.revealPlayerIfReady()
                }
            }
        }
        if currentItemObservation == nil, let player = playerVC.player {
            attachPlayerObserverIfNeeded(for: player)
        }
    }

    private func attachPlayerObserverIfNeeded(for player: AVPlayer) {
        currentItemObservation?.invalidate()
        currentItemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] player, _ in
            let hasItem = (player.currentItem != nil)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if hasItem {
                    self.scheduleFallbackRevealIfNeeded()
                    self.revealPlayerIfReady()
                }
            }
        }
    }

    private func hidePlayerUntilNewFrameReady() {
        isAwaitingNewItemDisplay = true
        fallbackRevealWorkItem?.cancel()
        fallbackRevealWorkItem = nil
        playerVC.view.layer.removeAllAnimations()
        playerVC.view.alpha = 0
    }

    private func scheduleFallbackRevealIfNeeded() {
        guard isAwaitingNewItemDisplay else { return }
        fallbackRevealWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isAwaitingNewItemDisplay else { return }
            self.revealPlayerView()
        }
        fallbackRevealWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func revealPlayerIfReady() {
        guard isAwaitingNewItemDisplay,
              playerVC.player?.currentItem != nil,
              playerVC.isReadyForDisplay else {
            return
        }
        revealPlayerView()
    }

    private func revealPlayerView() {
        isAwaitingNewItemDisplay = false
        fallbackRevealWorkItem?.cancel()
        fallbackRevealWorkItem = nil
        UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.playerVC.view.alpha = 1
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        if size != lastLayoutSize {
            lastLayoutSize = size
            scrollView.frame = view.bounds
            scrollView.contentSize = CGSize(
                width: size.width,
                height: size.height * CGFloat(max(1, playlist.count))
            )
            let targetOffsetY = CGFloat(currentIndex) * size.height
            if abs(scrollView.contentOffset.y - targetOffsetY) > 0.5 {
                scrollView.setContentOffset(CGPoint(x: 0, y: targetOffsetY), animated: false)
            }
            layoutSlots(anchorIndex: currentIndex, playerIndex: currentIndex)
        }
    }

    func configure(
        player: AVPlayer,
        playlist: [FolderVideoItem],
        currentIndex: Int,
        isAspectFill: Bool
    ) {
        if playerVC.player !== player {
            playerVC.player = player
            attachPlayerObserverIfNeeded(for: player)
        }

        let desiredGravity: AVLayerVideoGravity = isAspectFill ? .resizeAspectFill : .resizeAspect
        if playerVC.videoGravity != desiredGravity {
            playerVC.videoGravity = desiredGravity
        }
        if self.isAspectFill != isAspectFill {
            self.isAspectFill = isAspectFill
            prevCard.setAspectFill(isAspectFill)
            currentBackdropCard.setAspectFill(isAspectFill)
            nextCard.setAspectFill(isAspectFill)
        }

        let playlistChanged = self.playlist.count != playlist.count
        self.playlist = playlist
        scrollView.isScrollEnabled = playlist.count > 1

        let clampedIndex = min(max(0, currentIndex), max(0, playlist.count - 1))
        let indexChanged = (self.currentIndex != clampedIndex)
        self.currentIndex = clampedIndex

        let size = view.bounds.size
        if size.width > 0, size.height > 0 {
            if playlistChanged {
                scrollView.contentSize = CGSize(
                    width: size.width,
                    height: size.height * CGFloat(max(1, playlist.count))
                )
            }

            if indexChanged || playlistChanged {
                if indexChanged {
                    // Prevent previous video's last frame from flashing when switching via button / auto-play.
                    hidePlayerUntilNewFrameReady()
                    player.pause()
                    player.replaceCurrentItem(with: nil)
                }
                let targetOffsetY = CGFloat(clampedIndex) * size.height
                let distancePages = abs(scrollView.contentOffset.y - targetOffsetY) / size.height
                let shouldAnimate = indexChanged && !playlistChanged && distancePages <= 1.1 && !scrollView.isDragging && !scrollView.isDecelerating
                if abs(scrollView.contentOffset.y - targetOffsetY) > 1.0 {
                    scrollView.setContentOffset(CGPoint(x: 0, y: targetOffsetY), animated: shouldAnimate)
                }
                previewAnchorIndex = clampedIndex
                layoutSlots(anchorIndex: clampedIndex, playerIndex: clampedIndex)
                prefetchNeighborFrames(around: clampedIndex)
            } else if prevCard.boundItemId == nil && nextCard.boundItemId == nil {
                layoutSlots(anchorIndex: clampedIndex, playerIndex: clampedIndex)
                prefetchNeighborFrames(around: clampedIndex)
            }
        }
    }

    private func pageFrame(for index: Int) -> CGRect {
        let size = view.bounds.size
        return CGRect(x: 0, y: CGFloat(index) * size.height, width: size.width, height: size.height)
    }

    private func layoutSlots(anchorIndex: Int, playerIndex: Int) {
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        playerVC.view.frame = pageFrame(for: playerIndex)

        let prevIndex = anchorIndex - 1
        if playlist.indices.contains(prevIndex) {
            prevCard.frame = pageFrame(for: prevIndex)
            prevCard.configure(with: playlist[prevIndex], index: prevIndex, totalCount: playlist.count)
        } else {
            prevCard.configure(with: nil, index: prevIndex, totalCount: playlist.count)
        }

        if playlist.indices.contains(anchorIndex) {
            currentBackdropCard.frame = pageFrame(for: anchorIndex)
            currentBackdropCard.configure(with: playlist[anchorIndex], index: anchorIndex, totalCount: playlist.count)
        } else {
            currentBackdropCard.configure(with: nil, index: anchorIndex, totalCount: playlist.count)
        }

        let nextIndex = anchorIndex + 1
        if playlist.indices.contains(nextIndex) {
            nextCard.frame = pageFrame(for: nextIndex)
            nextCard.configure(with: playlist[nextIndex], index: nextIndex, totalCount: playlist.count)
        } else {
            nextCard.configure(with: nil, index: nextIndex, totalCount: playlist.count)
        }
    }

    private func prefetchNeighborFrames(around index: Int) {
        let indices = FolderVideoFeedPagingMath.prefetchIndices(around: index, pageCount: playlist.count)
        for idx in indices {
            let item = playlist[idx]
            let cacheKey = "\(item.id)#\(item.fileSize)"
            guard VideoFeedPreviewFrameCache.shared.cachedImage(for: cacheKey) == nil,
                  prefetchTasks[cacheKey] == nil else {
                continue
            }
            let fileURL = item.fileURL
            prefetchTasks[cacheKey] = Task.detached(priority: .utility) { [weak self] in
                if let image = VideoFeedPreviewFrameCache.generateFrame(for: fileURL) {
                    VideoFeedPreviewFrameCache.shared.store(image, for: cacheKey)
                }
                await MainActor.run { [weak self] in
                    self?.prefetchTasks.removeValue(forKey: cacheKey)
                }
            }
        }
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let pageHeight = view.bounds.height
        guard pageHeight > 0, playlist.count > 1 else { return }
        let anchor = FolderVideoFeedPagingMath.settledPage(
            contentOffsetY: scrollView.contentOffset.y,
            pageHeight: pageHeight,
            pageCount: playlist.count
        )
        if anchor != previewAnchorIndex {
            previewAnchorIndex = anchor
            layoutSlots(anchorIndex: anchor, playerIndex: currentIndex)
            prefetchNeighborFrames(around: anchor)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        commitSettledPageIfNeeded()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            commitSettledPageIfNeeded()
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        commitSettledPageIfNeeded()
    }

    private func commitSettledPageIfNeeded() {
        let pageHeight = view.bounds.height
        guard pageHeight > 0, !playlist.isEmpty else { return }
        let settled = FolderVideoFeedPagingMath.settledPage(
            contentOffsetY: scrollView.contentOffset.y,
            pageHeight: pageHeight,
            pageCount: playlist.count
        )
        guard settled != currentIndex else { return }

        // 1. Hide playerVC BEFORE moving it onto the new page so the previous video's frozen frame
        //    can NEVER flash on top of the new page's preview thumbnail.
        hidePlayerUntilNewFrameReady()
        playerVC.player?.pause()

        // 2. Notify SwiftUI while the old item is still attached so persistCurrentPosition() saves exact progress.
        currentIndex = settled
        previewAnchorIndex = settled
        onPageSelected?(settled)

        // 3. Flush old item buffer so isReadyForDisplay resets cleanly for the incoming episode.
        playerVC.player?.replaceCurrentItem(with: nil)

        // 4. Move the hidden playerVC onto the settled page (currentBackdropCard stays visible underneath).
        layoutSlots(anchorIndex: settled, playerIndex: settled)
        prefetchNeighborFrames(around: settled)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        fallbackRevealWorkItem?.cancel()
        fallbackRevealWorkItem = nil
        readyForDisplayObservation?.invalidate()
        readyForDisplayObservation = nil
        currentItemObservation?.invalidate()
        currentItemObservation = nil
        for task in prefetchTasks.values {
            task.cancel()
        }
        prefetchTasks.removeAll()
    }
}

private struct NativeVerticalVideoFeedView: UIViewControllerRepresentable {
    let player: AVPlayer
    let playlist: [FolderVideoItem]
    let currentIndex: Int
    let isAspectFill: Bool
    let onPageSelected: (Int) -> Void

    func makeUIViewController(context: Context) -> VerticalVideoFeedViewController {
        let vc = VerticalVideoFeedViewController()
        vc.onPageSelected = onPageSelected
        vc.configure(
            player: player,
            playlist: playlist,
            currentIndex: currentIndex,
            isAspectFill: isAspectFill
        )
        return vc
    }

    func updateUIViewController(_ uiViewController: VerticalVideoFeedViewController, context: Context) {
        uiViewController.onPageSelected = onPageSelected
        uiViewController.configure(
            player: player,
            playlist: playlist,
            currentIndex: currentIndex,
            isAspectFill: isAspectFill
        )
    }
}

struct FolderVideoPlaybackSheet: View {
    let session: VideoPlayerLaunchSession
    let savedProgressProvider: (FolderVideoItem) -> VideoPlaybackPositionRecord?
    let onSaveProgress: (FolderVideoItem, Double, Double) -> Void
    let onMarkCompleted: (FolderVideoItem, Double) -> Void
    let onClearProgress: (FolderVideoItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var currentIndex: Int
    @State private var player: AVPlayer = AVPlayer()
    @State private var playbackRate: Float = 1.0
    @State private var autoPlayNext: Bool = true
    @State private var showPlaylistSheet: Bool = false
    @State private var isPureFullScreen: Bool = false
    @State private var isAspectFill: Bool = false
    @State private var hasLoadedPlayerItem: Bool = false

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

    private var isLandscape: Bool {
        verticalSizeClass == .compact
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Native Douyin-style vertical paging UIScrollView: adjacent video frames slide 1:1 with zero black gap.
            NativeVerticalVideoFeedView(
                player: player,
                playlist: session.playlist,
                currentIndex: currentIndex,
                isAspectFill: isAspectFill,
                onPageSelected: { newIndex in
                    guard newIndex != currentIndex, session.playlist.indices.contains(newIndex) else { return }
                    AppHaptics.selection()
                    persistCurrentPosition()
                    currentIndex = newIndex
                }
            )
            .ignoresSafeArea()

            if let errorMessage {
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
                .background(Color.black.opacity(0.92).ignoresSafeArea())
            } else if isPreparingPlayback && (transcodeProgress != nil || !hasLoadedPlayerItem) {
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
                .background(Color.black.opacity(0.78).ignoresSafeArea())
                .allowsHitTesting(false)
            }

            // Overlay HUD layer (never shrinks the video frame!)
            if isPureFullScreen {
                pureFullScreenFloatingControls
            } else {
                VStack(spacing: 0) {
                    topOverlayBar
                    if didConvertForPreview || resumeBannerText != nil {
                        statusBadgesOverlay
                            .padding(.top, 8)
                    }
                    Spacer()
                    bottomOverlayBar
                }
            }
        }
        .statusBarHidden(isPureFullScreen)
        .onAppear {
            configureAudioSession()
            if verticalSizeClass == .compact {
                isPureFullScreen = true
            }
        }
        .onChange(of: verticalSizeClass) { newClass in
            withAnimation(.easeInOut(duration: 0.2)) {
                isPureFullScreen = (newClass == .compact)
            }
        }
        .onDisappear {
            persistCurrentPosition()
            if isPreparingPlayback {
                VideoTranscoderService.cancelActiveTranscode()
                isPreparingPlayback = false
            }
            teardownCurrentPlayer()
            releaseActiveSecurityScope()
            requestOrientation(.portrait)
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
            guard player.timeControlStatus == .playing else { return }
            persistCurrentPosition()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            guard let endedItem = notification.object as? AVPlayerItem,
                  let currentAVItem = player.currentItem,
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

    // MARK: - Pure Full-Screen Floating Pill (Landscape / Immersive Mode)

    private var pureFullScreenFloatingControls: some View {
        VStack {
            HStack {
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
                    .background(Color.black.opacity(0.62), in: Capsule())
                }

                Spacer()

                HStack(spacing: 6) {
                    if session.playlist.count > 1 {
                        Button {
                            AppHaptics.lightTap()
                            showPlaylistSheet = true
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "list.bullet")
                                Text("\(currentIndex + 1)/\(session.playlist.count)")
                                    .monospacedDigit()
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                        }
                    }

                    Menu {
                        Section("倍速播放") {
                            ForEach(Self.availableRates, id: \.self) { rate in
                                Button {
                                    applyRate(rate)
                                } label: {
                                    HStack {
                                        Text(formatRate(rate))
                                        if abs(playbackRate - rate) < 0.01 {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }

                        Section("画面与剧集") {
                            Button {
                                AppHaptics.selection()
                                isAspectFill.toggle()
                            } label: {
                                Label(isAspectFill ? "恢复适应画面" : "铺满全屏（去黑边）", systemImage: isAspectFill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            }

                            if hasPrevious {
                                Button {
                                    persistCurrentPosition()
                                    currentIndex -= 1
                                } label: {
                                    Label("上一集", systemImage: "backward.end.fill")
                                }
                            }
                            if hasNext {
                                Button {
                                    persistCurrentPosition()
                                    currentIndex += 1
                                } label: {
                                    Label("下一集", systemImage: "forward.end.fill")
                                }
                            }
                            if session.playlist.count > 1 {
                                Button {
                                    autoPlayNext.toggle()
                                } label: {
                                    Label(autoPlayNext ? "关闭自动连播" : "开启自动连播", systemImage: "repeat.circle")
                                }
                            }
                        }

                        Divider()

                        Button {
                            AppHaptics.lightTap()
                            exitPureFullScreen()
                        } label: {
                            Label("显示控制栏", systemImage: "rectangle.bottomthird.inset.filled")
                        }

                        Button(role: .destructive) {
                            persistCurrentPosition()
                            dismiss()
                        } label: {
                            Label("关闭播放器", systemImage: "xmark.circle")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(formatRate(playbackRate))
                                .font(.caption2.weight(.bold).monospacedDigit())
                            Image(systemName: "ellipsis")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                    }

                    Button {
                        AppHaptics.lightTap()
                        if isLandscape {
                            exitPureFullScreen()
                        } else {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isPureFullScreen = false
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.caption2.weight(.bold))
                            .padding(7)
                    }

                    Button {
                        AppHaptics.lightTap()
                        persistCurrentPosition()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .padding(7)
                    }
                }
                .foregroundStyle(.white.opacity(0.9))
                .background(Color.black.opacity(0.5), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            Spacer()
        }
    }

    // MARK: - Portrait Overlay Bars

    private var topOverlayBar: some View {
        HStack(spacing: 10) {
            Button {
                AppHaptics.lightTap()
                persistCurrentPosition()
                dismiss()
            } label: {
                Text("关闭")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.14), in: Capsule())
            }

            Text(currentItem?.fileName ?? "视频播放器")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .center)

            Menu {
                ForEach(Self.availableRates, id: \.self) { rate in
                    Button {
                        applyRate(rate)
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
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.16), in: Capsule())
            }

            Button {
                AppHaptics.selection()
                enterLandscapeFullScreen()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(7)
                    .background(Color.white.opacity(0.14), in: Circle())
            }

            if session.playlist.count > 1 {
                Button {
                    AppHaptics.lightTap()
                    showPlaylistSheet = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(7)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.78), Color.black.opacity(0.0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
    }

    private var statusBadgesOverlay: some View {
        VStack(spacing: 6) {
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
    }

    private var bottomOverlayBar: some View {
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

                    Text(currentItem.immediateParentFolderName)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)

                    Spacer()

                    Button {
                        AppHaptics.selection()
                        isAspectFill.toggle()
                    } label: {
                        Text(isAspectFill ? "适应" : "铺满")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }

                    Text(currentItem.formattedSize)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                }
            }

            HStack(spacing: 16) {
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
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.0), Color.black.opacity(0.84)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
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
                                    Text(item.immediateParentFolderName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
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
            .navigationTitle("本目录选集（\(session.playlist.count)）")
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

    // MARK: - Orientation & Playback Helpers

    private func enterLandscapeFullScreen() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isPureFullScreen = true
        }
        requestOrientation(.landscapeRight)
    }

    private func exitPureFullScreen() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isPureFullScreen = false
        }
        requestOrientation(.portrait)
    }

    private func requestOrientation(_ mask: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let windowScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            return
        }
        windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }

    private func applyRate(_ rate: Float) {
        AppHaptics.selection()
        playbackRate = rate
        player.defaultRate = rate
        if player.timeControlStatus != .paused {
            player.rate = rate
        }
    }

    private func loadCurrentVideo() async {
        if isPreparingPlayback {
            VideoTranscoderService.cancelActiveTranscode()
            isPreparingPlayback = false
        }
        didFinishInitialSeek = false
        player.pause()
        guard let item = currentItem else { return }

        loadedItemId = item.id
        isPreparingPlayback = true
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
            player.replaceCurrentItem(with: avItem)
            player.defaultRate = playbackRate
            hasLoadedPlayerItem = true

            if let saved = savedProgressProvider(item),
               !saved.isCompleted,
               saved.positionSeconds >= 3 {
                let targetTime = CMTime(seconds: saved.positionSeconds, preferredTimescale: 600)
                await player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
                resumeBannerText = "已从 \(FolderVideoLibraryService.formatDuration(saved.positionSeconds)) 续播（\(saved.shortProgressLabel)）"
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 4_500_000_000)
                    if loadedItemId == item.id {
                        resumeBannerText = nil
                    }
                }
            }
            didFinishInitialSeek = true

            player.play()
            if abs(playbackRate - 1.0) > 0.01 {
                player.rate = playbackRate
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
        hasLoadedPlayerItem = false
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func persistCurrentPosition() {
        guard didFinishInitialSeek, let item = currentItem, let avItem = player.currentItem else { return }
        let seconds = CMTimeGetSeconds(player.currentTime())
        let duration = avItem.duration.isNumeric ? CMTimeGetSeconds(avItem.duration) : 0
        if seconds.isFinite && duration.isFinite && duration > 5 {
            onSaveProgress(item, seconds, duration)
        }
    }

    private func restartFromBeginning() {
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
