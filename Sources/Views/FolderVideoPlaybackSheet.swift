import AVFoundation
import SwiftUI
import UIKit

enum FolderVideoFeedPagingMath {
    // presentationSize already includes the track's preferred rotation and pixel aspect.
    static func prefersLandscape(_ size: CGSize) -> Bool? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return size.width > size.height
    }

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

    /// Computes the exact 3-slot warm window `(previous, current, next)` for the 3-player ring pool.
    static func warmSlotWindow(around index: Int, pageCount: Int) -> [Int] {
        guard pageCount > 0 else { return [] }
        let clamped = min(max(0, index), pageCount - 1)
        var indices: [Int] = []
        if clamped - 1 >= 0 { indices.append(clamped - 1) }
        indices.append(clamped)
        if clamped + 1 < pageCount { indices.append(clamped + 1) }
        return indices
    }
}

private final class VideoFeedPreviewFrameCache {
    static let shared = VideoFeedPreviewFrameCache()
    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 64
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

/// Lightweight opaque GPU-backed `AVPlayerLayer` view so iOS can use Direct-to-Display hardware video scanout
/// at full native 60fps/120fps without per-frame alpha compositing.
private final class PlayerLayerHostView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = .black
        playerLayer.isOpaque = true
        playerLayer.backgroundColor = UIColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// One pooled slot in the 3-player warm ring (`Prev`, `Current`, `Next`).
/// Each slot owns its own `AVPlayer` + opaque `AVPlayerLayer` + fallback poster `UIImageView`,
/// so adjacent videos are ALREADY decoded on GPU before the user even finishes swiping.
private final class WarmVideoSlotView: UIView {
    let player: AVPlayer = {
        let p = AVPlayer()
        // Local files do not need network stall buffering — start on the very next vsync frame.
        p.automaticallyWaitsToMinimizeStalling = false
        p.actionAtItemEnd = .pause
        p.preventsDisplaySleepDuringVideoPlayback = true
        return p
    }()

    private let posterImageView = UIImageView()
    private let playerHostView = PlayerLayerHostView()

    private(set) var boundPageIndex: Int?
    private(set) var boundItemId: String?
    private(set) var boundItem: FolderVideoItem?
    private(set) var didConvertForPreview: Bool = false
    private(set) var didFinishInitialSeek: Bool = false
    private(set) var hasItemFailed: Bool = false
    private(set) var pendingResumeBanner: String?

    private var posterTask: Task<Void, Never>?
    private var sizeObservation: NSKeyValueObservation?
    private var scopedURL: URL?
    private var warmed = false
    var onDisplaySizeChanged: ((WarmVideoSlotView) -> Void)?
    private var itemStatusObservation: NSKeyValueObservation?
    private var readyForDisplayObservation: NSKeyValueObservation?
    var onNativePlaybackFailed: ((WarmVideoSlotView, FolderVideoItem) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = .black
        clipsToBounds = true

        posterImageView.isOpaque = true
        posterImageView.backgroundColor = .black
        posterImageView.contentMode = .scaleAspectFit
        posterImageView.clipsToBounds = true
        addSubview(posterImageView)

        playerHostView.playerLayer.player = player
        playerHostView.isHidden = true
        addSubview(playerHostView)

        readyForDisplayObservation = playerHostView.playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            let ready = layer.isReadyForDisplay
            Task { @MainActor [weak self] in
                guard let self, ready, self.playerHostView.playerLayer.isReadyForDisplay, self.player.currentItem != nil else { return }
                self.revealOpaquePlayerLayer()
            }
        }
    }

    private func revealOpaquePlayerLayer() {
        playerHostView.isHidden = false
        // Hide backing poster immediately to eliminate GPU overdraw behind the opaque video plane.
        posterImageView.isHidden = true
        posterTask?.cancel()
        posterTask = nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        posterImageView.frame = bounds
        playerHostView.frame = bounds
    }

    func setAspectFill(_ isAspectFill: Bool) {
        posterImageView.contentMode = isAspectFill ? .scaleAspectFill : .scaleAspectFit
        playerHostView.playerLayer.videoGravity = isAspectFill ? .resizeAspectFill : .resizeAspect
    }

