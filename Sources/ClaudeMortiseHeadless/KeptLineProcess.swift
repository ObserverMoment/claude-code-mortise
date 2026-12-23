import ClaudeMortise
import Foundation

nonisolated private let keptProcessLogger = MortiseLogger("KeptHeadlessProcess")

nonisolated enum KeptLineProcess {
  static func startOrJoin(_ launch: LineProcessLaunch, in folder: KeptSessionFolder) throws -> LineProcess {
    try folder.claim(for: ProcessInfo.processInfo.processIdentifier)

    let joinsARunningSession = folder.holdsARunningSession && !folder.mayHoldHalfALine
    let launchID = (joinsARunningSession ? folder.newestLaunchID : nil) ?? UUID().uuidString
    if !joinsARunningSession {
      folder.stopTheSessionItHolds()
      try folder.emptyForANewSession(startedBy: launchID)
    }

    let logGrowth = KeptLogGrowth.looks(at: folder)
    let launcher =
      joinsARunningSession ? nil : try startDetached(launch, as: launchID) { logGrowth.askForALook.yield() }
    let log = KeptLog(folder: folder, launcherHasEnded: { launcher.map { !$0.isRunning } ?? false })
    let inbox = KeptInbox(folder: folder, launchID: launchID)

    return LineProcess(
      output: log.outputs(lookingOn: logGrowth.timesToLook, joinsARunningSession: joinsARunningSession),
      write: { inbox.write($0) },
      closeInput: { folder.stopTheSession(startedBy: launchID) },
      terminate: { folder.stopTheSession(startedBy: launchID) },
      joinedARunningSession: joinsARunningSession,
      noteAnsweredAsk: { folder.noteAnsweredAsk($0) },
      answeredAskIDs: { folder.answeredAskIDs }
    )
  }

  private static func startDetached(
    _ launch: LineProcessLaunch, as launchID: String, whenTheLauncherEnds: @escaping @Sendable () -> Void
  ) throws -> Process {
    let launcher = launch.processNotYetRun()
    launcher.environment = launch.environment.merging([KeptSessionFolder.launchIDVariable: launchID]) { $1 }
    launcher.standardInput = FileHandle.nullDevice
    launcher.standardOutput = FileHandle.nullDevice
    launcher.standardError = FileHandle.nullDevice
    launcher.terminationHandler = { _ in whenTheLauncherEnds() }

    try launcher.run()

    return launcher
  }
}

// Its descriptor is touched only on its queue, which also keeps the lines in the order they were written.
nonisolated private final class KeptInbox: @unchecked Sendable {
  private static let secondsToWaitForAReader = 30.0
  private static let secondsBetweenTries = 0.05

  // macOS wakes a session waiting for input only once a write returns, and one larger than the 8 KB a pipe holds
  // returns only once the session has read some of it.
  private static let bytesWrittenAtOnce = 4_096

  private let folder: KeptSessionFolder
  private let launchID: String
  private let queue = DispatchQueue(label: "mortise.kept-inbox")
  private var descriptor: Int32?

  init(folder: KeptSessionFolder, launchID: String) {
    self.folder = folder
    self.launchID = launchID
  }

  deinit {
    if let descriptor { close(descriptor) }
  }

  func write(_ line: String) {
    queue.async { [self] in
      guard let descriptor = descriptor ?? openOnceTheSessionReads() else {
        keptProcessLogger.warning("A line did not reach the session: nothing reads its inbox.")
        return
      }

      self.descriptor = descriptor
      writeWhole(Data((line + "\n").utf8), to: descriptor)
    }
  }

  // The session opens its inbox only after the user's shell has started up, and a write with no reader would fail.
  private func openOnceTheSessionReads() -> Int32? {
    let path = folder.inbox.path(percentEncoded: false)
    let deadline = Date().addingTimeInterval(Self.secondsToWaitForAReader)

    while Date() < deadline, isStillItsSessionsInbox {
      let descriptor = open(path, O_WRONLY | O_NONBLOCK)

      if descriptor >= 0 {
        // A line larger than the pipe must wait for the session to read, not be cut short.
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) & ~O_NONBLOCK)
        _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)

        return descriptor
      }

      Thread.sleep(forTimeInterval: Self.secondsBetweenTries)
    }

    return nil
  }

  // A later start takes the folder, and its session must not read lines meant for the one before.
  private var isStillItsSessionsInbox: Bool {
    folder.exitStatusOfTheSession == nil && folder.newestLaunchID == launchID
  }

  // Claude Code ends on a line it cannot read, so a write this app did not finish is marked for the next app to see.
  private func writeWhole(_ bytes: Data, to descriptor: Int32) {
    try? Data().write(to: folder.unfinishedWriteMark)

    let wroteAll = bytes.withUnsafeBytes { buffer in
      var written = 0

      while written < buffer.count {
        let bytesToWrite = min(Self.bytesWrittenAtOnce, buffer.count - written)
        let count = Foundation.write(descriptor, buffer.baseAddress! + written, bytesToWrite)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { return false }

        written += count
      }

      return true
    }

    guard wroteAll else {
      keptProcessLogger.warning("A line did not reach the session: \(String(cString: strerror(errno)))")
      return
    }

    try? FileManager.default.removeItem(at: folder.unfinishedWriteMark)
  }
}

