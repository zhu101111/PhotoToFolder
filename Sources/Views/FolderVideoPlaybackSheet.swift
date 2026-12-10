import AVFoundation
import AVKit
import SwiftUI
import UIKit

enum FolderVideoSwipeDecision: Equatable, Sendable {
    case next
    case previous
    case stay

    static func evaluate(
        translationY: CGFloat,
        velocityY: CGFloat,
        hasPrevious: Bool,
        hasNext: Bool,
        distanceThreshold: CGFloat = 70,
        velocityThreshold: CGFloat = 480
    ) -> FolderVideoSwipeDecision {
        // Swiping UP (negative Y) -> next episode (Douyin style)
        if (translationY <= -distanceThreshold || velocityY <= -velocityThreshold), hasNext {
            return .next
        }
        // Swiping DOWN (positive Y) -> previous episode
        if (translationY >= distanceThreshold || velocityY >= velocityThreshold), hasPrevious {
            return .previous
        }
        return .stay
    }

    static func visualOffset(
        for rawY: CGFloat,
        hasPrevious: Bool,
        hasNext: Bool,
        maxTravel: CGFloat = 240,
        maxEdgeTravel: CGFloat = 52
    ) -> CGFloat {
        let canMove = (rawY < 0 && hasNext) || (rawY > 0 && hasPrevious)
        if canMove {
            // Smooth 1:1 tracking near center with gentle resistance only past maxTravel.
            let sign: CGFloat = rawY >= 0 ? 1 : -1
            let absY = abs(rawY)
            if absY <= maxTravel {
                return rawY * 0.92
            }
            let extra = absY - maxTravel
            return sign * (maxTravel * 0.92 + extra * 0.25)
        } else {
            // Soft rubber-band at first/last episode boundaries.
            let clamped = max(-maxEdgeTravel, min(maxEdgeTravel, rawY * 0.22))
            return clamped
        }
    }

    static func hintState(
        for rawY: CGFloat,
        hasPrevious: Bool,
        hasNext: Bool,
        distanceThreshold: CGFloat = 70
    ) -> FolderVideoSwipeHintState {
        guard abs(rawY) > 14 else { return .idle }
        if rawY < 0 {
            guard hasNext else { return .atLastEdge }
            return rawY <= -distanceThreshold ? .readyNext : .pullingNext
        } else {
            guard hasPrevious else { return .atFirstEdge }
            return rawY >= distanceThreshold ? .readyPrevious : .pullingPrevious
        }
    }
}

enum FolderVideoSwipeHintState: Equatable, Sendable {
    case idle
    case pullingNext
    case readyNext
    case atLastEdge
    case pullingPrevious
    case readyPrevious
    case atFirstEdge
}

