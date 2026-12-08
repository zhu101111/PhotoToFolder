import AVFoundation
import Foundation
import UIKit

/// Coordinates long-running background execution across all app tabs (downloads, folder sync, album export)
/// using reference-counted sessions so finishing one tab never tears down another tab's keep-alive.
///
/// Key guarantees:
/// 1. When `experimentalKeepAlive == true` and silent audio keep-alive is active, iOS's 30-second
///    `beginBackgroundTask` expiration handler NEVER cancels the running job; instead it renews
///    the safety task while the `.playback` + `.mixWithOthers` silent audio loop keeps the process alive.
/// 2. Pure digital-zero PCM WAV played at `volume = 0.01` produces zero audible sound while remaining
///    non-muted to iOS `mediaserverd`, and `.mixWithOthers` never interrupts music/videos/WeChat voice.
/// 3. Automatically recovers from `AVAudioSession` interruptions (phone calls, Siri, AirPods disconnect)
///    and media-services resets, and completely releases audio + timers the instant the last session ends.
@MainActor
final class BackgroundExecutionManager {
    private let coordinator: BackgroundKeepAliveCoordinator
    private let sessionToken = UUID()

    init(coordinator: BackgroundKeepAliveCoordinator? = nil) {
        self.coordinator = coordinator ?? BackgroundKeepAliveCoordinator.shared
    }

    deinit {
        let token = sessionToken
        let coord = coordinator
        Task { @MainActor in
            coord.endSession(token: token)
        }
    }

    var isKeepAliveActive: Bool {
        coordinator.isKeepAliveAudioActive
    }

    func beginExportSession(
        experimentalKeepAlive: Bool,
        onBackgroundExpiration: @escaping @Sendable () -> Void
    ) {
        coordinator.beginSession(
            token: sessionToken,
            keepAliveRequested: experimentalKeepAlive,
            onBackgroundExpiration: onBackgroundExpiration
        )
    }

    func updateKeepAlive(_ enabled: Bool) {
        coordinator.updateKeepAlive(token: sessionToken, keepAliveRequested: enabled)
    }

    func endExportSession() {
        coordinator.endSession(token: sessionToken)
    }

    /// Pure decision rule for whether a session should be cancelled when `beginBackgroundTask` expires (~30s).
    /// Only cancels if the session did NOT request keep-alive, OR if keep-alive audio failed to stay active.
    nonisolated static func shouldCancelSessionOnBackgroundTaskExpiration(
        keepAliveRequested: Bool,
        isKeepAliveAudioActive: Bool
    ) -> Bool {
        !(keepAliveRequested && isKeepAliveAudioActive)
    }

    /// Generates an in-memory 16-bit mono PCM silent WAV buffer (no external audio asset required).
    nonisolated static func makeSilentWAVData(durationSeconds: Int, sampleRate: Int) -> Data {
        let safeDuration = max(1, durationSeconds)
        let safeSampleRate = max(8000, sampleRate)
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(safeSampleRate * Int(numChannels) * Int(bitsPerSample / 8))
        let blockAlign = UInt16(numChannels * (bitsPerSample / 8))
        let dataByteCount = UInt32(safeSampleRate * safeDuration * Int(blockAlign))
        let chunkSize = UInt32(36) + dataByteCount

        var data = Data()
        data.reserveCapacity(Int(44 + dataByteCount))

        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        data.appendLittleEndian(chunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        data.appendLittleEndian(UInt32(16))               // PCM subchunk size
        data.appendLittleEndian(UInt16(1))                // AudioFormat = PCM
        data.appendLittleEndian(numChannels)
        data.appendLittleEndian(UInt32(safeSampleRate))
        data.appendLittleEndian(byteRate)
        data.appendLittleEndian(blockAlign)
        data.appendLittleEndian(bitsPerSample)
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        data.appendLittleEndian(dataByteCount)
        data.append(Data(count: Int(dataByteCount)))

        return data
    }
}

@MainActor
final class BackgroundKeepAliveCoordinator {
    static let shared = BackgroundKeepAliveCoordinator()

    struct SessionEntry {
        var keepAliveRequested: Bool
        var onBackgroundExpiration: @Sendable () -> Void
    }

