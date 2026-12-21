import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct HeadlessSessionTests {
  struct FakeProcess {
    var session: AgentSession
    var claudeSays: AsyncStream<LineProcessOutput>.Continuation
    var written: AsyncStream<String>
    var terminated: AsyncStream<Void>
    var launched: AsyncStream<LineProcessLaunch>
  }

  static let launch = AgentSessionLaunch(workingDirectory: URL(filePath: "/tmp/project"), model: "claude-haiku-5-5")
  static let completedTurn = #"{"type":"result","subtype":"success","is_error":false,"terminal_reason":"completed"}"#

  static func session() -> FakeProcess {
    let (output, claudeSays) = AsyncStream<LineProcessOutput>.makeStream()
    let (written, writes) = AsyncStream<String>.makeStream()
    let (terminated, terminations) = AsyncStream<Void>.makeStream()
    let (launched, launches) = AsyncStream<LineProcessLaunch>.makeStream()

    let processes = LineProcessClient { launch in
      launches.yield(launch)

      return LineProcess(
        output: output,
        write: { writes.yield($0) },
        closeInput: { writes.finish() },
        terminate: { terminations.yield() }
      )
    }

    return FakeProcess(
      session: .headless(launch, processes: processes, inheritedEnvironment: ["SHELL": "/bin/bash"]),
      claudeSays: claudeSays,
      written: written,
      terminated: terminated,
      launched: launched
    )
  }

  @Test func startsClaudeFromTheLaunchAndAsksForItsStartUpFacts() async {
    let fake = Self.session()
    var launched = fake.launched.makeAsyncIterator()
    var written = fake.written.makeAsyncIterator()

    #expect(
      await launched.next() == HeadlessLaunch.process(for: Self.launch, inheritedEnvironment: ["SHELL": "/bin/bash"])
    )
    #expect(await written.next().flatMap(WireJSON.parse)?["request"] == ClaudeWireLine.initialize)
    #expect(await written.next().flatMap(WireJSON.parse)?["request"] == ClaudeWireLine.readSettings)
  }

  @Test func commandsBecomeLinesAndClaudesLinesBecomeEvents() async {
    let fake = Self.session()
    var written = fake.written.dropFirst(2).makeAsyncIterator()
    var events = fake.session.events.makeAsyncIterator()

    await fake.session.send(.send("Hello"))
    fake.claudeSays.yield(.line("not a line the engine knows"))
    fake.claudeSays.yield(.line(Self.completedTurn))

    #expect(await written.next() == ClaudeWireLine.userMessage("Hello"))
    #expect(await events.next() == .turnEnded(.completed))
  }

  @Test func endingClosesClaudesInputAndItsExitEndsTheEvents() async {
    let fake = Self.session()
    var written = fake.written.dropFirst(2).makeAsyncIterator()
    var events = fake.session.events.makeAsyncIterator()

    await fake.session.send(.end)
    fake.claudeSays.yield(.exited(status: 0))
    fake.claudeSays.finish()

    #expect(await written.next() == nil)
    #expect(await events.next() == .ended(.exited(status: 0)))
    #expect(await events.next() == nil)
  }

  @Test func walkingAwayFromTheEventsTerminatesClaude() async {
    let fake = Self.session()
    var terminated = fake.terminated.makeAsyncIterator()

    let listening = Task {
      for await _ in fake.session.events {}
    }
    listening.cancel()

    await terminated.next()
  }

  @Test func aProcessThatCannotStartEndsTheSessionWithTheReason() async {
    struct NoSuchShell: LocalizedError {
      var errorDescription: String? { "There is no such shell." }
    }

    let session = AgentSession.headless(
      Self.launch, processes: LineProcessClient { _ in throw NoSuchShell() }, inheritedEnvironment: [:]
    )
    var events = session.events.makeAsyncIterator()

    #expect(await events.next() == .ended(.failedToStart("There is no such shell.")))
    #expect(await events.next() == nil)
  }
}
