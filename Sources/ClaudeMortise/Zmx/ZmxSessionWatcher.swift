import ConcurrencyExtras
import Darwin
import Dependencies
import Foundation

nonisolated private let watcherLogger = MortiseLogger("ZmxSessionWatcher")

@MainActor
public protocol ZmxSessionWatching: AnyObject {
  func start()
  func stop()
}

@MainActor
final class ZmxSessionWatcher: ZmxSessionWatching {
  nonisolated struct Tuning: Sendable {
    var maxConnectAttempts: Int
    var baseBackoffMilliseconds: UInt32
    var maxBackoffMilliseconds: UInt32
    var minHealthyConnectionMilliseconds: UInt64

    static let live = Tuning(
      maxConnectAttempts: 6,
      baseBackoffMilliseconds: 200,
      maxBackoffMilliseconds: 5000,
      minHealthyConnectionMilliseconds: 1000
    )
  }

  nonisolated static let readChunkSize = 64 * 1024

  private let socketPath: String
  private let tuning: Tuning
  private let onSequences: @Sendable ([ZmxOSCSequence]) -> Void
  private let onReaderFinished: (@Sendable () -> Void)?
  private let stopped = LockIsolated(false)
  private let activeSocket = LockIsolated<Int32?>(nil)
  private var thread: Thread?

  init(
    socketPath: String,
    tuning: Tuning = .live,
    onReaderFinished: (@Sendable () -> Void)? = nil,
    onSequences: @escaping @Sendable ([ZmxOSCSequence]) -> Void
  ) {
    self.socketPath = socketPath
    self.tuning = tuning
    self.onReaderFinished = onReaderFinished
    self.onSequences = onSequences
  }

  func start() {
    guard !stopped.value else {
      watcherLogger.debug("Ignoring start() on a stopped zmx watcher; create a new instance to restart")
      return
    }

    guard thread == nil else { return }

    let stopped = self.stopped
    let activeSocket = self.activeSocket
    let socketPath = self.socketPath
    let tuning = self.tuning
    let onSequences = self.onSequences
    let onReaderFinished = self.onReaderFinished

    let thread = Thread {
      Self.run(
        socketPath: socketPath,
        tuning: tuning,
        stopped: stopped,
        activeSocket: activeSocket,
        onSequences: onSequences,
        onReaderFinished: onReaderFinished
      )
    }
    thread.name = "claude-mortise.zmx-watcher"
    self.thread = thread
    thread.start()
  }

  func stop() {
    stopped.setValue(true)
    activeSocket.withValue { active in
      guard let socketFD = active else { return }

      _ = shutdown(socketFD, SHUT_RDWR)
    }
    thread = nil
  }

  isolated deinit {
    guard !stopped.value else { return }

    stop()
  }

  private enum CycleOutcome {
    case progressed
    case cleanEnd
    case failed
  }

  private nonisolated static func run(  // swiftlint:disable:this function_parameter_count
    socketPath: String,
    tuning: Tuning,
    stopped: LockIsolated<Bool>,
    activeSocket: LockIsolated<Int32?>,
    onSequences: @Sendable ([ZmxOSCSequence]) -> Void,
    onReaderFinished: (@Sendable () -> Void)?
  ) {
    defer { onReaderFinished?() }

    var attempt = 0
    var lastConnectErrno: Int32 = 0
    while !stopped.value {
      guard let socketFD = connect(to: socketPath, lastConnectErrno: &lastConnectErrno) else {
        guard
          advanceFailureBudget(
            attempt: &attempt, socketPath: socketPath, tuning: tuning, stopped: stopped,
            lastConnectErrno: lastConnectErrno)
        else { return }

        continue
      }

      lastConnectErrno = 0
      let isStillWanted = activeSocket.withValue { active -> Bool in
        guard !stopped.value else { return false }

        active = socketFD
        return true
      }
      guard isStillWanted else {
        close(socketFD)
        return
      }

      subscribeToOutput(socketFD)
      let outcome = readUntilClosed(
        socketFD: socketFD,
        tuning: tuning,
        stopped: stopped,
        onSequences: onSequences
      )
      activeSocket.setValue(nil)
      close(socketFD)
      if stopped.value { return }

      switch outcome {
      case .progressed, .cleanEnd:
        attempt = 0
        sleepInterruptibly(tuning.baseBackoffMilliseconds, stopped: stopped)

      case .failed:
        guard
          advanceFailureBudget(
            attempt: &attempt, socketPath: socketPath, tuning: tuning, stopped: stopped,
            lastConnectErrno: lastConnectErrno)
        else { return }
      }
    }
  }

