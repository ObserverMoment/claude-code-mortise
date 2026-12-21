import ClaudeMortise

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
      case .line(let line):
        guard let message = ClaudeWireMessage.parse(line: line) else { continue }

        for event in translator.events(for: message) {
          events.yield(event)
        }
      case .exited(let status):
        events.yield(.ended(.exited(status: status)))
      }
    }

    events.finish()
  }

  func perform(_ command: AgentSessionCommand) {
    guard command != .end else {
      process.closeInput()
      return
    }

    for line in translator.lines(for: command) {
      process.write(line)
    }
  }
}

extension AgentSession {
  nonisolated static func headless(
    _ launch: AgentSessionLaunch,
    processes: LineProcessClient,
    inheritedEnvironment: [String: String]
  ) -> AgentSession {
    let process: LineProcess
    do {
      process = try processes.start(HeadlessLaunch.process(for: launch, inheritedEnvironment: inheritedEnvironment))
    } catch {
      return .ended(.failedToStart(error.localizedDescription))
    }

    var translator = HeadlessTranslator()
    for line in translator.openingLines() {
      process.write(line)
    }

    let (events, continuation) = AsyncStream<AgentSessionEvent>.makeStream()
    continuation.onTermination = { _ in process.terminate() }

    let session = HeadlessSession(translator: translator, process: process, events: continuation)
    Task { await session.relayOutputUntilTheProcessExits() }

    return AgentSession(events: events, send: { await session.perform($0) })
  }
}