    /// Pre-warms this slot for `item` at `pageIndex`.
    /// For native MP4/MOV/M4V files, immediately attaches an `AVPlayerItem` and seeks to saved progress (or 0)
    /// while paused & muted so the first video frame is ALREADY decoded in `AVPlayerLayer` on GPU.
    func prepare(
        item: FolderVideoItem,
        pageIndex: Int,
        scopeURL: URL,
        savedProgress: VideoPlaybackPositionRecord?,
        playbackRate: Float
    ) {
        // Fast path: already warm for this exact item & page!
        if boundItemId == item.id && boundPageIndex == pageIndex && !hasItemFailed {
            player.defaultRate = playbackRate
            return
        }

        resetSlot()
        if scopeURL.startAccessingSecurityScopedResource() { scopedURL = scopeURL }
        boundPageIndex = pageIndex
        boundItemId = item.id
        boundItem = item
        isHidden = false

        // Only spawn an extra AVAssetImageGenerator decode for extended formats or cached posters;
        // native MP4/MOV slots decode frame 0 directly on GPU via AVPlayerLayer without VideoToolbox contention.
        let cacheKey = "\(item.id)#\(item.fileSize)"
        if let cached = VideoFeedPreviewFrameCache.shared.cachedImage(for: cacheKey) {
            posterImageView.image = cached
            posterImageView.isHidden = false
        } else if item.isExtendedFormat {
            posterImageView.isHidden = false
            loadPosterFrame(for: item)
        } else {
            posterImageView.isHidden = true
        }

        // Do not auto-transcode non-native extended formats (MKV/AVI/FLV) while off-screen.
        guard !item.isExtendedFormat else {
            return
        }

        let asset = AVURLAsset(url: item.fileURL)
        let avItem = AVPlayerItem(asset: asset)
        avItem.preferredForwardBufferDuration = 2.0

        player.isMuted = true
        player.defaultRate = playbackRate
        player.replaceCurrentItem(with: avItem)

        observeItemStatus(avItem, for: item)

        if let saved = savedProgress, !saved.isCompleted, saved.positionSeconds >= 3 {
            let targetTime = CMTime(seconds: saved.positionSeconds, preferredTimescale: 600)
            pendingResumeBanner = "已从 \(FolderVideoLibraryService.formatDuration(saved.positionSeconds)) 续播（\(saved.shortProgressLabel)）"
            player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.player.currentItem === avItem else { return }
                    self.didFinishInitialSeek = true
                    self.prewarmIfReady()
                }
            }
        } else {
            didFinishInitialSeek = true
        }
    }

    /// Attaches a converted/playable URL (used for MKV/WebM/AVI/FLV or failed native MP4 fallback).
    func attachConvertedPlayableURL(
        _ playableURL: URL,
        for item: FolderVideoItem,
        savedProgress: VideoPlaybackPositionRecord?,
        playbackRate: Float
    ) {
        guard boundItemId == item.id else { return }
        hasItemFailed = false
        didConvertForPreview = (playableURL != item.fileURL)

        let avItem = AVPlayerItem(url: playableURL)
        avItem.preferredForwardBufferDuration = 2.0
        player.defaultRate = playbackRate
        player.replaceCurrentItem(with: avItem)
        observeItemStatus(avItem, for: item)

        if let saved = savedProgress, !saved.isCompleted, saved.positionSeconds >= 3 {
            let targetTime = CMTime(seconds: saved.positionSeconds, preferredTimescale: 600)
            pendingResumeBanner = "已从 \(FolderVideoLibraryService.formatDuration(saved.positionSeconds)) 续播（\(saved.shortProgressLabel)）"
            player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.player.currentItem === avItem else { return }
                    self.didFinishInitialSeek = true
                    self.prewarmIfReady()
                }
            }
        } else {
            didFinishInitialSeek = true
        }
    }

    private func prewarmIfReady() {
        guard !warmed, didFinishInitialSeek, player.isMuted, player.rate == 0,
              player.status == .readyToPlay, player.currentItem?.status == .readyToPlay else { return }
        warmed = true
        player.preroll(atRate: 1) { _ in }
    }

    func activateAndPlay(rate: Float) {
        if warmed { player.cancelPendingPrerolls() }
        warmed = true
        player.isMuted = false
        if abs(player.defaultRate - rate) > 0.01 {
            player.defaultRate = rate
        }
        if playerHostView.playerLayer.isReadyForDisplay && player.currentItem != nil {
            revealOpaquePlayerLayer()
        }
        // If at end, restart cleanly from 0.
        if let item = player.currentItem, item.duration.isNumeric {
            let dur = CMTimeGetSeconds(item.duration)
            let cur = CMTimeGetSeconds(player.currentTime())
            if dur > 1 && cur >= dur - 0.25 {
                player.seek(to: .zero)
            }
        }
        player.playImmediately(atRate: rate)
    }

    func deactivateAndPause() {
        player.pause()
        player.isMuted = true
    }

    func consumeResumeBanner() -> String? {
        let text = pendingResumeBanner
        pendingResumeBanner = nil
        return text
    }

    func resetSlot() {
        posterTask?.cancel()
        posterTask = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        sizeObservation?.invalidate()
        sizeObservation = nil
        player.cancelPendingPrerolls()
        warmed = false
        player.pause()
        player.isMuted = true
        player.replaceCurrentItem(with: nil)
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
        playerHostView.isHidden = true
        posterImageView.image = nil
        posterImageView.isHidden = false
        boundPageIndex = nil
        boundItemId = nil
        boundItem = nil
        didConvertForPreview = false
        didFinishInitialSeek = false
        hasItemFailed = false
        pendingResumeBanner = nil
        isHidden = true
    }

    private func observeItemStatus(_ avItem: AVPlayerItem, for item: FolderVideoItem) {
        itemStatusObservation?.invalidate()
        let targetId = item.id
        sizeObservation = avItem.observe(\.presentationSize, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === observed else { return }
                self.onDisplaySizeChanged?(self)
            }
        }
        itemStatusObservation = avItem.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            let status = observedItem.status
            Task { @MainActor [weak self] in
                guard let self, self.boundItemId == targetId, self.player.currentItem === observedItem else { return }
                if status == .failed {
                    self.hasItemFailed = true
                    self.onNativePlaybackFailed?(self, item)
                } else if status == .readyToPlay {
                    self.prewarmIfReady()
                    if self.playerHostView.playerLayer.isReadyForDisplay { self.revealOpaquePlayerLayer() }
                }
            }
        }
    }

    private func loadPosterFrame(for item: FolderVideoItem) {
        let cacheKey = "\(item.id)#\(item.fileSize)"
        if let cached = VideoFeedPreviewFrameCache.shared.cachedImage(for: cacheKey) {
            posterImageView.image = cached
            return
        }
        let targetId = item.id
        let fileURL = item.fileURL
        posterTask = Task.detached(priority: .userInitiated) { [weak self] in
            let image = VideoFeedPreviewFrameCache.generateFrame(for: fileURL)
            if let image {
                VideoFeedPreviewFrameCache.shared.store(image, for: cacheKey)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.boundItemId == targetId else { return }
                self.posterImageView.image = image
            }
        }
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        if newSuperview == nil {
            posterTask?.cancel()
            posterTask = nil
            itemStatusObservation?.invalidate()
            itemStatusObservation = nil
            resetSlot()
            readyForDisplayObservation?.invalidate()
            readyForDisplayObservation = nil
        }
    }
}

