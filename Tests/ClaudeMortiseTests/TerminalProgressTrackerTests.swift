import Clocks
import ConcurrencyExtras
import Testing

@testable import ClaudeMortise

// Serialized: each test drives a TestClock with two concurrent sleepers (flush and stale watch);
// parallel execution can race `advance` before a task suspends and flake.
@MainActor
@Suite(.serialized)
struct TerminalProgressTrackerTests {
  private func settleThenAdvance(_ clock: TestClock<Duration>, by duration: Duration) async {
    await Task.megaYield()
    await clock.advance(by: duration)
  }

  private func settleThenAdvance(
    _ clock: TestClock<Duration>,
    by duration: Duration,
    until condition: () -> Bool
  ) async {
    for _ in 0..<50 where !condition() {
      await settleThenAdvance(clock, by: duration)
    }
  }

  private func makeTracker(
    _ clock: TestClock<Duration>,
    idleCheck: Duration = .milliseconds(50),
    staleAfter: Duration = .seconds(15)
  ) -> TerminalProgressTracker {
    TerminalProgressTracker(
      clock: clock,
      timing: .init(throttle: .milliseconds(50), idleCheck: idleCheck, staleAfter: staleAfter)
    )
  }

  @Test func coalescesBurstOfReports() async {
    let clock = TestClock()
    let tracker = makeTracker(clock)
    var changes = 0
    tracker.onChange = { changes += 1 }

    tracker.ingest(.init(state: .set, value: 10))
    tracker.ingest(.init(state: .set, value: 20))
    tracker.ingest(.init(state: .set, value: 50))
    #expect(tracker.current?.value == 10)
    #expect(changes == 1)

    await settleThenAdvance(clock, by: .milliseconds(50)) { tracker.current?.value == 50 }
    #expect(tracker.current?.value == 50)
    #expect(changes == 2)
  }

  @Test func staleProgressClearsAfterTimeout() async {
    let clock = TestClock()
    let tracker = makeTracker(clock, staleAfter: .milliseconds(200))
    var changes = 0
    tracker.onChange = { changes += 1 }

    tracker.ingest(.init(state: .indeterminate))
    #expect(tracker.current?.state == .indeterminate)

    await settleThenAdvance(clock, by: .milliseconds(200)) { tracker.current == nil }
    #expect(tracker.current == nil)
    #expect(changes == 2)
  }

  @Test func continuedReportsKeepProgressAlivePastStaleWindow() async {
    let clock = TestClock()
    let tracker = makeTracker(clock, staleAfter: .milliseconds(100))

    tracker.ingest(.init(state: .indeterminate))
    for _ in 0..<6 {
      tracker.ingest(.init(state: .indeterminate))
      await settleThenAdvance(clock, by: .milliseconds(50))
    }

    #expect(tracker.current?.state == .indeterminate)
  }

  @Test func restartsAfterStaleRemoval() async {
    let clock = TestClock()
    // Coarse idle with a wide window: teardown needs only 15 wakes, so the loop below converges
    // even when a starved tick lands a single wake, and the re-arm ticks after it can't accrue a
    // second stale removal.
    let tracker = makeTracker(clock, idleCheck: .seconds(1), staleAfter: .seconds(15))

    tracker.ingest(.init(state: .indeterminate))
    await settleThenAdvance(clock, by: .seconds(1)) { tracker.current == nil }
    #expect(tracker.current == nil)

    tracker.ingest(.init(state: .set, value: 30))
    #expect(tracker.current?.value == 30)
    tracker.ingest(.init(state: .set, value: 60))
    await settleThenAdvance(clock, by: .milliseconds(50)) { tracker.current?.value == 60 }
    #expect(tracker.current?.value == 60)
  }

  @Test func determinateValuePaintsPromptlyAfterIdlePeriod() async {
    let clock = TestClock()
    let tracker = makeTracker(clock)

    tracker.ingest(.init(state: .set, value: 10))
    #expect(tracker.current?.value == 10)

    // Drain the in-flight flush first so the leading-edge gate is open; the short ticks keep the
    // loop's whole budget below the stale window, so a stale removal can never open the gate instead.
    await settleThenAdvance(clock, by: .milliseconds(50)) { tracker.isFlushIdleForTesting }
    #expect(tracker.current?.value == 10)
    tracker.ingest(.init(state: .set, value: 80))
    #expect(tracker.current?.value == 80)
  }

  @Test func identicalReportsNeverReapply() async {
    let clock = TestClock()
    let tracker = makeTracker(clock)
    var changes = 0
    tracker.onChange = { changes += 1 }

    tracker.ingest(.init(state: .indeterminate))
    #expect(changes == 1)

    for _ in 0..<10 {
      tracker.ingest(.init(state: .indeterminate))
      await settleThenAdvance(clock, by: .milliseconds(50))
    }

    #expect(changes == 1)
    #expect(tracker.current?.state == .indeterminate)
  }

  @Test func aReportMatchingTheShownOneCancelsAnOlderPendingOne() async {
    let clock = TestClock()
    let tracker = makeTracker(clock)
    var changes = 0
    tracker.onChange = { changes += 1 }

    tracker.ingest(.init(state: .set, value: 50))
    tracker.ingest(.init(state: .indeterminate))
    tracker.ingest(.init(state: .set, value: 50))
    await settleThenAdvance(clock, by: .milliseconds(50)) { tracker.isFlushIdleForTesting }

    #expect(tracker.current == .init(state: .set, value: 50))
    #expect(changes == 1)
  }

  @Test func removeWinsOverUnappliedTrailingValue() {
    let tracker = makeTracker(TestClock())
    var seen: [TerminalProgressReport?] = []
    tracker.onChange = { seen.append(tracker.current) }

    tracker.ingest(.init(state: .set, value: 50))
    tracker.ingest(.init(state: .set, value: 100))
    tracker.ingest(.init(state: .remove))

    #expect(tracker.current == nil)
    #expect(seen == [.init(state: .set, value: 50), nil])
  }

  @Test func removeRacingRescheduleKeepsFlushHealthy() async {
    let clock = TestClock()
    let tracker = makeTracker(clock)
    var applied: [Int?] = []
    tracker.onChange = {
      if let current = tracker.current { applied.append(current.value) }
    }

    tracker.ingest(.init(state: .set, value: 50))
    tracker.ingest(.init(state: .set, value: 80))
    tracker.ingest(.init(state: .remove))
    tracker.ingest(.init(state: .set, value: 30))
    tracker.ingest(.init(state: .set, value: 90))

    await Task.megaYield()
    #expect(applied == [50, 30], "A cancelled flush resuming must not clobber the new run's flush handle")

    await settleThenAdvance(clock, by: .milliseconds(50)) { tracker.current?.value == 90 }
    #expect(tracker.current?.value == 90)
    #expect(applied == [50, 30, 90])
  }

  @Test func removeClearsImmediately() {
    let tracker = makeTracker(TestClock())
    var changes = 0
    tracker.onChange = { changes += 1 }

    tracker.ingest(.init(state: .set, value: 42))
    #expect(tracker.current?.value == 42)

    tracker.ingest(.init(state: .remove))
    #expect(tracker.current == nil)
    #expect(changes == 2)
  }

  @Test func removeWithNothingShownStaysQuiet() {
    let tracker = makeTracker(TestClock())
    var changes = 0
    tracker.onChange = { changes += 1 }

    tracker.ingest(.init(state: .remove))

    #expect(changes == 0)
  }
}