nonisolated private struct KeptLog: Sendable {
  let folder: KeptSessionFolder
  let launcherHasEnded: @Sendable () -> Bool

  // The log is opened before anything else can take the folder, so this reader never follows a later session's log.
  func outputs(lookingOn looks: AsyncStream<Void>, joinsARunningSession: Bool) -> AsyncStream<LineProcessOutput> {
    let (outputs, continuation) = AsyncStream<LineProcessOutput>.makeStream()

    guard let log = try? FileHandle(forReadingFrom: folder.log) else {
      let exitStatus = folder.exitStatusOfTheSession ?? KeptSessionFolder.statusOfASessionThatLeftNone
      continuation.yield(.exited(status: exitStatus))
      continuation.finish()

      return outputs
    }

    let reading = Task {
      var reader = KeptLogReader(
        log: log,
        folder: folder,
        continuation: continuation,
        bytesAnEarlierAppRead: joinsARunningSession ? folder.bookmarkedOffset : nil
      )
      await relayLines(readBy: &reader, lookingOn: looks)

      continuation.finish()
    }
    continuation.onTermination = { _ in reading.cancel() }

    return outputs
  }

  private func relayLines(readBy reader: inout KeptLogReader, lookingOn looks: AsyncStream<Void>) async {
    for await _ in looks {
      // Looked up before the read, so nothing the session wrote on its way out is missed.
      let exitStatus = exitStatusIfTheSessionHasGone(leaving: reader.log)

      reader.relayWhatTheLogGained()
      reader.endTheCatchUp()
      reader.keepTheBookmark()

      guard let exitStatus else { continue }

      reader.relayALastLineWithNoEnd()
      logWhatTheSessionWroteToItsErrors()
      reader.continuation.yield(.exited(status: exitStatus))
      return
    }
  }

  // The launcher's end is asked first, so a status written on its way out is read; a folder removed first gets none.
  private func exitStatusIfTheSessionHasGone(leaving log: FileHandle) -> Int32? {
    let hasGoneWithNoWayBack = launcherHasEnded() || !folder.isStillTheLog(log)
    let statusItLeft = folder.exitStatusOfTheSession

    return statusItLeft ?? (hasGoneWithNoWayBack ? KeptSessionFolder.statusOfASessionThatLeftNone : nil)
  }

  private func logWhatTheSessionWroteToItsErrors() {
    guard let errors = folder.whatTheSessionWroteToItsErrors else { return }

    keptProcessLogger.debug(errors)
  }
}