  private nonisolated static func advanceFailureBudget(
    attempt: inout Int,
    socketPath: String,
    tuning: Tuning,
    stopped: LockIsolated<Bool>,
    lastConnectErrno: Int32
  ) -> Bool {
    attempt += 1

    guard attempt < tuning.maxConnectAttempts else {
      let session = URL(fileURLWithPath: socketPath).lastPathComponent
      let cause = lastConnectErrno == 0 ? "" : " (last connect errno \(lastConnectErrno))"
      watcherLogger.warning("Stopped watching \(session) after \(attempt) failed cycles\(cause)")
      return false
    }

    sleepInterruptibly(backoffMilliseconds(attempt, tuning: tuning), stopped: stopped)
    return true
  }

  private nonisolated static func connect(to path: String, lastConnectErrno: inout Int32) -> Int32? {
    let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
    guard socketFD >= 0 else {
      lastConnectErrno = errno
      return nil
    }

    setCloseOnExec(socketFD)
    var noSIGPIPE: Int32 = 1
    _ = setsockopt(
      socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSIGPIPE, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)

    let pathBytes = path.utf8CString
    guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
      watcherLogger.warning("Socket path too long: \(path)")
      close(socketFD)
      return nil
    }

    _ = withUnsafeMutablePointer(to: &addr.sun_path) { sunPath in
      pathBytes.withUnsafeBufferPointer { buffer in
        memcpy(sunPath, buffer.baseAddress!, buffer.count)
      }
    }

    let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
    let result = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
        Darwin.connect(socketFD, sockaddrPtr, addrLen)
      }
    }

    guard result == 0 else {
      lastConnectErrno = errno
      close(socketFD)
      return nil
    }

    return socketFD
  }

  private nonisolated static func subscribeToOutput(_ socketFD: Int32) {
    let request = ZmxIPCFrame.tailRequest.encoded
    let written = request.withUnsafeBytes { raw in
      Darwin.write(socketFD, raw.baseAddress, raw.count)
    }

    guard written != request.count else { return }

    watcherLogger.debug("zmx tail request on fd \(socketFD) wrote \(written) of \(request.count) bytes; errno \(errno)")
  }

  private nonisolated static func readUntilClosed(
    socketFD: Int32,
    tuning: Tuning,
    stopped: LockIsolated<Bool>,
    onSequences: @Sendable ([ZmxOSCSequence]) -> Void
  ) -> CycleOutcome {
    var decoder = ZmxIPCFrameDecoder()
    var scanner = ZmxOSCScanner()
    var buffer = [UInt8](repeating: 0, count: readChunkSize)
    var deliveredFrame = false
    let startedAt = DispatchTime.now().uptimeNanoseconds
    while !stopped.value {
      let bytesRead = buffer.withUnsafeMutableBytes { raw in
        Darwin.read(socketFD, raw.baseAddress, raw.count)
      }

      if bytesRead < 0 {
        if errno == EINTR { continue }
        watcherLogger.warning("zmx watcher read error on fd \(socketFD): errno \(errno)")
        return .failed
      }

      if bytesRead == 0 {
        if deliveredFrame { return .progressed }
        let elapsed = DispatchTime.now().uptimeNanoseconds &- startedAt
        return elapsed >= tuning.minHealthyConnectionMilliseconds &* 1_000_000 ? .cleanEnd : .failed
      }

      let chunk = Array(buffer[0..<bytesRead])

      let frames: [ZmxIPCFrame]
      do {
        frames = try decoder.decode(chunk)
      } catch {
        watcherLogger.warning("Dropping desynced zmx stream on fd \(socketFD): \(error)")
        return .failed
      }

      if !frames.isEmpty { deliveredFrame = true }

      var sequences: [ZmxOSCSequence] = []
      for frame in frames where frame.tag == ZmxIPCTag.output {
        sequences.append(contentsOf: scanner.scan(frame.payload).filter(TerminalSignal.isSignal))
      }

      guard !sequences.isEmpty else { continue }

      onSequences(sequences)
    }

    return .cleanEnd
  }

  private nonisolated static func setCloseOnExec(_ socketFD: Int32) {
    let flags = fcntl(socketFD, F_GETFD)
    guard flags != -1 else { return }

    _ = fcntl(socketFD, F_SETFD, flags | FD_CLOEXEC)
  }

  nonisolated static func backoffMilliseconds(_ attempt: Int, tuning: Tuning = .live) -> UInt32 {
    let shift = min(attempt - 1, 5)
    let scaled = tuning.baseBackoffMilliseconds &* (UInt32(1) << UInt32(shift))
    return min(scaled, tuning.maxBackoffMilliseconds)
  }

  private nonisolated static func sleepInterruptibly(
    _ milliseconds: UInt32,
    stopped: LockIsolated<Bool>
  ) {
    var remaining = milliseconds
    while remaining > 0, !stopped.value {
      let step = min(UInt32(50), remaining)
      usleep(step &* 1000)
      remaining -= step
    }
  }
}

