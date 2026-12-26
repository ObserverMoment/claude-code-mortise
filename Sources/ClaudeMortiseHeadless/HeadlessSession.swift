import ClaudeMortise

extension AgentSession {
  nonisolated static func headless(
    _ launch: AgentSessionLaunch,
    processes: LineProcessClient,
    inheritedEnvironment: [String: String],
    makeMessageID: @escaping @Sendable () -> String = HeadlessTranslator.newMessageID
  ) -> AgentSession {
    let process: LineProcess
    do {
      process = try processes.start(HeadlessLaunch.process(for: launch, inheritedEnvironment: inheritedEnvironment))
    } catch {
      return .ended(.failedToStart(error.localizedDescription))
    }

    var translator = HeadlessTranslator(
      replyTool: launch.replyTool, questionToolName: launch.questionToolName,
      toolsReportedWithTheirInput: launch.toolsReportedWithTheirInput, makeMessageID: makeMessageID)
    if !process.joinedARunningSession {
      for line in translator.openingLines() {
        process.write(line)
      }
    }

    let (events, continuation) = AsyncStream<AgentSessionEvent>.makeStream()
    continuation.onTermination = { _ in process.terminate() }

    let session = HeadlessSession(translator: translator, process: process, events: continuation)
    Task { await session.relayOutputUntilTheProcessExits() }

    return AgentSession(events: events, send: { await session.perform($0) })
  }
}

actor HeadlessSession {
  private var translator: HeadlessTranslator
  private let process: LineProcess
  private let events: AsyncStream<AgentSessionEvent>.Continuation

  init(translator: HeadlessTranslator, process: LineProcess, events: AsyncStream<AgentSessionEvent>.Continuation) {
    self.translator = translator
    self.process = process
    self.events = events
  }

  func relayOutputUntilTheProcessExits() async {
    for await output in process.output {
      switch output {
      case .lineReadBefore(let line):
        followWithoutRelaying(line)
      case .caughtUp:
        relayWhereTheSessionStands()
      case .line(let line):
        relay(line)
      case .exited(let status):
        events.yield(.ended(.exited(status: status)))
      }
    }

    events.finish()
  }

  func perform(_ command: AgentSessionCommand) {
    switch command {
    case .endSession:
      process.closeInput()
    default:
      write(translator.lines(for: command), answering: command.answeredRequestID)
    }
  }

  private func write(_ lines: [String], answering requestID: String?) {
    for line in lines {
      process.write(line)
    }

    let wroteAnAnswer = !lines.isEmpty
    guard wroteAnAnswer, let requestID else { return }

    process.noteAnsweredAsk(requestID)
  }

  // An earlier run of the app already relayed these lines, so they only bring the translator up to date.
  private func followWithoutRelaying(_ line: String) {
    guard let message = ClaudeWireMessage.parse(line: line) else { return }

    _ = translator.events(for: message)
  }

  // An answer is written to Claude Code, not by it, so its log alone cannot say which asks are still open.
  private func relayWhereTheSessionStands() {
    translator.forgetAsks(answered: process.answeredAskIDs())

    for event in translator.standingEvents {
      events.yield(event)
    }
  }

  private func relay(_ line: String) {
    guard let message = ClaudeWireMessage.parse(line: line) else { return }

    for answer in translator.linesAnswering(message) {
      process.write(answer)
    }

    for event in translator.events(for: message) {
      events.yield(event)
    }
  }
}

nonisolated extension AgentSessionCommand {
  var answeredRequestID: String? {
    switch self {
    case .answerPermission(let requestID, _), .answerQuestion(let requestID, _), .answerPlan(let requestID, _):
      requestID
    case .message, .stopTurn, .takeBackMessage, .setModel, .setEffort, .setPermissionMode, .rename, .readUsage,
      .turnOnRemoteControl, .turnOffRemoteControl, .endSession:
      nil
    }
  }
}