    private var activeSessions: [UUID: SessionEntry] = [:]
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var audioPlayer: AVAudioPlayer?
    private var heartbeatTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private(set) var isKeepAliveAudioActive: Bool = false

    /// Test seam: when false, skips real AVAudioSession/UIApplication side effects for deterministic unit tests.
    private let enableSystemIntegration: Bool
    private var simulatedAudioAvailable: Bool = true

    init(enableSystemIntegration: Bool = true) {
        self.enableSystemIntegration = enableSystemIntegration
        if enableSystemIntegration {
            registerObservers()
        }
    }

    deinit {
        heartbeatTimer?.invalidate()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var activeSessionCount: Int {
        activeSessions.count
    }

    var anySessionRequestsKeepAlive: Bool {
        activeSessions.values.contains { $0.keepAliveRequested }
    }

    func beginSession(
        token: UUID,
        keepAliveRequested: Bool,
        onBackgroundExpiration: @escaping @Sendable () -> Void
    ) {
        activeSessions[token] = SessionEntry(
            keepAliveRequested: keepAliveRequested,
            onBackgroundExpiration: onBackgroundExpiration
        )

        if enableSystemIntegration {
            UIApplication.shared.isIdleTimerDisabled = true
        }

        // Start silent audio keep-alive FIRST so `isKeepAliveAudioActive` is already true before
        // arming any background task assertion.
        if anySessionRequestsKeepAlive {
            startSilentAudioKeepAliveIfNeeded()
            startHeartbeatTimerIfNeeded()
        } else {
            stopHeartbeatTimer()
            stopSilentAudioKeepAlive()
        }

        armBackgroundTaskIfNeeded()
    }

    func updateKeepAlive(token: UUID, keepAliveRequested: Bool) {
        guard var existing = activeSessions[token] else { return }
        existing.keepAliveRequested = keepAliveRequested
        activeSessions[token] = existing

        if anySessionRequestsKeepAlive {
            startSilentAudioKeepAliveIfNeeded()
            startHeartbeatTimerIfNeeded()
        } else {
            stopHeartbeatTimer()
            stopSilentAudioKeepAlive()
        }
    }

    func endSession(token: UUID) {
        activeSessions.removeValue(forKey: token)

        if activeSessions.isEmpty {
            if enableSystemIntegration {
                UIApplication.shared.isIdleTimerDisabled = false
            }
            stopHeartbeatTimer()
            stopSilentAudioKeepAlive()
            endBackgroundTaskOnly()
            return
        }

        if !anySessionRequestsKeepAlive {
            stopHeartbeatTimer()
            stopSilentAudioKeepAlive()
        }
    }

    /// Exposed for unit testing expiration handling deterministically.
    func handleBackgroundTaskExpired(simulatedAudioStillActive: Bool? = nil) {
        if let simulatedAudioStillActive {
            simulatedAudioAvailable = simulatedAudioStillActive
            isKeepAliveAudioActive = simulatedAudioStillActive && anySessionRequestsKeepAlive
        }

        // Refresh audio playback check before deciding whether any session truly timed out.
        if anySessionRequestsKeepAlive {
            ensureSilentAudioPlayingIfNeeded()
        }

        let audioAlive = isKeepAliveAudioActive
        var callbacksToFire: [@Sendable () -> Void] = []
        for entry in activeSessions.values {
            if BackgroundExecutionManager.shouldCancelSessionOnBackgroundTaskExpiration(
                keepAliveRequested: entry.keepAliveRequested,
                isKeepAliveAudioActive: audioAlive
            ) {
                callbacksToFire.append(entry.onBackgroundExpiration)
            }
        }

        endBackgroundTaskOnly()

        for callback in callbacksToFire {
            callback()
        }

        // If keep-alive audio is actively holding the process alive, smoothly re-arm a fresh safety
        // background task so the system always has a valid assertion if audio is later interrupted.
        if audioAlive && !activeSessions.isEmpty {
            armBackgroundTaskIfNeeded()
        }
    }

    func setSimulatedAudioAvailableForTesting(_ available: Bool) {
        simulatedAudioAvailable = available
    }

    // MARK: - System Background Task

    private func armBackgroundTaskIfNeeded() {
        guard enableSystemIntegration, !activeSessions.isEmpty else { return }
        guard backgroundTaskID == .invalid else { return }

        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "MediaBoxBackgroundTransfer") { [weak self] in
            Task { @MainActor in
                self?.handleBackgroundTaskExpired()
            }
        }
    }