private final class VerticalVideoFeedScrollView: UIScrollView {
    var immersive = false
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            let refView = superview ?? self
            let location = panGestureRecognizer.location(in: refView)
            let height = refView.bounds.height
            // Keep top bar and bottom scrubber / controls bar untouched.
            let topExclusion: CGFloat = immersive ? 52 : 72
            let bottomExclusion: CGFloat = immersive ? 28 : 128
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

/// Isolated clock state observed ONLY by `VideoScrubberRow` so periodic time ticks
/// NEVER trigger SwiftUI root body re-renders or `updateUIViewController` during video playback.
@MainActor
private final class VideoPlaybackClock: ObservableObject {
    @Published var currentTimeSeconds: Double = 0
    @Published var durationSeconds: Double = 0
    var isUserScrubbing: Bool = false
}

@MainActor
private final class VideoFeedPlaybackBridge: ObservableObject {
    @Published var isPlaying: Bool = true
    @Published var isPreparingTranscode: Bool = false
    @Published var transcodeProgress: VideoTranscodeProgress?
    @Published var didConvertForPreview: Bool = false
    @Published var errorMessage: String?
    @Published var resumeBannerText: String?

    let clock = VideoPlaybackClock()
    weak var controller: VerticalVideoFeedViewController?

    func togglePlayPause() {
        controller?.togglePlayPause()
    }

    func seek(to seconds: Double) {
        clock.currentTimeSeconds = seconds
        controller?.seekActivePlayer(to: seconds)
    }

    func restartFromBeginning() {
        resumeBannerText = nil
        controller?.restartActivePlayerFromBeginning()
    }

    func applyRate(_ rate: Float) {
        controller?.applyPlaybackRate(rate)
    }

    func retryCurrent() {
        controller?.retryActiveEpisode()
    }

    func persistCurrentPosition() {
        controller?.persistActivePosition()
    }

    func teardownAll() {
        controller?.teardownAllSlots()
    }
}

private struct VideoScrubberRow: View {
    @ObservedObject var clock: VideoPlaybackClock
    let isPlaying: Bool
    let onTogglePlayPause: () -> Void
    let onSeek: (Double) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onTogglePlayPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
            }

            Text(FolderVideoLibraryService.formatDuration(clock.currentTimeSeconds))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
                .frame(minWidth: 34, alignment: .trailing)

            Slider(
                value: Binding(
                    get: {
                        min(max(0, clock.currentTimeSeconds), max(1, clock.durationSeconds))
                    },
                    set: { newValue in
                        clock.currentTimeSeconds = newValue
                    }
                ),
                in: 0...max(1, clock.durationSeconds),
                onEditingChanged: { editing in
                    clock.isUserScrubbing = editing
                    if !editing {
                        onSeek(clock.currentTimeSeconds)
                    }
                }
            )
            .tint(MediaTheme.mint)