@MainActor
final class InertZmxSessionWatcher: ZmxSessionWatching {
  func start() {}
  func stop() {}
}

public nonisolated struct ZmxSessionWatcherClient: Sendable {
  public typealias MakeWatcher =
    @MainActor @Sendable (
      _ socketPath: String,
      _ onSequences: @escaping @Sendable ([ZmxOSCSequence]) -> Void
    ) -> ZmxSessionWatching

  public var makeWatcher: MakeWatcher

  public init(makeWatcher: @escaping MakeWatcher) {
    self.makeWatcher = makeWatcher
  }
}

nonisolated extension ZmxSessionWatcherClient: DependencyKey {
  public nonisolated static let liveValue = ZmxSessionWatcherClient { socketPath, onSequences in
    @Dependency(\.zmxClient) var zmxClient
    guard zmxClient.executableURL() != nil else { return InertZmxSessionWatcher() }

    return ZmxSessionWatcher(socketPath: socketPath, onSequences: onSequences)
  }

  public nonisolated static let testValue = ZmxSessionWatcherClient { _, _ in
    InertZmxSessionWatcher()
  }
}

extension DependencyValues {
  public nonisolated var zmxSessionWatcherClient: ZmxSessionWatcherClient {
    get { self[ZmxSessionWatcherClient.self] }
    set { self[ZmxSessionWatcherClient.self] = newValue }
  }
}

@MainActor
public final class ZmxSessionWatcherRegistry {
  public var onOSCSequence: ((UUID, ZmxOSCSequence) -> Void)?

  private var watchers: [UUID: any ZmxSessionWatching] = [:]
  private let socketDirectory: String
  private let client: ZmxSessionWatcherClient

  public init(socketDirectory: String = ZmxSocketBudget.socketDir()) {
    @Dependency(\.zmxSessionWatcherClient) var client
    self.client = client
    self.socketDirectory = socketDirectory
  }

  public var watchedSurfaceIDs: Set<UUID> { Set(watchers.keys) }

  public func reconcile(surfaceIDs: Set<UUID>) {
    for surfaceID in watchers.keys where !surfaceIDs.contains(surfaceID) {
      watchers.removeValue(forKey: surfaceID)?.stop()
    }

    for surfaceID in surfaceIDs where watchers[surfaceID] == nil {
      startWatcher(for: surfaceID)
    }
  }

  public func restart(surfaceID: UUID) {
    watchers.removeValue(forKey: surfaceID)?.stop()
    startWatcher(for: surfaceID)
  }

  public func stopAll() {
    for watcher in watchers.values { watcher.stop() }
    watchers.removeAll()
  }

  isolated deinit { stopAll() }

  private func startWatcher(for surfaceID: UUID) {
    let socketPath = "\(socketDirectory)/\(ZmxSessionID.make(surfaceID: surfaceID))"
    let deliverOnMainActor: @Sendable ([ZmxOSCSequence]) -> Void = { [weak self] sequences in
      Task { @MainActor [weak self] in
        for sequence in sequences {
          self?.deliver(surfaceID: surfaceID, sequence: sequence)
        }
      }
    }

    let watcher = client.makeWatcher(socketPath, deliverOnMainActor)
    watchers[surfaceID] = watcher
    watcher.start()
  }

  private func deliver(surfaceID: UUID, sequence: ZmxOSCSequence) {
    guard let onOSCSequence else {
      watcherLogger.debug("OSC \(sequence.code) from \(surfaceID) dropped: no sink installed")
      return
    }

    onOSCSequence(surfaceID, sequence)
  }
}
