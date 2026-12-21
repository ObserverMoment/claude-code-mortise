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

  // AsyncBytes.lines also splits at U+2028 and U+2029, which JSON allows unescaped inside a string.
  nonisolated static func forEachLine(in handle: FileHandle, _ receive: (String) -> Void) async {
    let lineEnd = UInt8(ascii: "\n")
    var line = Data()

    do {
      for try await byte in handle.bytes {
        guard byte == lineEnd else {
          line.append(byte)
          continue
        }

        if let text = text(of: line) { receive(text) }
        line.removeAll(keepingCapacity: true)
      }
    } catch {
      lineProcessLogger.warning("Reading the process stopped: \(error)")
    }

    if let text = text(of: line) { receive(text) }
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