private struct NativeAVPlayerControllerView: UIViewControllerRepresentable {
    let player: AVPlayer
    let isAspectFill: Bool
    let enableVerticalSwipe: Bool
    let hasPrevious: Bool
    let hasNext: Bool
    let onHintStateChanged: (FolderVideoSwipeHintState) -> Void
    let onCommitSwitch: (FolderVideoSwipeDecision) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            enableVerticalSwipe: enableVerticalSwipe,
            hasPrevious: hasPrevious,
            hasNext: hasNext,
            onHintStateChanged: onHintStateChanged,
            onCommitSwitch: onCommitSwitch
        )
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = true
        vc.allowsPictureInPicturePlayback = false
        vc.entersFullScreenWhenPlaybackBegins = false
        vc.exitsFullScreenWhenPlaybackEnds = false
        vc.videoGravity = isAspectFill ? .resizeAspectFill : .resizeAspect
        vc.view.backgroundColor = .black

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleVerticalPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = context.coordinator
        vc.view.addGestureRecognizer(pan)

        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        let desiredGravity: AVLayerVideoGravity = isAspectFill ? .resizeAspectFill : .resizeAspect
        if uiViewController.videoGravity != desiredGravity {
            uiViewController.videoGravity = desiredGravity
        }
        context.coordinator.enableVerticalSwipe = enableVerticalSwipe
        context.coordinator.hasPrevious = hasPrevious
        context.coordinator.hasNext = hasNext
        context.coordinator.onHintStateChanged = onHintStateChanged
        context.coordinator.onCommitSwitch = onCommitSwitch
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enableVerticalSwipe: Bool
        var hasPrevious: Bool
        var hasNext: Bool
        var onHintStateChanged: (FolderVideoSwipeHintState) -> Void
        var onCommitSwitch: (FolderVideoSwipeDecision) -> Void

        private var lastHintState: FolderVideoSwipeHintState = .idle
        private var isTransitionAnimating: Bool = false

        init(
            enableVerticalSwipe: Bool,
            hasPrevious: Bool,
            hasNext: Bool,
            onHintStateChanged: @escaping (FolderVideoSwipeHintState) -> Void,
            onCommitSwitch: @escaping (FolderVideoSwipeDecision) -> Void
        ) {
            self.enableVerticalSwipe = enableVerticalSwipe
            self.hasPrevious = hasPrevious
            self.hasNext = hasNext
            self.onHintStateChanged = onHintStateChanged
            self.onCommitSwitch = onCommitSwitch
        }

        private func referenceView(for view: UIView) -> UIView {
            // CRITICAL: Never measure pan translation inside `view` itself while `view.transform` is changing,
            // otherwise each frame creates a coordinate feedback loop and causes visible stutter.
            view.superview ?? view.window ?? view
        }

        private func updateHintStateIfNeeded(_ nextState: FolderVideoSwipeHintState) {
            guard nextState != lastHintState else { return }
            lastHintState = nextState
            onHintStateChanged(nextState)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard enableVerticalSwipe,
                  !isTransitionAnimating,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else {
                return false
            }

            let ref = referenceView(for: view)
            let location = pan.location(in: ref)
            let height = ref.bounds.height
            // Keep top bar / status bar and bottom native scrubber bar completely untouched.
            let topExclusion: CGFloat = 72
            let bottomExclusion: CGFloat = 105
            guard location.y > topExclusion && location.y < max(topExclusion + 40, height - bottomExclusion) else {
                return false
            }

            let velocity = pan.velocity(in: ref)
            return abs(velocity.y) > abs(velocity.x) * 1.25 && abs(velocity.y) > 10
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        @objc func handleVerticalPan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let ref = referenceView(for: view)
            let rawY = pan.translation(in: ref).y
            let velocityY = pan.velocity(in: ref).y

            switch pan.state {
            case .began:
                view.layer.removeAllAnimations()
                let offset = FolderVideoSwipeDecision.visualOffset(
                    for: rawY,
                    hasPrevious: hasPrevious,
                    hasNext: hasNext
                )
                view.transform = CGAffineTransform(translationX: 0, y: offset)
                updateHintStateIfNeeded(
                    FolderVideoSwipeDecision.hintState(
                        for: rawY,
                        hasPrevious: hasPrevious,
                        hasNext: hasNext
                    )
                )

            case .changed:
                // Direct GPU-composited transform on UIView -> native 60/120fps with zero SwiftUI re-renders.
                let offset = FolderVideoSwipeDecision.visualOffset(
                    for: rawY,
                    hasPrevious: hasPrevious,
                    hasNext: hasNext
                )
                view.transform = CGAffineTransform(translationX: 0, y: offset)
                updateHintStateIfNeeded(
                    FolderVideoSwipeDecision.hintState(
                        for: rawY,
                        hasPrevious: hasPrevious,
                        hasNext: hasNext
                    )
                )

            case .ended:
                let decision = FolderVideoSwipeDecision.evaluate(
                    translationY: rawY,
                    velocityY: velocityY,
                    hasPrevious: hasPrevious,
                    hasNext: hasNext
                )
                updateHintStateIfNeeded(.idle)

                switch decision {
                case .next, .previous:
                    isTransitionAnimating = true
                    let travelHeight = max(ref.bounds.height, 420)
                    let exitY: CGFloat = (decision == .next) ? -travelHeight * 0.85 : travelHeight * 0.85
                    let enterY: CGFloat = (decision == .next) ? min(travelHeight * 0.24, 150) : -min(travelHeight * 0.24, 150)

                    UIView.animate(
                        withDuration: 0.16,
                        delay: 0,
                        options: [.curveEaseOut, .allowUserInteraction]
                    ) {
                        view.transform = CGAffineTransform(translationX: 0, y: exitY)
                        view.alpha = 0.25
                    } completion: { [weak self] _ in
                        guard let self else { return }
                        self.onCommitSwitch(decision)
                        view.transform = CGAffineTransform(translationX: 0, y: enterY)
                        view.alpha = 0.0
                        UIView.animate(
                            withDuration: 0.26,
                            delay: 0,
                            usingSpringWithDamping: 0.88,
                            initialSpringVelocity: 0.35,
                            options: [.curveEaseOut, .allowUserInteraction]
                        ) {
                            view.transform = .identity
                            view.alpha = 1.0
                        } completion: { [weak self] _ in
                            self?.isTransitionAnimating = false
                        }
                    }

                case .stay:
                    UIView.animate(
                        withDuration: 0.28,
                        delay: 0,
                        usingSpringWithDamping: 0.86,
                        initialSpringVelocity: 0.3,
                        options: [.curveEaseOut, .allowUserInteraction]
                    ) {
                        view.transform = .identity
                        view.alpha = 1.0
                    }
                }

            case .cancelled, .failed:
                updateHintStateIfNeeded(.idle)
                UIView.animate(
                    withDuration: 0.24,
                    delay: 0,
                    usingSpringWithDamping: 0.88,
                    initialSpringVelocity: 0.2,
                    options: [.curveEaseOut, .allowUserInteraction]
                ) {
                    view.transform = .identity
                    view.alpha = 1.0
                }

            default:
                break
            }
        }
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
    @State private var swipeHintState: FolderVideoSwipeHintState = .idle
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

            // Persistent full-bleed native AVPlayerViewController: never torn down between episodes.
            NativeAVPlayerControllerView(
                player: player,
                isAspectFill: isAspectFill,
                enableVerticalSwipe: session.playlist.count > 1,
                hasPrevious: hasPrevious,
                hasNext: hasNext,
                onHintStateChanged: { nextState in
                    let crossedIntoReady =
                        (swipeHintState == .pullingNext && nextState == .readyNext) ||
                        (swipeHintState == .pullingPrevious && nextState == .readyPrevious)
                    if crossedIntoReady {
                        AppHaptics.lightTap()
                    }
                    withAnimation(.easeOut(duration: 0.14)) {
                        swipeHintState = nextState
                    }
                },
                onCommitSwitch: { decision in
                    commitVerticalSwipeSwitch(decision)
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
            if swipeHintState != .idle, let hintText = verticalSwipeHintText {
                VStack {
                    if swipeHintState == .pullingPrevious || swipeHintState == .readyPrevious || swipeHintState == .atFirstEdge {
                        swipeHintPill(text: hintText, systemImage: hasPrevious ? "chevron.down.circle.fill" : "nosign")
                            .padding(.top, isPureFullScreen ? 54 : 84)
                        Spacer()
                    } else {
                        Spacer()
                        swipeHintPill(text: hintText, systemImage: hasNext ? "chevron.up.circle.fill" : "nosign")
                            .padding(.bottom, isPureFullScreen ? 44 : 112)
                    }
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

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

    private var verticalSwipeHintText: String? {
        switch swipeHintState {
        case .idle:
            return nil
        case .pullingNext:
            if hasNext, session.playlist.indices.contains(currentIndex + 1) {
                return "上滑切换下一集：\(session.playlist[currentIndex + 1].fileName)"
            }
            return "已是本目录最后一集"
        case .readyNext:
            if hasNext, session.playlist.indices.contains(currentIndex + 1) {
                return "松手切换下一集：\(session.playlist[currentIndex + 1].fileName)"
            }
            return "已是本目录最后一集"
        case .atLastEdge:
            return "已是本目录最后一集"
        case .pullingPrevious:
            if hasPrevious, session.playlist.indices.contains(currentIndex - 1) {
                return "下滑切换上一集：\(session.playlist[currentIndex - 1].fileName)"
            }
            return "已是本目录第一集"
        case .readyPrevious:
            if hasPrevious, session.playlist.indices.contains(currentIndex - 1) {
                return "松手切换上一集：\(session.playlist[currentIndex - 1].fileName)"
            }
            return "已是本目录第一集"
        case .atFirstEdge:
            return "已是本目录第一集"
        }
    }

    private func swipeHintPill(text: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption)
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.68), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        .padding(.horizontal, 24)
    }

    private func commitVerticalSwipeSwitch(_ decision: FolderVideoSwipeDecision) {
        switch decision {
        case .next:
            guard hasNext else { return }
            AppHaptics.selection()
            persistCurrentPosition()
            swipeHintState = .idle
            currentIndex += 1
        case .previous:
            guard hasPrevious else { return }
            AppHaptics.selection()
            persistCurrentPosition()
            swipeHintState = .idle
            currentIndex -= 1
        case .stay:
            swipeHintState = .idle
        }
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
