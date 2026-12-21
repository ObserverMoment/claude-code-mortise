import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct LineProcessTests {
  static func shell(_ script: String) throws -> LineProcess {
    try LineProcessClient.live.start(
      LineProcessLaunch(
        executable: URL(filePath: "/bin/sh"),
        arguments: ["-c", script],
        environment: [:],
        workingDirectory: URL(filePath: NSTemporaryDirectory())
      )
    )
  }

  static func everything(from process: LineProcess) async -> [LineProcessOutput] {
    var outputs: [LineProcessOutput] = []

    for await output in process.output {
      outputs.append(output)
    }

    return outputs
  }

  @Test func relaysLinesBothWaysThenTheExitStatus() async throws {
    let process = try Self.shell(#"read line; echo "got $line"; echo last-without-newline | tr -d '\n'; exit 3"#)

    process.write("hello")

    #expect(
      await Self.everything(from: process) == [
        .line("got hello"), .line("last-without-newline"), .exited(status: 3),
      ]
    )
  }

  @Test(.timeLimit(.minutes(1))) func aQuietErrorPipeDoesNotHoldBackOutput() async throws {
    let process = try Self.shell("echo ready; read line; echo done")
    var outputs = process.output.makeAsyncIterator()

    #expect(await outputs.next() == .line("ready"))

    process.write("go")

    #expect(await outputs.next() == .line("done"))
    #expect(await outputs.next() == .exited(status: 0))
  }

  @Test(.timeLimit(.minutes(1))) func aLineLargerThanThePipeArrivesWholeAndBadLinesAreSkipped() async throws {
    let script = #"head -c 200000 /dev/zero | tr '\0' 'a'; printf '\n\n\303\251\n\377\nok\n'"#

    let outputs = await Self.everything(from: try Self.shell(script))

    #expect(
      outputs == [.line(String(repeating: "a", count: 200_000)), .line("é"), .line("ok"), .exited(status: 0)]
    )
  }

  @Test func aLineSeparatorInsideALineDoesNotSplitIt() async throws {
    let process = try Self.shell("printf 'a\u{2028}b\\nc\u{2029}d\\n'")

    #expect(await Self.everything(from: process) == [.line("a\u{2028}b"), .line("c\u{2029}d"), .exited(status: 0)])
  }

  @Test func closingInputLetsAProcessThatReadsToTheEndFinish() async throws {
    let process = try Self.shell("cat")

    process.write("one")
    process.closeInput()

    #expect(await Self.everything(from: process) == [.line("one"), .exited(status: 0)])
  }

  @Test func terminatingEndsAProcessThatWouldKeepRunning() async throws {
    let process = try Self.shell("exec sleep 600")

    process.terminate()

    #expect(await Self.everything(from: process) == [.exited(status: SIGTERM)])
  }

  @Test(.timeLimit(.minutes(1))) func writingAfterTheProcessExitedIsHarmless() async throws {
    let process = try Self.shell("exit 0")
    _ = await Self.everything(from: process)

    process.write("too late")
    process.terminate()
  }

  @Test func aMissingExecutableThrows() {
    #expect(throws: (any Error).self) {
      try LineProcessClient.live.start(
        LineProcessLaunch(
          executable: URL(filePath: "/nonexistent/shell"),
          arguments: [],
          environment: [:],
          workingDirectory: URL(filePath: NSTemporaryDirectory())
        )
      )
    }
  }
}
