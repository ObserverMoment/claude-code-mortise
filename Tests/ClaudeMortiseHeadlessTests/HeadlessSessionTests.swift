import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct HeadlessSessionTests {
  struct Harness {
    var session: AgentSession
    var claudeSays: AsyncStream<LineProcessOutput>.Continuation
    var written: AsyncStream<String>
    var terminated: AsyncStream<Void>
    var launched: AsyncStream<LineProcessLaunch>
  }

  static let launch = AgentSessionLaunch(workingDirectory: URL(filePath: "/tmp/project"), model: "claude-haiku-5-5")
  static let messageID = "11111111-1111-4111-8111-111111111111"
  static let messageStartedItsTurn =
    #"{"type":"command_lifecycle","command_uuid":"11111111-1111-4111-8111-111111111111","state":"started"}"#
  static let running = #"{"type":"system","subtype":"session_state_changed","state":"running"}"#
  static let completedTurn = #"{"type":"result","subtype":"success","is_error":false,"terminal_reason":"completed"}"#

  static func harness() -> Harness {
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

    return Harness(
      session: .headless(
        launch, processes: processes, inheritedEnvironment: ["SHELL": "/bin/bash"], makeMessageID: { messageID }
      ),
      claudeSays: claudeSays,
      written: written,
      terminated: terminated,
      launched: launched
    )
  }

  @Test func startsClaudeFromTheLaunchAndAsksForItsStartUpFacts() async {
    let harness = Self.harness()
    var launched = harness.launched.makeAsyncIterator()
    var written = harness.written.makeAsyncIterator()

    #expect(
      await launched.next() == HeadlessLaunch.process(for: Self.launch, inheritedEnvironment: ["SHELL": "/bin/bash"])
    )
    #expect(await written.next().flatMap(WireJSON.parse)?["request"] == ClaudeWireLine.initialize)
    #expect(await written.next().flatMap(WireJSON.parse)?["request"] == ClaudeWireLine.readSettings)
  }

  @Test func commandsBecomeLinesAndClaudesLinesBecomeEvents() async {
    let harness = Self.harness()
    var written = harness.written.dropFirst(2).makeAsyncIterator()
    var events = harness.session.events.makeAsyncIterator()

    await harness.session.send(.message("Hello"))
    harness.claudeSays.yield(.line("not a line the engine knows"))
    harness.claudeSays.yield(.line(Self.completedTurn))

    #expect(await written.next() == ClaudeWireLine.userMessage("Hello", images: [], id: Self.messageID))
    #expect(await events.next() == .turnEnded(.completed))
  }

  @Test func aTakenBackMessageIsCutOnceItsStoppedTurnHasEnded() async {
    let harness = Self.harness()
    var written = harness.written.dropFirst(3).makeAsyncIterator()
    var events = harness.session.events.makeAsyncIterator()

    await harness.session.send(.message("Hello"))
    harness.claudeSays.yield(.line(Self.messageStartedItsTurn))
    harness.claudeSays.yield(.line(Self.running))
    #expect(await events.next() == .statusChanged(.busy))

    await harness.session.send(.takeBackMessage)
    harness.claudeSays.yield(.line(Self.completedTurn))

    #expect(await written.next().flatMap(WireJSON.parse)?["request"] == ClaudeWireLine.interrupt)
    #expect(
      await written.next().flatMap(WireJSON.parse)?["request"] == ClaudeWireLine.takeBack(messageID: Self.messageID)
    )
  }

  @Test func aRequestTheEngineCannotServeIsRefusedSoClaudeCarriesOn() async {
    let harness = Self.harness()
    var written = harness.written.dropFirst(2).makeAsyncIterator()

    harness.claudeSays.yield(
      .line(#"{"type":"control_request","request_id":"req-9","request":{"subtype":"elicitation","message":"?"}}"#)
    )

    #expect(await written.next() == ClaudeWireLine.refusal(requestID: "req-9"))
  }

  @Test func endingClosesClaudesInputAndItsExitEndsTheEvents() async {
    let harness = Self.harness()
    var written = harness.written.dropFirst(2).makeAsyncIterator()
    var events = harness.session.events.makeAsyncIterator()

    await harness.session.send(.endSession)
    harness.claudeSays.yield(.exited(status: 0))
    harness.claudeSays.finish()

    #expect(await written.next() == nil)
    #expect(await events.next() == .ended(.exited(status: 0)))
    #expect(await events.next() == nil)
  }

  @Test(.timeLimit(.minutes(1))) func walkingAwayFromTheEventsTerminatesClaude() async {
    let harness = Self.harness()
    var terminated = harness.terminated.makeAsyncIterator()

    let listening = Task {
      for await _ in harness.session.events {}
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