nonisolated private struct KeptLogReader {
  private static let bytesReadAtOnce = 65_536

  let log: FileHandle
  let folder: KeptSessionFolder
  let continuation: AsyncStream<LineProcessOutput>.Continuation

  private var splitter = LineSplitter()
  private var offset: UInt64 = 0
  private var bookmarkedOffset: UInt64
  private var bytesStillToCatchUpOn: UInt64?

  init(
    log: FileHandle,
    folder: KeptSessionFolder,
    continuation: AsyncStream<LineProcessOutput>.Continuation,
    bytesAnEarlierAppRead: UInt64?
  ) {
    self.log = log
    self.folder = folder
    self.continuation = continuation
    self.bookmarkedOffset = bytesAnEarlierAppRead ?? 0
    self.bytesStillToCatchUpOn = bytesAnEarlierAppRead
  }

  mutating func relayWhatTheLogGained() {
    while let chunk = try? log.read(upToCount: Self.bytesReadAtOnce), !chunk.isEmpty {
      for line in splitter.wholeLines(adding: chunk) {
        relay(line)
      }
    }
  }

  private mutating func relay(_ line: LineSplitter.WholeLine) {
    offset += UInt64(line.byteCountWithItsEnd)

    if let readBefore = bytesStillToCatchUpOn, offset > readBefore { endTheCatchUp() }

    guard let text = line.text else { return }

    continuation.yield(bytesStillToCatchUpOn == nil ? .line(text) : .lineReadBefore(text))
  }

  mutating func endTheCatchUp() {
    guard bytesStillToCatchUpOn != nil else { return }

    bytesStillToCatchUpOn = nil
    continuation.yield(.caughtUp)
  }

  mutating func keepTheBookmark() {
    guard offset > bookmarkedOffset else { return }

    folder.moveBookmark(to: offset)
    bookmarkedOffset = offset
  }

  mutating func relayALastLineWithNoEnd() {
    guard let text = splitter.takeTheUnfinishedLine() else { return }

    continuation.yield(.line(text))
  }
}

nonisolated private enum KeptLogGrowth {
  // Many signals while one is being served call for one more look, not one each.
  static func looks(
    at folder: KeptSessionFolder
  ) -> (timesToLook: AsyncStream<Void>, askForALook: AsyncStream<Void>.Continuation) {
    let (timesToLook, askForALook) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    askForALook.yield()

    let watchers = Watchers(of: folder) { askForALook.yield() }
    askForALook.onTermination = { _ in watchers.cancel() }

    return (timesToLook, askForALook)
  }

  // Dispatch sources are safe to cancel from any thread, which is all that is done with them here.
  private final class Watchers: @unchecked Sendable {
    private let sources: [any DispatchSourceProtocol]

    #if canImport(Darwin)
      init(of folder: KeptSessionFolder, onChange: @escaping @Sendable () -> Void) {
        let watched: [(URL, DispatchSource.FileSystemEvent)] = [
          (folder.log, [.extend, .write, .delete, .rename]), (folder.url, [.write, .delete, .rename]),
        ]

        sources = watched.compactMap { file, events in
          let descriptor = open(file.path(percentEncoded: false), O_EVTONLY)
          guard descriptor >= 0 else { return nil }

          let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events)
          source.setEventHandler(handler: onChange)
          source.setCancelHandler { close(descriptor) }
          source.resume()

          return source
        }
      }
    #else
      private static let secondsBetweenLooks = 0.05

      // Linux has no file events in Dispatch, and only this package's tests run there.
      init(of folder: KeptSessionFolder, onChange: @escaping @Sendable () -> Void) {
        let timer = DispatchSource.makeTimerSource()
        timer.schedule(deadline: .now(), repeating: Self.secondsBetweenLooks)
        timer.setEventHandler(handler: onChange)
        timer.resume()

        sources = [timer]
      }
    #endif

    func cancel() {
      for source in sources {
        source.cancel()
      }
    }
  }
}
