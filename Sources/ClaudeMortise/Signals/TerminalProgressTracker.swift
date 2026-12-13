import Foundation

@MainActor
public final class TerminalProgressTracker {
  public struct Timing: Sendable {
    public let throttle: Duration
    public let idleCheck: Duration
    public let staleAfter: Duration

    public init(
      throttle: Duration = .milliseconds(50),
      idleCheck: Duration = .seconds(1),
      staleAfter: Duration = .seconds(15)
    ) {
      self.throttle = throttle
      self.idleCheck = idleCheck
      self.staleAfter = staleAfter
    }
  }

  public private(set) var current: TerminalProgressReport?
  public var onChange: (() -> Void)?

  private let clock: any Clock<Duration>
  private let timing: Timing
  private var pending: TerminalProgressReport?
  private var reportCount = 0
  private var flushTask: Task<Void, Never>?
  private var staleTask: Task<Void, Never>?

  var isFlushIdleForTesting: Bool { flushTask == nil }

  public init(clock: any Clock<Duration>, timing: Timing = Timing()) {
    self.clock = clock
    self.timing = timing
  }

  isolated deinit {
    stop()
  }

  public func ingest(_ report: TerminalProgressReport) {
    guard report.state != .remove else {
      clear()
      return
    }

    reportCount &+= 1
    startStaleWatchIfNeeded()
    guard report != current else {
      pending = nil
      return
    }

    pending = report
    applyNowThenThrottle()
  }

  public func stop() {
    flushTask?.cancel()
    flushTask = nil
    staleTask?.cancel()
    staleTask = nil
    pending = nil
  }

  private func applyNowThenThrottle() {
    guard flushTask == nil else { return }

    applyPending()
    flushTask = Task { @MainActor [weak self, clock, timing] in
      try? await clock.sleep(for: timing.throttle)
      guard !Task.isCancelled, let self else { return }

      self.flushTask = nil
      guard self.pending != nil else { return }

      self.applyNowThenThrottle()
    }
  }

  private func startStaleWatchIfNeeded() {
    guard staleTask == nil else { return }

    let startCount = reportCount
    staleTask = Task { @MainActor [weak self, clock, timing] in
      var lastSeenCount = startCount
      var idleElapsed: Duration = .zero
      while !Task.isCancelled {
        try? await clock.sleep(for: timing.idleCheck)
        guard !Task.isCancelled, let self else { return }

        if self.reportCount != lastSeenCount {
          lastSeenCount = self.reportCount
          idleElapsed = .zero
          continue
        }

        idleElapsed += timing.idleCheck

        if idleElapsed >= timing.staleAfter {
          self.clear()
          return
        }
      }
    }
  }

  private func applyPending() {
    guard let pending else { return }

    self.pending = nil
    guard pending != current else { return }

    current = pending
    onChange?()
  }

  private func clear() {
    stop()
    guard current != nil else { return }

    current = nil
    onChange?()
  }
}
