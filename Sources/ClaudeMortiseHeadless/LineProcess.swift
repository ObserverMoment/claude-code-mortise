import ClaudeMortise
import Foundation

nonisolated private let lineProcessLogger = MortiseLogger("HeadlessProcess")

nonisolated struct LineProcessLaunch: Equatable, Sendable {
  var executable: URL
  var arguments: [String]
  var environment: [String: String]
  var workingDirectory: URL
  var keptIn: KeptSessionFolder?
}

nonisolated enum LineProcessOutput: Equatable, Sendable {
  case line(String)
  case lineReadBefore(String)
  case caughtUp
  case exited(status: Int32)
}

nonisolated struct LineProcess: Sendable {
  var output: AsyncStream<LineProcessOutput>
  var write: @Sendable (String) -> Void
  var closeInput: @Sendable () -> Void
  var terminate: @Sendable () -> Void
  var joinedARunningProcess = false
  var noteAnsweredAsk: @Sendable (String) -> Void = { _ in }
  var answeredAskIDs: @Sendable () -> [String] = { [] }
}

nonisolated struct LineProcessClient: Sendable {
  var start: @Sendable (LineProcessLaunch) throws -> LineProcess
}

extension LineProcessClient {
  nonisolated static let live = LineProcessClient { launch in
    if let folder = launch.keptIn {
      try KeptLineProcess.startOrJoin(launch, in: folder)
    } else {
      try startOnPipes(launch)
    }
  }

  private nonisolated static func startOnPipes(_ launch: LineProcessLaunch) throws -> LineProcess {
    let process = Process()
    process.executableURL = launch.executable
    process.arguments = launch.arguments
    process.environment = launch.environment
    process.currentDirectoryURL = launch.workingDirectory

    let inputPipe = Pipe()
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    process.standardInput = inputPipe
    process.standardOutput = outputPipe
    process.standardError = errorPipe

    let (exitStatuses, exitContinuation) = AsyncStream<Int32>.makeStream()
    process.terminationHandler = { exited in
      exitContinuation.yield(exited.terminationStatus)
      exitContinuation.finish()
    }

    try process.run()

    logLines(arrivingIn: errorPipe.fileHandleForReading)
    let input = inputPipe.fileHandleForWriting

    return LineProcess(
      output: linesThenExitStatus(from: outputPipe.fileHandleForReading, exitStatuses: exitStatuses),
      write: lineWriter(to: input),
      closeInput: { try? input.close() },
      terminate: {
        guard process.isRunning else { return }

        process.terminate()
      }
    )
  }

  private nonisolated static func logLines(arrivingIn errors: FileHandle) {
    Task {
      await forEachLine(in: errors) { lineProcessLogger.debug($0) }
    }
  }

  private nonisolated static func linesThenExitStatus(
    from lines: FileHandle, exitStatuses: AsyncStream<Int32>
  ) -> AsyncStream<LineProcessOutput> {
    let (output, continuation) = AsyncStream<LineProcessOutput>.makeStream()

    Task {
      await forEachLine(in: lines) { continuation.yield(.line($0)) }

      for await status in exitStatuses {
        continuation.yield(.exited(status: status))
      }

      continuation.finish()
    }

    return output
  }

  private nonisolated static func lineWriter(to input: FileHandle) -> @Sendable (String) -> Void {
    // A write to a process that has exited would otherwise end this app with SIGPIPE.
    _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)

    return { line in
      do {
        try input.write(contentsOf: Data((line + "\n").utf8))
      } catch {
        lineProcessLogger.warning("A line did not reach the process: \(error)")
      }
    }
  }

  // FileHandle.bytes reads every handle on one shared actor, so a pipe with nothing to read holds back the others.
  nonisolated static func forEachLine(in handle: FileHandle, _ receive: (String) -> Void) async {
    let lineEnd = UInt8(ascii: "\n")
    var line = Data()

    for await chunk in chunks(arrivingIn: handle) {
      var unread = chunk[...]

      while let end = unread.firstIndex(of: lineEnd) {
        line.append(unread[..<end])
        if let text = text(of: line) { receive(text) }

        line.removeAll(keepingCapacity: true)
        unread = unread[(end + 1)...]
      }

      line.append(unread)
    }

    if let text = text(of: line) { receive(text) }
  }

  private static func chunks(arrivingIn handle: FileHandle) -> AsyncStream<Data> {
    AsyncStream { continuation in
      handle.readabilityHandler = { readable in
        let chunk = readable.availableData

        guard !chunk.isEmpty else {
          readable.readabilityHandler = nil
          continuation.finish()
          return
        }

        continuation.yield(chunk)
      }
    }
  }

  static func text(of line: Data) -> String? {
    guard !line.isEmpty else { return nil }

    guard let text = String(bytes: line, encoding: .utf8) else {
      lineProcessLogger.warning("The process wrote a line that is not text.")
      return nil
    }

    return text
  }
}