            Text(FolderVideoLibraryService.formatDuration(clock.durationSeconds))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.72))
                .frame(minWidth: 34, alignment: .leading)
        }
    }
}

private final class VerticalVideoFeedViewController: UIViewController, UIScrollViewDelegate {
    private let scrollView = VerticalVideoFeedScrollView()
    // 3-slot warm AVPlayerLayer ring pool (Prev / Current / Next) — zero decoder teardown on swipe!
    private let slots: [WarmVideoSlotView] = [WarmVideoSlotView(), WarmVideoSlotView(), WarmVideoSlotView()]

    private var playlist: [FolderVideoItem] = []
    private var currentIndex: Int = 0
    private var isAspectFill: Bool = false
    private var playbackRate: Float = 1.0
    private var rotationTask: Task<Void, Never>?
    var followsVideo = false {
        didSet {
            guard followsVideo != oldValue else { return }
            scrollView.immersive = followsVideo
            scheduleRotation()
        }
    }

    private func scheduleRotation() {
        rotationTask?.cancel()
        guard followsVideo, let slot = activeSlotRef, let item = slot.player.currentItem else { return }
        rotationTask = Task { @MainActor [weak self, weak slot] in
            // Avoid resizing the scroll view under the finger or during a rapid series of flicks.
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled, let self, let slot, self.followsVideo,
                  self.activeSlotRef === slot, slot.player.currentItem === item,
                  slot.boundPageIndex == self.currentIndex,
                  !self.scrollView.isDragging, !self.scrollView.isDecelerating,
                  abs(self.scrollView.contentOffset.y - CGFloat(self.currentIndex) * self.view.bounds.height) < 1,
                  let landscape = FolderVideoFeedPagingMath.prefersLandscape(item.presentationSize),
                  let scene = self.view.window?.windowScene, scene.activationState == .foregroundActive,
                  scene.interfaceOrientation.isLandscape != landscape else { return }
            let mask: UIInterfaceOrientationMask = landscape ? .landscape : .portrait
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in
                Diagnostics.record("系统未允许播放器自动旋转，保持当前方向")
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        scheduleRotation()
    }

    private var lastLayoutSize: CGSize = .zero
    private var activeTranscodeTask: Task<Void, Never>?
    private var activeSlotRef: WarmVideoSlotView?
    private var endOfItemObserver: NSObjectProtocol?
    private var progressTickTimer: Timer?
    var isAdHocFileSelection: Bool = false

    weak var bridge: VideoFeedPlaybackBridge?
    var savedProgressProvider: ((FolderVideoItem) -> VideoPlaybackPositionRecord?)?
    var onSaveProgress: ((FolderVideoItem, Double, Double) -> Void)?
    var onMarkCompleted: ((FolderVideoItem, Double) -> Void)?
    var onPageSelected: ((Int) -> Void)?
    var onAutoPlayNextRequested: (() -> Void)?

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

        for slot in slots {
            slot.isHidden = true
            slot.onDisplaySizeChanged = { [weak self] slot in
                guard let self, self.activeSlotRef === slot else { return }
                self.scheduleRotation()
            }
            slot.onNativePlaybackFailed = { [weak self] failedSlot, item in
                self?.handleNativePlaybackFailure(in: failedSlot, for: item)
            }
            scrollView.addSubview(slot)
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        tap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(tap)

        endOfItemObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let endedItem = notification.object as? AVPlayerItem else { return }
            Task { @MainActor [weak self] in
                self?.handlePlayerItemDidReachEnd(endedItem)
            }
        }

        progressTickTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickActivePlaybackClock()
            }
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
            repositionSlotsForCurrentSize()
            if !playlist.isEmpty {
                syncWarmSlots(around: currentIndex, activateCurrent: activeSlotRef == nil)
            }
        }
    }

    func configure(
        playlist: [FolderVideoItem],
        currentIndex: Int,
        isAspectFill: Bool,
        playbackRate: Float
    ) {
        if abs(self.playbackRate - playbackRate) > 0.01 {
            self.playbackRate = playbackRate
            for slot in slots {
                slot.player.defaultRate = playbackRate
            }
        }

        if self.isAspectFill != isAspectFill {
            self.isAspectFill = isAspectFill
            for slot in slots {
                slot.setAspectFill(isAspectFill)
            }
        }

        let playlistChanged = (self.playlist.count != playlist.count) || (self.playlist.first?.id != playlist.first?.id)
        self.playlist = playlist
        scrollView.isScrollEnabled = playlist.count > 1

        let clampedIndex = min(max(0, currentIndex), max(0, playlist.count - 1))
        let indexChanged = (self.currentIndex != clampedIndex)
        self.currentIndex = clampedIndex

        let size = view.bounds.size
        guard size.width > 0, size.height > 0, !playlist.isEmpty else { return }

        if playlistChanged {
            scrollView.contentSize = CGSize(
                width: size.width,
                height: size.height * CGFloat(max(1, playlist.count))
            )
        }

        if indexChanged || playlistChanged || activeSlotRef == nil {
            let targetOffsetY = CGFloat(clampedIndex) * size.height
            let distancePages = abs(scrollView.contentOffset.y - targetOffsetY) / size.height
            let shouldAnimate = indexChanged && !playlistChanged && distancePages <= 1.1 && !scrollView.isDragging && !scrollView.isDecelerating
            if abs(scrollView.contentOffset.y - targetOffsetY) > 1.0 {
                scrollView.setContentOffset(CGPoint(x: 0, y: targetOffsetY), animated: shouldAnimate)
            }
            syncWarmSlots(around: clampedIndex, activateCurrent: true)
        }
    }

    // MARK: - 3-Slot Warm Ring Management

    private func pageFrame(for index: Int) -> CGRect {
        let size = view.bounds.size
        return CGRect(x: 0, y: CGFloat(index) * size.height, width: size.width, height: size.height)
    }

    private func repositionSlotsForCurrentSize() {
        for slot in slots {
            if let page = slot.boundPageIndex {
                slot.frame = pageFrame(for: page)
            }
        }
    }

    private func syncWarmSlots(around centerIndex: Int, activateCurrent: Bool) {
        guard playlist.indices.contains(centerIndex) else { return }

        let desiredPages = FolderVideoFeedPagingMath.warmSlotWindow(around: centerIndex, pageCount: playlist.count)
        let desiredSet = Set(desiredPages)

        // 1. Identify which slots already match one of the desired pages.
        var assignedByPage: [Int: WarmVideoSlotView] = [:]
        var freeSlots: [WarmVideoSlotView] = []

        for slot in slots {
            if let boundPage = slot.boundPageIndex,
               desiredSet.contains(boundPage),
               playlist.indices.contains(boundPage),
               slot.boundItemId == playlist[boundPage].id,
               assignedByPage[boundPage] == nil {
                assignedByPage[boundPage] = slot
            } else {
                freeSlots.append(slot)
            }
        }

        // Start the selected player before preparing a new neighbor.
        if activateCurrent, let current = assignedByPage[centerIndex] {
            activateSlot(current, for: playlist[centerIndex])
        }
        let order = [centerIndex] + desiredPages.filter { $0 != centerIndex }
        for page in order where assignedByPage[page] == nil {
            guard let slot = freeSlots.popLast() else { break }
            let item = playlist[page]
            slot.frame = pageFrame(for: page)
            slot.setAspectFill(isAspectFill)
            slot.prepare(
                item: item,
                pageIndex: page,
                scopeURL: isAdHocFileSelection ? item.fileURL : item.rootFolderURL,
                savedProgress: savedProgressProvider?(item),
                playbackRate: playbackRate
            )
            assignedByPage[page] = slot
            if activateCurrent && page == centerIndex {
                activateSlot(slot, for: item)
            }
        }

        // 3. Reset any leftover unused slot (e.g. when playlist has only 1–2 items).
        for unused in freeSlots {
            unused.resetSlot()
        }

        // 4. Ensure frames & pause state of neighbor slots.
        for (page, slot) in assignedByPage {
            slot.frame = pageFrame(for: page)
            if page != centerIndex && !slot.player.isMuted {
                slot.deactivateAndPause()
            }
        }

    }

    private func activateSlot(_ slot: WarmVideoSlotView, for item: FolderVideoItem) {
        if activeSlotRef !== slot { activeSlotRef?.deactivateAndPause() }
        if let task = activeTranscodeTask {
            task.cancel()
            activeTranscodeTask = nil
            VideoTranscoderService.cancelActiveTranscode()
        }

        activeSlotRef = slot
        scheduleRotation()
        bridge?.errorMessage = nil
        bridge?.transcodeProgress = nil
        bridge?.isPreparingTranscode = false
        bridge?.didConvertForPreview = slot.didConvertForPreview
        bridge?.resumeBannerText = nil

        if slot.hasItemFailed || (item.isExtendedFormat && slot.player.currentItem == nil) {
            startTranscodeForActiveSlot(slot, item: item)
            return
        }

        // INSTANT PLAYBACK: slot is ALREADY warm with decoded first frame in AVPlayerLayer!
        slot.activateAndPlay(rate: playbackRate)
        bridge?.isPlaying = true
        tickActivePlaybackClock()

        if let banner = slot.consumeResumeBanner() {
            showResumeBanner(banner, for: item.id)
        }
    }

    private func handleNativePlaybackFailure(in slot: WarmVideoSlotView, for item: FolderVideoItem) {
        guard slot === activeSlotRef, slot.boundItemId == item.id else { return }
        startTranscodeForActiveSlot(slot, item: item)
    }

    private func startTranscodeForActiveSlot(_ slot: WarmVideoSlotView, item: FolderVideoItem) {
        activeTranscodeTask?.cancel()
        bridge?.isPreparingTranscode = true
        bridge?.isPlaying = false
        bridge?.errorMessage = nil

        let expectedId = item.id
        activeTranscodeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let playableURL = try await VideoTranscoderService.preparePlayablePreviewURL(
                    for: item.fileURL,
                    fileSize: item.fileSize,
                    onProgress: { [weak self] tp in
                        Task { @MainActor [weak self] in
                            self?.bridge?.transcodeProgress = tp
                        }
                    }
                )
                guard !Task.isCancelled, self.activeSlotRef === slot, slot.boundItemId == expectedId else { return }
                self.bridge?.isPreparingTranscode = false
                self.bridge?.transcodeProgress = nil
                self.bridge?.didConvertForPreview = (playableURL != item.fileURL)

                self.activeTranscodeTask = nil
                slot.attachConvertedPlayableURL(
                    playableURL,
                    for: item,
                    savedProgress: self.savedProgressProvider?(item),
                    playbackRate: self.playbackRate
                )
                slot.activateAndPlay(rate: self.playbackRate)
                self.bridge?.isPlaying = true
                if let banner = slot.consumeResumeBanner() {
                    self.showResumeBanner(banner, for: item.id)
                }
            } catch {
                guard !Task.isCancelled, self.activeSlotRef === slot, slot.boundItemId == expectedId else { return }
                self.bridge?.isPreparingTranscode = false
                self.bridge?.transcodeProgress = nil
                self.bridge?.errorMessage = error.localizedDescription
            }
        }
    }

    private func showResumeBanner(_ text: String, for itemId: String) {
        bridge?.resumeBannerText = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, self.activeSlotRef?.boundItemId == itemId else { return }
            if self.bridge?.resumeBannerText == text {
                self.bridge?.resumeBannerText = nil
            }
        }
    }

    // MARK: - Playback Controls (Called via Bridge / Tap)

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in: view)
        let height = view.bounds.height
        guard location.y > 72 && location.y < max(112, height - 128) else { return }
        togglePlayPause()
    }

    func togglePlayPause() {
        guard let slot = activeSlotRef, slot.player.currentItem != nil else { return }
        if slot.player.timeControlStatus == .paused {
            slot.activateAndPlay(rate: playbackRate)
            bridge?.isPlaying = true
        } else {
            slot.player.pause()
            bridge?.isPlaying = false
            persistActivePosition()
        }
    }

    func seekActivePlayer(to seconds: Double) {
        guard let slot = activeSlotRef, slot.player.currentItem != nil else { return }
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        slot.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func restartActivePlayerFromBeginning() {
        guard let slot = activeSlotRef, slot.player.currentItem != nil else { return }
        slot.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeSlotRef === slot else { return }
                slot.activateAndPlay(rate: self.playbackRate)
                self.bridge?.isPlaying = true
            }
        }
    }

    func applyPlaybackRate(_ rate: Float) {
        playbackRate = rate
        for slot in slots {
            slot.player.defaultRate = rate
        }
        if let slot = activeSlotRef, slot.player.timeControlStatus != .paused {
            slot.player.rate = rate
        }
    }

    func retryActiveEpisode() {
        guard let slot = activeSlotRef, let item = slot.boundItem, let page = slot.boundPageIndex else { return }
        slot.resetSlot()
        slot.frame = pageFrame(for: page)
        slot.setAspectFill(isAspectFill)
        slot.prepare(
            item: item,
            pageIndex: page,
            scopeURL: isAdHocFileSelection ? item.fileURL : item.rootFolderURL,
            savedProgress: savedProgressProvider?(item),
            playbackRate: playbackRate
        )
        activateSlot(slot, for: item)
    }

    func persistActivePosition() {
        guard let slot = activeSlotRef,
              slot.didFinishInitialSeek,
              let item = slot.boundItem,
              let avItem = slot.player.currentItem else {
            return
        }
        let seconds = CMTimeGetSeconds(slot.player.currentTime())
        let duration = avItem.duration.isNumeric ? CMTimeGetSeconds(avItem.duration) : 0
        if seconds.isFinite && duration.isFinite && duration > 5 {
            onSaveProgress?(item, seconds, duration)
        }
    }

    func teardownAllSlots() {
        rotationTask?.cancel()
        persistActivePosition()
        if let task = activeTranscodeTask {
            task.cancel()
            activeTranscodeTask = nil
            VideoTranscoderService.cancelActiveTranscode()
        }
        progressTickTimer?.invalidate()
        progressTickTimer = nil
        if let observer = endOfItemObserver {
            NotificationCenter.default.removeObserver(observer)
            endOfItemObserver = nil
        }
        for slot in slots {
            slot.resetSlot()
        }
        activeSlotRef = nil
    }

    private func tickActivePlaybackClock() {
        guard let slot = activeSlotRef, let avItem = slot.player.currentItem else {
            return
        }
        let cur = CMTimeGetSeconds(slot.player.currentTime())
        let dur = avItem.duration.isNumeric ? CMTimeGetSeconds(avItem.duration) : 0
        if let clock = bridge?.clock, !clock.isUserScrubbing {
            if cur.isFinite && cur >= 0 {
                clock.currentTimeSeconds = cur
            }
            if dur.isFinite && dur > 0 {
                clock.durationSeconds = dur
            }
        }
    }

    private func handlePlayerItemDidReachEnd(_ endedItem: AVPlayerItem) {
        guard let slot = activeSlotRef,
              slot.player.currentItem === endedItem,
              let item = slot.boundItem else {
            return
        }
        let duration = endedItem.duration.isNumeric ? CMTimeGetSeconds(endedItem.duration) : 0
        onMarkCompleted?(item, duration)
        bridge?.isPlaying = false
        if !scrollView.isDragging && !scrollView.isDecelerating {
            onAutoPlayNextRequested?()
        }
    }

    // MARK: - UIScrollViewDelegate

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
        guard settled != currentIndex else { scheduleRotation(); return }

        // 1. Save progress and pause the outgoing video immediately.
        persistActivePosition()
        activeSlotRef?.deactivateAndPause()

        // 2. Rotate our 3-player warm ring synchronously -> next slot is ALREADY decoded and plays on this exact frame!
        currentIndex = settled
        syncWarmSlots(around: settled, activateCurrent: true)

        // 3. Notify SwiftUI to update header/footer metadata.
        onPageSelected?(settled)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || isMovingFromParent {
            teardownAllSlots()
        }
    }
}

