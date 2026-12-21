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
  var joinedARunningSession = false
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
    let process = launch.processNotYetRun()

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
    var splitter = LineSplitter()

    for await chunk in chunks(arrivingIn: handle) {
      for line in splitter.wholeLines(adding: chunk) {
        if let text = line.text { receive(text) }
      }
    }

    if let text = splitter.takeTheUnfinishedLine() { receive(text) }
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
}

nonisolated extension LineProcessLaunch {
  func processNotYetRun() -> Process {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.currentDirectoryURL = workingDirectory

    return process
  }
}

nonisolated struct LineSplitter {
  struct WholeLine: Equatable {
    var text: String?
    var byteCountWithItsEnd: Int
  }

  private static let lineEnd = UInt8(ascii: "\n")

  private var unfinishedLine = Data()

  mutating func wholeLines(adding chunk: Data) -> [WholeLine] {
    var wholeLines: [WholeLine] = []
    var unread = chunk[...]

    while let end = unread.firstIndex(of: Self.lineEnd) {
      unfinishedLine.append(unread[..<end])
      wholeLines.append(WholeLine(text: Self.text(of: unfinishedLine), byteCountWithItsEnd: unfinishedLine.count + 1))

      unfinishedLine.removeAll(keepingCapacity: true)
      unread = unread[(end + 1)...]
    }

    unfinishedLine.append(unread)

    return wholeLines
  }

  mutating func takeTheUnfinishedLine() -> String? {
    defer { unfinishedLine.removeAll() }

    return Self.text(of: unfinishedLine)
  }

  private static func text(of line: Data) -> String? {
    guard !line.isEmpty else { return nil }

    guard let text = String(bytes: line, encoding: .utf8) else {
      lineProcessLogger.warning("The process wrote a line that is not text.")
      return nil
    }

    return text
  }
}
