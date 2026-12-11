import Darwin
import Foundation

/// Gives free malloc pages back to the system once the app has been quiet
/// after a peak (a sync batch, a closed conversation). The allocator keeps
/// them otherwise, and Activity Monitor keeps showing the peak.
///
/// `notePeak()` restarts a quiet timer; when it runs out the relief runs once
/// on a utility queue. It never runs in the first seconds after launch, and
/// never twice within `minInterval`, so a steady stream of peaks cannot make
/// it loop.
///
/// Design adapted from Nimbra's `src/memory.rs` (https://github.com/nimbra-mail/desktop),
/// Copyright (c) 2026 Luan Gjokaj, MIT License: the 2 s quiet period, the launch grace
/// and the same call. The Swift code is DreaMail's own.
final class MemoryRelief: @unchecked Sendable {
    static let shared = MemoryRelief()

    private let quiet: TimeInterval
    private let minInterval: TimeInterval
    private let launchGrace: TimeInterval
    private let relief: @Sendable () -> Void
    private let queue = DispatchQueue(label: "memory-relief", qos: .utility)
    // shortcut: the grace counts from the first use of `shared` (the first sync flush or
    // closed conversation, right after launch), not from the process start; fine while
    // that first use comes at launch.
    private let launched = ProcessInfo.processInfo.systemUptime
    private let lock = NSLock()
    private var generation = 0
    private var lastRun: TimeInterval?

    init(quiet: TimeInterval = 2, minInterval: TimeInterval = 30, launchGrace: TimeInterval = 10,
         relief: @escaping @Sendable () -> Void = { _ = malloc_zone_pressure_relief(nil, 0) }) {
        self.quiet = quiet
        self.minInterval = minInterval
        self.launchGrace = launchGrace
        self.relief = relief
    }

    /// A peak just ended (or may have). Thread-safe, cheap.
    func notePeak() {
        guard ProcessInfo.processInfo.systemUptime - launched >= launchGrace else { return }
        lock.lock()
        generation += 1
        let mine = generation
        lock.unlock()
        queue.asyncAfter(deadline: .now() + quiet) { [self] in
            lock.lock()
            let now = ProcessInfo.processInfo.systemUptime
            let run = generation == mine && lastRun.map { now - $0 >= minInterval } != false
            if run { lastRun = now }
            lock.unlock()
            if run { relief() }
        }
    }
}
