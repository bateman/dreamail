import XCTest

final class MemoryReliefTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    /// Polls instead of a fixed sleep, so a slow runner cannot fail it.
    private func waitFor(_ counter: Counter, toReach n: Int) {
        let deadline = Date().addingTimeInterval(5)
        while counter.value < n, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertEqual(counter.value, n)
    }

    func testBurstOfPeaksRunsReliefOnceAfterQuiet() {
        let counter = Counter()
        let relief = MemoryRelief(quiet: 0.2, minInterval: 60, launchGrace: 0) { counter.bump() }
        for _ in 0..<5 { relief.notePeak() }
        XCTAssertEqual(counter.value, 0, "not before the quiet period")
        waitFor(counter, toReach: 1)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(counter.value, 1, "the burst runs it once")
    }

    func testMinIntervalStopsASecondRun() {
        let counter = Counter()
        let relief = MemoryRelief(quiet: 0.05, minInterval: 60, launchGrace: 0) { counter.bump() }
        relief.notePeak()
        waitFor(counter, toReach: 1)
        relief.notePeak()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(counter.value, 1, "a second peak within minInterval does not run it")
    }

    func testNothingRunsDuringTheLaunchGrace() {
        let counter = Counter()
        let relief = MemoryRelief(quiet: 0.05, minInterval: 0, launchGrace: 3600) { counter.bump() }
        relief.notePeak()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(counter.value, 0)
    }
}
