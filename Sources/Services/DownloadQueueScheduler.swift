import Foundation

/// Pure FIFO multi-task scheduler supporting dynamic enqueueing while downloads are active,
/// bounded concurrency (`1...3`), single-task cancellation, and priority bump-to-front.
struct DownloadQueueScheduler: Equatable, Sendable {
    private(set) var pendingIds: [UUID] = []
    private(set) var activeIds: Set<UUID> = []

    var hasWork: Bool {
        !activeIds.isEmpty || !pendingIds.isEmpty
    }

    var activeCount: Int {
        activeIds.count
    }

    var queuedCount: Int {
        pendingIds.count
    }

    /// Appends new task IDs in FIFO order, ignoring IDs already active or pending.
    mutating func enqueue(_ ids: [UUID]) {
        for id in ids {
            if !activeIds.contains(id) && !pendingIds.contains(id) {
                pendingIds.append(id)
            }
        }
    }

    /// Promotes as many pending tasks as available concurrency slots allow.
    mutating func dequeueNextBatch(maxConcurrent: Int) -> [UUID] {
        let limit = min(
            DownloadOptions.supportedConcurrencyRange.upperBound,
            max(DownloadOptions.supportedConcurrencyRange.lowerBound, maxConcurrent)
        )
        var started: [UUID] = []
        while activeIds.count < limit && !pendingIds.isEmpty {
            let next = pendingIds.removeFirst()
            activeIds.insert(next)
            started.append(next)
        }
        return started
    }

    /// Marks a running task as finished (completed, failed, or cancelled) to free its slot.
    mutating func markFinished(_ id: UUID) {
        activeIds.remove(id)
        pendingIds.removeAll { $0 == id }
    }

    /// Removes a waiting task from the pending queue without affecting active downloads.
    @discardableResult
    mutating func removeQueued(_ id: UUID) -> Bool {
        guard let idx = pendingIds.firstIndex(of: id) else { return false }
        pendingIds.remove(at: idx)
        return true
    }

    /// Moves a waiting task to the very front of the pending queue so it starts next.
    @discardableResult
    mutating func moveToFront(_ id: UUID) -> Bool {
        guard let idx = pendingIds.firstIndex(of: id), idx > 0 else { return false }
        pendingIds.remove(at: idx)
        pendingIds.insert(id, at: 0)
        return true
    }

    /// Returns 1-based queue position for a waiting task, or nil if active/absent.
    func queuePosition(of id: UUID) -> Int? {
        guard let idx = pendingIds.firstIndex(of: id) else { return nil }
        return idx + 1
    }

    /// Drains all waiting tasks (e.g. when the user taps Stop All) and returns their IDs.
    mutating func clearPending() -> [UUID] {
        let drained = pendingIds
        pendingIds.removeAll()
        return drained
    }
}