    private func endBackgroundTaskOnly() {
        guard enableSystemIntegration else { return }
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    // MARK: - Silent Audio Keep-Alive (Zero Audible Output, MixWithOthers)

    private func startSilentAudioKeepAliveIfNeeded() {
        guard enableSystemIntegration else {
            isKeepAliveAudioActive = simulatedAudioAvailable
            return
        }
        if isKeepAliveAudioActive, let player = audioPlayer, player.isPlaying {
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let player: AVAudioPlayer
            if let existing = audioPlayer {
                player = existing
            } else {
                let wavData = BackgroundExecutionManager.makeSilentWAVData(durationSeconds: 2, sampleRate: 8000)
                player = try AVAudioPlayer(data: wavData)
                player.numberOfLoops = -1
                // Non-zero volume on a pure digital-zero PCM track remains 100% silent while
                // preventing iOS mediaserverd from dropping the background assertion as muted.
                player.volume = 0.01
                player.prepareToPlay()
                audioPlayer = player
            }

            if player.play() {
                isKeepAliveAudioActive = true
            } else {
                stopSilentAudioKeepAlive()
            }
        } catch {
            stopSilentAudioKeepAlive()
        }
    }

    private func ensureSilentAudioPlayingIfNeeded() {
        guard anySessionRequestsKeepAlive else { return }
        guard enableSystemIntegration else {
            isKeepAliveAudioActive = simulatedAudioAvailable
            return
        }
        if let player = audioPlayer, player.isPlaying {
            isKeepAliveAudioActive = true
            return
        }
        // Attempt immediate recovery (e.g. after audio interruption or route change).
        audioPlayer?.stop()
        audioPlayer = nil
        isKeepAliveAudioActive = false
        startSilentAudioKeepAliveIfNeeded()
    }

    private func stopSilentAudioKeepAlive() {
        guard enableSystemIntegration else {
            isKeepAliveAudioActive = false
            return
        }
        audioPlayer?.stop()
        audioPlayer = nil
        if isKeepAliveAudioActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            isKeepAliveAudioActive = false
        }
    }

    // MARK: - Heartbeat & Audio Interruption Recovery

    private func startHeartbeatTimerIfNeeded() {
        guard enableSystemIntegration, heartbeatTimer == nil else { return }
        let timer = Timer(timeInterval: 20.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.onHeartbeatTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }

    private func stopHeartbeatTimer() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    private func onHeartbeatTick() {
        guard !activeSessions.isEmpty, anySessionRequestsKeepAlive else {
            stopHeartbeatTimer()
            return
        }
        ensureSilentAudioPlayingIfNeeded()
        if backgroundTaskID == .invalid {
            armBackgroundTaskIfNeeded()
        }
    }

    private func registerObservers() {
        let center = NotificationCenter.default

        let interruptionObs = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor in
                guard let self, self.anySessionRequestsKeepAlive else { return }
                if let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw), type == .ended {
                    self.ensureSilentAudioPlayingIfNeeded()
                }
            }
        }

        let routeObs = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.anySessionRequestsKeepAlive else { return }
                self.ensureSilentAudioPlayingIfNeeded()
            }
        }

        let resetObs = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.anySessionRequestsKeepAlive else { return }
                self.audioPlayer = nil
                self.isKeepAliveAudioActive = false
                self.startSilentAudioKeepAliveIfNeeded()
            }
        }

        let bgObs = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.activeSessions.isEmpty else { return }
                if self.anySessionRequestsKeepAlive {
                    self.ensureSilentAudioPlayingIfNeeded()
                }
                self.armBackgroundTaskIfNeeded()
            }
        }

        observers = [interruptionObs, routeObs, resetObs, bgObs]
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { bytes in
            append(contentsOf: bytes)
        }
    }
}