private struct NativeVerticalVideoFeedView: UIViewControllerRepresentable {
    let bridge: VideoFeedPlaybackBridge
    let followsVideo: Bool
    let playlist: [FolderVideoItem]
    let currentIndex: Int
    let isAspectFill: Bool
    let playbackRate: Float
    let isAdHocFileSelection: Bool
    let savedProgressProvider: (FolderVideoItem) -> VideoPlaybackPositionRecord?
    let onSaveProgress: (FolderVideoItem, Double, Double) -> Void
    let onMarkCompleted: (FolderVideoItem, Double) -> Void
    let onPageSelected: (Int) -> Void
    let onAutoPlayNextRequested: () -> Void

    func makeUIViewController(context: Context) -> VerticalVideoFeedViewController {
        let vc = VerticalVideoFeedViewController()
        vc.followsVideo = followsVideo
        vc.bridge = bridge
        bridge.controller = vc
        vc.isAdHocFileSelection = isAdHocFileSelection
        vc.savedProgressProvider = savedProgressProvider
        vc.onSaveProgress = onSaveProgress
        vc.onMarkCompleted = onMarkCompleted
        vc.onPageSelected = onPageSelected
        vc.onAutoPlayNextRequested = onAutoPlayNextRequested
        vc.configure(
            playlist: playlist,
            currentIndex: currentIndex,
            isAspectFill: isAspectFill,
            playbackRate: playbackRate
        )
        return vc
    }

