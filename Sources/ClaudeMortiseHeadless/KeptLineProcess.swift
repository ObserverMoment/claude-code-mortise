import ClaudeMortise
import Foundation

nonisolated private let keptProcessLogger = MortiseLogger("KeptHeadlessProcess")

nonisolated enum KeptLineProcess {
  static func startOrJoin(_ launch: LineProcessLaunch, in folder: KeptSessionFolder) throws -> LineProcess {
    try folder.claim(for: ProcessInfo.processInfo.processIdentifier)

    let joins = folder.holdsARunningSession && !folder.mayHoldHalfALine
    if !joins {
      folder.stopTheSession()
      try folder.emptyForANewSession()
      try startDetached(launch)
    }

    let inbox = KeptInbox(folder: folder)

    return LineProcess(
      output: KeptLog(folder: folder).outputs(markingLinesReadBefore: joins),
      write: { inbox.write($0) },
      closeInput: { folder.stopTheSession() },
      terminate: { folder.stopTheSession() },
      joinedARunningProcess: joins,
      noteAnsweredAsk: { folder.noteAnsweredAsk($0) },
      answeredAskIDs: { folder.answeredAskIDs }
    )
  }

  private static func startDetached(_ launch: LineProcessLaunch) throws {
    let process = Process()
    process.executableURL = launch.executable
    process.arguments = launch.arguments
    process.environment = launch.environment
    process.currentDirectoryURL = launch.workingDirectory
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice

    try process.run()
  }
}

// Its descriptor is touched only on its queue, which also keeps the lines in the order they were written.
nonisolated private final class KeptInbox: @unchecked Sendable {
  private static let secondsToWaitForAReader = 30.0
  private static let secondsBetweenTries = 0.05

  private let folder: KeptSessionFolder
  private let queue = DispatchQueue(label: "mortise.kept-inbox")
  private var descriptor: Int32?

  init(folder: KeptSessionFolder) {
    self.folder = folder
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

    while Date() < deadline, folder.exitStatusOfTheSession == nil {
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

  // Claude Code ends on a line it cannot read, so a write this app did not finish is marked for the next app to see.
  private func writeWhole(_ bytes: Data, to descriptor: Int32) {
    try? Data().write(to: folder.unfinishedWrite)

    let wroteAll = bytes.withUnsafeBytes { buffer in
      var written = 0

      while written < buffer.count {
        let count = Foundation.write(descriptor, buffer.baseAddress! + written, buffer.count - written)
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

    try? FileManager.default.removeItem(at: folder.unfinishedWrite)
  }
}

nonisolated private struct KeptLog: Sendable {
  private static let bytesReadAtOnce = 65_536
  private static let lineEnd = UInt8(ascii: "\n")

  let folder: KeptSessionFolder

  func outputs(markingLinesReadBefore joins: Bool) -> AsyncStream<LineProcessOutput> {
    let (outputs, continuation) = AsyncStream<LineProcessOutput>.makeStream()

    let reading = Task {
      await relayLines(to: continuation, markingLinesReadBefore: joins)

      continuation.finish()
    }
    continuation.onTermination = { _ in reading.cancel() }

    return outputs
  }

  private func relayLines(
    to continuation: AsyncStream<LineProcessOutput>.Continuation, markingLinesReadBefore joins: Bool
  ) async {
    guard let log = try? FileHandle(forReadingFrom: folder.log) else {
      continuation.yield(.exited(status: folder.exitStatusOfTheSession ?? EXIT_FAILURE))
      return
    }

    let readBefore = joins ? folder.bookmarkedOffset : 0
    var isCatchingUp = joins
    var offset: UInt64 = 0
    var bookmarkedOffset = readBefore
    var line = Data()

    for await _ in KeptLogGrowth.signals(for: folder) {
      // Looked up before the read, so nothing the session wrote on its way out is missed.
      let exitStatus = folder.exitStatusOfTheSession

      while let chunk = try? log.read(upToCount: Self.bytesReadAtOnce), !chunk.isEmpty {
        var unread = chunk[...]

        while let end = unread.firstIndex(of: Self.lineEnd) {
          line.append(unread[..<end])
          offset += UInt64(line.count) + 1

          if isCatchingUp, offset > readBefore {
            isCatchingUp = false
            continuation.yield(.caughtUp)
          }

          if let text = LineProcessClient.text(of: line) {
            continuation.yield(isCatchingUp ? .lineReadBefore(text) : .line(text))
          }

          line.removeAll(keepingCapacity: true)
          unread = unread[(end + 1)...]
        }

        line.append(unread)
      }

      if isCatchingUp {
        isCatchingUp = false
        continuation.yield(.caughtUp)
      }

      if offset > bookmarkedOffset {
        folder.moveBookmark(to: offset)
        bookmarkedOffset = offset
      }

      if let exitStatus {
        if let text = LineProcessClient.text(of: line) { continuation.yield(.line(text)) }

        continuation.yield(.exited(status: exitStatus))
        return
      }
    }
  }
}

nonisolated private enum KeptLogGrowth {
  // Many signals while one is being served call for one more look, not one each.
  static func signals(for folder: KeptSessionFolder) -> AsyncStream<Void> {
    let (signals, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    continuation.yield()

    let watchers = Watchers(of: folder) { continuation.yield() }
    continuation.onTermination = { _ in watchers.cancel() }

    return signals
  }

  // Dispatch sources are safe to cancel from any thread, which is all that is done with them here.
  private final class Watchers: @unchecked Sendable {
    private let sources: [any DispatchSourceProtocol]

    #if canImport(Darwin)
      init(of folder: KeptSessionFolder, onChange: @escaping @Sendable () -> Void) {
        let watched: [(URL, DispatchSource.FileSystemEvent)] = [(folder.log, [.extend, .write]), (folder.url, .write)]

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
