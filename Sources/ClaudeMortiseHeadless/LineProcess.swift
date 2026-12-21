import ClaudeMortise
import Foundation

nonisolated private let lineProcessLogger = MortiseLogger("HeadlessProcess")

nonisolated struct LineProcessLaunch: Equatable, Sendable {
  var executable: URL
  var arguments: [String]
  var environment: [String: String]
  var workingDirectory: URL
}

nonisolated enum LineProcessOutput: Equatable, Sendable {
  case line(String)
  case exited(status: Int32)
}

nonisolated struct LineProcess: Sendable {
  var output: AsyncStream<LineProcessOutput>
  var write: @Sendable (String) -> Void
  var closeInput: @Sendable () -> Void
  var terminate: @Sendable () -> Void
}

nonisolated struct LineProcessClient: Sendable {
  var start: @Sendable (LineProcessLaunch) throws -> LineProcess
}

extension LineProcessClient {
  nonisolated static let live = LineProcessClient { launch in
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

    let (exitStatuses, exitStatus) = AsyncStream<Int32>.makeStream()
    process.terminationHandler = { exited in
      exitStatus.yield(exited.terminationStatus)
      exitStatus.finish()
    }

    try process.run()

    let input = inputPipe.fileHandleForWriting
    // A write to a process that has exited would otherwise end this app with SIGPIPE.
    _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)

    let errors = errorPipe.fileHandleForReading
    Task {
      await LineProcessClient.forEachLine(in: errors) { lineProcessLogger.debug($0) }
    }

    let (output, outputContinuation) = AsyncStream<LineProcessOutput>.makeStream()
    let lines = outputPipe.fileHandleForReading
    Task {
      await LineProcessClient.forEachLine(in: lines) { outputContinuation.yield(.line($0)) }

      for await status in exitStatuses {
        outputContinuation.yield(.exited(status: status))
      }

      outputContinuation.finish()
    }

    return LineProcess(
      output: output,
      write: { line in
        do {
          try input.write(contentsOf: Data((line + "\n").utf8))
        } catch {
          lineProcessLogger.warning("A line did not reach the process: \(error)")
        }
      },
      closeInput: { try? input.close() },
      terminate: {
        guard process.isRunning else { return }

        process.terminate()
      }
    )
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

  private static func text(of line: Data) -> String? {
    guard !line.isEmpty else { return nil }

    guard let text = String(bytes: line, encoding: .utf8) else {
      lineProcessLogger.warning("The process wrote a line that is not text.")
      return nil
    }

    return text
  }
}