    func updateUIViewController(_ uiViewController: VerticalVideoFeedViewController, context: Context) {
        uiViewController.followsVideo = followsVideo
        uiViewController.bridge = bridge
        bridge.controller = uiViewController
        uiViewController.isAdHocFileSelection = isAdHocFileSelection
        uiViewController.savedProgressProvider = savedProgressProvider
        uiViewController.onSaveProgress = onSaveProgress
        uiViewController.onMarkCompleted = onMarkCompleted
        uiViewController.onPageSelected = onPageSelected
        uiViewController.onAutoPlayNextRequested = onAutoPlayNextRequested
        uiViewController.configure(
            playlist: playlist,
            currentIndex: currentIndex,
            isAspectFill: isAspectFill,
            playbackRate: playbackRate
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

    @StateObject private var bridge = VideoFeedPlaybackBridge()
    @State private var currentIndex: Int
    @State private var playbackRate: Float = 1.0
    @State private var autoPlayNext: Bool = true
    @State private var showPlaylistSheet: Bool = false
    @State private var isPureFullScreen: Bool = false
    @State private var isAspectFill: Bool = false

    private let progressPersistTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()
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
        ZStack {
            Color.black.ignoresSafeArea()

            // Native 3-player warm-pool AVPlayerLayer vertical paging feed (TikTok / Douyin architecture).
            NativeVerticalVideoFeedView(
                bridge: bridge,
                followsVideo: isPureFullScreen,
                playlist: session.playlist,
                currentIndex: currentIndex,
                isAspectFill: isAspectFill,
                playbackRate: playbackRate,
                isAdHocFileSelection: session.isAdHocFileSelection,
                savedProgressProvider: savedProgressProvider,
                onSaveProgress: onSaveProgress,
                onMarkCompleted: onMarkCompleted,
                onPageSelected: { newIndex in
                    guard newIndex != currentIndex, session.playlist.indices.contains(newIndex) else { return }
                    AppHaptics.selection()
                    currentIndex = newIndex
                },
                onAutoPlayNextRequested: {
                    if autoPlayNext && hasNext {
                        currentIndex += 1
                    }
                }
            )
            .ignoresSafeArea()

            // Crisp translucent play button when paused (Douyin style)
            if !bridge.isPlaying && !bridge.isPreparingTranscode && bridge.errorMessage == nil {
                Button {
                    bridge.togglePlayPause()
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 72, height: 72)
                        .background(Color.black.opacity(0.45), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
                }
                .transition(.opacity)
            }

            if let errorMessage = bridge.errorMessage {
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
                            bridge.retryCurrent()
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
            } else if bridge.isPreparingTranscode {
                VStack(spacing: 14) {
                    if let tp = bridge.transcodeProgress, let fraction = tp.fraction {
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
                        Text(bridge.transcodeProgress?.phase.rawValue ?? "正在用内置 FFmpeg 转换以便播放…")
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
                    if bridge.didConvertForPreview || bridge.resumeBannerText != nil {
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
            // A portrait clip is still full-screen after automatic rotation.
            if newClass == .compact { isPureFullScreen = true }
        }
        .onDisappear {
            bridge.teardownAll()
            requestOrientation(.portrait)
            if !BackgroundKeepAliveCoordinator.shared.isKeepAliveAudioActive {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                bridge.persistCurrentPosition()
            }
        }
        .onReceive(progressPersistTimer) { _ in
            guard bridge.isPlaying else { return }
            bridge.persistCurrentPosition()
        }
        .sheet(isPresented: $showPlaylistSheet) {
            playlistSheet
        }
    }

    // MARK: - Pure Full-Screen Floating Pill (Landscape / Immersive Mode)

    private var pureFullScreenFloatingControls: some View {
        VStack {
            HStack {
                if let resumeBannerText = bridge.resumeBannerText {
                    HStack(spacing: 8) {
                        Text(resumeBannerText)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white)
                        Button("从头播放") {
                            AppHaptics.lightTap()
                            bridge.restartFromBeginning()
                        }
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(MediaTheme.mint)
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
                                    bridge.persistCurrentPosition()
                                    currentIndex -= 1
                                } label: {
                                    Label("上一集", systemImage: "backward.end.fill")
                                }
                            }
                            if hasNext {
                                Button {
                                    bridge.persistCurrentPosition()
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
                            bridge.persistCurrentPosition()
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
                        exitPureFullScreen()
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.caption2.weight(.bold))
                            .padding(7)
                    }

                    Button {
                        AppHaptics.lightTap()
                        bridge.persistCurrentPosition()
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

            scrubberRow
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
        }
    }

    // MARK: - Portrait Overlay Bars

    private var topOverlayBar: some View {
        HStack(spacing: 10) {
            Button {
                AppHaptics.lightTap()
                bridge.persistCurrentPosition()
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
                enterAdaptiveFullScreen()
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
            if bridge.didConvertForPreview {
                HStack(spacing: 5) {
                    Image(systemName: "wand.and.stars")
                        .font(.caption2)
                    Text("已转换为兼容格式")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.indigo.opacity(0.84), in: Capsule())
            }

            if let resumeBannerText = bridge.resumeBannerText {
                HStack(spacing: 8) {
                    Text(resumeBannerText)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white)
                    Button("从头播放") {
                        AppHaptics.lightTap()
                        bridge.restartFromBeginning()
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(MediaTheme.mint)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
            }
        }
    }

    private var scrubberRow: some View {
        VideoScrubberRow(
            clock: bridge.clock,
            isPlaying: bridge.isPlaying,
            onTogglePlayPause: { bridge.togglePlayPause() },
            onSeek: { bridge.seek(to: $0) }
        )
    }

    private var bottomOverlayBar: some View {
        VStack(spacing: 8) {
            scrubberRow

            if let currentItem {
                HStack(spacing: 6) {
                    Text("\(currentIndex + 1) / \(session.playlist.count)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(MediaTheme.action.opacity(0.9), in: Capsule())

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
                        bridge.persistCurrentPosition()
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
                        bridge.persistCurrentPosition()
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
                            bridge.persistCurrentPosition()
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
            .mediaListBackground()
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

    // MARK: - Orientation

    private func enterAdaptiveFullScreen() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isPureFullScreen = true
        }
    }

    private func exitPureFullScreen() {
        bridge.controller?.followsVideo = false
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
        bridge.applyRate(rate)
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
