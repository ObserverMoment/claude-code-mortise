import ClaudeMortise

nonisolated struct HeadlessTranslator: Sendable {
  static let denialThatStopsTheTurn = "The user doesn't want to proceed with this tool use."
  static let declinedQuestion = "The user declined to answer."
  static let rejectedPlan = "The user wants to keep planning."

  private var sentRequestCount = 0
  private var openAsks: [String: ClaudeWireMessage.Ask] = [:]
  private var streamedText: [String: String] = [:]
  private var unfinishedReplyIDs: [String: [String]] = [:]
  private var unstreamedReplyCount = 0
  private var unannouncedCallIDs: Set<String> = []
  private var model: String?
  private var effort: String?
  private var permissionMode: String?
}

nonisolated extension HeadlessTranslator {
  mutating func openingLines() -> [String] {
    [request(ClaudeWireLine.initialize), request(ClaudeWireLine.readSettings)]
  }

  mutating func lines(for command: AgentSessionCommand) -> [String] {
    switch command {
    case .send(let text):
      [ClaudeWireLine.userMessage(text)]
    case .stop:
      [request(ClaudeWireLine.interrupt)]
    case .answerPermission(let requestID, let answer):
      answerLines(to: requestID) { Self.permissionAnswer(answer, to: $0) }
    case .answerQuestion(let requestID, let answer):
      answerLines(to: requestID) { Self.questionAnswer(answer, to: $0) }
    case .answerPlan(let requestID, let answer):
      answerLines(to: requestID) { Self.planAnswer(answer, to: $0) }
    case .setModel(let model):
      [request(ClaudeWireLine.setModel(model))]
    case .setEffort(let effort):
      [request(ClaudeWireLine.setEffort(effort)), request(ClaudeWireLine.readSettings)]
    case .setPermissionMode(let mode):
      [request(ClaudeWireLine.setPermissionMode(mode))]
    case .rename(let title):
      [request(ClaudeWireLine.rename(title))]
    case .readUsage:
      [request(ClaudeWireLine.readUsage)]
    case .end:
      []
    }
  }

  private mutating func request(_ request: WireJSON) -> String {
    sentRequestCount += 1

    return ClaudeWireLine.request(id: "mortise-\(sentRequestCount)", request)
  }

  private mutating func answerLines(
    to requestID: String, answer: (ClaudeWireMessage.Ask) -> WireJSON
  ) -> [String] {
    guard let ask = openAsks.removeValue(forKey: requestID) else { return [] }

    return [ClaudeWireLine.answer(requestID: requestID, answer(ask))]
  }

  private static func permissionAnswer(_ answer: AgentPermissionAnswer, to ask: ClaudeWireMessage.Ask) -> WireJSON {
    switch answer {
    case .allowOnce:
      allowing(ask.input)
    case .allowAlways:
      allowing(ask.input).adding(.array(ask.suggestions.filter(isAllowRule)), forKey: "updatedPermissions")
    case .deny:
      denying(denialThatStopsTheTurn, stopsTheTurn: true)
    }
  }

  private static func questionAnswer(_ answer: AgentQuestionAnswer, to ask: ClaudeWireMessage.Ask) -> WireJSON {
    switch answer {
    case .answered(let picks):
      allowing(ask.input.adding(.object(picks.mapValues { .string($0.joined(separator: ", ")) }), forKey: "answers"))
    case .declined:
      denying(declinedQuestion, stopsTheTurn: true)
    }
  }

  private static func planAnswer(_ answer: AgentPlanAnswer, to ask: ClaudeWireMessage.Ask) -> WireJSON {
    switch answer {
    case .approved: allowing(ask.input)
    case .rejected(note: .some(let note)): denying(note, stopsTheTurn: false)
    case .rejected(note: .none): denying(rejectedPlan, stopsTheTurn: true)
    }
  }

  private static func allowing(_ input: WireJSON) -> WireJSON {
    ["behavior": "allow", "updatedInput": input]
  }

  private static func denying(_ message: String, stopsTheTurn: Bool) -> WireJSON {
    ["behavior": "deny", "message": .string(message), "interrupt": .bool(stopsTheTurn)]
  }

  private static func isAllowRule(_ suggestion: WireJSON) -> Bool {
    suggestion["type"]?.string == "addRules" && suggestion["behavior"]?.string == "allow"
  }
}

nonisolated extension HeadlessTranslator {
  mutating func events(for message: ClaudeWireMessage) -> [AgentSessionEvent] {
    switch message {
    case .reply(let reply):
      return replyEvents(reply)
    case .ask(let ask):
      openAsks[ask.requestID] = ask
      return [Self.askEvent(ask)]
    case .askWithdrawn(let requestID):
      openAsks[requestID] = nil
      return [.requestWithdrawn(requestID: requestID)]
    case .sessionState(let state):
      guard let status = Self.status(forSessionState: state) else { return [] }

      return [.statusChanged(status)]
    case .permissionMode(let mode):
      return change(\.permissionMode, to: mode, event: AgentSessionEvent.permissionModeChanged)
    case .title(let title):
      return [.renamed(title)]
    case .turnOpened(let model):
      return change(\.model, to: model, event: AgentSessionEvent.modelChanged)
    case .textDelta(let messageID, let blockIndex, let text):
      return [streamedReply(messageID: messageID, blockIndex: blockIndex, adding: text)]
    case .assistant(let assistant):
      return assistantEvents(assistant)
    case .toolResults(let results):
      return results.filter { !unannouncedCallIDs.contains($0.callID) }
        .map { .toolEnded(callID: $0.callID, succeeded: !$0.isError) }
    case .turnResult(let result):
      forgetTurn()
      return [.turnEnded(Self.outcome(of: result))]
    case .usageLimits(let limits):
      return limits.map(AgentSessionEvent.usageChanged)
    }
  }

  private mutating func replyEvents(_ reply: WireJSON) -> [AgentSessionEvent] {
    if reply["commands"] != nil {
      permissionMode = reply["current_permission_mode"]?.string

      return [.started(Self.sessionStart(in: reply, permissionMode: permissionMode))]
    }

    if let applied = reply["applied"] {
      let startingModel = model == nil ? applied["model"]?.string : nil

      return change(\.model, to: startingModel, event: AgentSessionEvent.modelChanged)
        + change(\.effort, to: applied["effort"]?.string, event: AgentSessionEvent.effortChanged)
    }

    return change(\.model, to: reply["model"]?.string, event: AgentSessionEvent.modelChanged)
  }

  private mutating func change(
    _ known: WritableKeyPath<HeadlessTranslator, String?>,
    to value: String?,
    event: (String) -> AgentSessionEvent
  ) -> [AgentSessionEvent] {
    guard let value, self[keyPath: known] != value else { return [] }

    self[keyPath: known] = value

    return [event(value)]
  }

  private mutating func streamedReply(messageID: String, blockIndex: Int, adding text: String) -> AgentSessionEvent {
    let replyID = "\(messageID)/\(blockIndex)"

    if streamedText[replyID] == nil {
      unfinishedReplyIDs[messageID, default: []].append(replyID)
    }

    let textSoFar = (streamedText[replyID] ?? "") + text
    streamedText[replyID] = textSoFar

    return .replyText(AgentReplyText(id: replyID, text: textSoFar, isComplete: false))
  }

  private mutating func assistantEvents(_ assistant: ClaudeWireMessage.Assistant) -> [AgentSessionEvent] {
    guard !assistant.isAPIError else { return [] }

    var events: [AgentSessionEvent] = []

    for block in assistant.blocks {
      switch block {
      case .text(let text):
        guard assistant.subagentID == nil else { continue }

        events.append(.replyText(AgentReplyText(id: finishedReplyID(in: assistant), text: text, isComplete: true)))
      case .toolUse(let id, let name, _) where AgentPresenceOSC.unannouncedTools.contains(name):
        unannouncedCallIDs.insert(id)
      case .toolUse(let id, let name, let input):
        events.append(
          .toolStarted(
            AgentToolCall(id: id, name: name, detail: Self.detail(of: input), subagentID: assistant.subagentID)
          )
        )
      }
    }

    return events
  }

  private mutating func finishedReplyID(in assistant: ClaudeWireMessage.Assistant) -> String {
    guard let streamedID = unfinishedReplyIDs[assistant.messageID]?.first else {
      unstreamedReplyCount += 1

      return "\(assistant.messageID)/unstreamed-\(unstreamedReplyCount)"
    }

    unfinishedReplyIDs[assistant.messageID]?.removeFirst()
    streamedText[streamedID] = nil

    return streamedID
  }

  private mutating func forgetTurn() {
    streamedText = [:]
    unfinishedReplyIDs = [:]
    unstreamedReplyCount = 0
    unannouncedCallIDs = []
  }
}

nonisolated extension HeadlessTranslator {
  private static func sessionStart(in reply: WireJSON, permissionMode: String?) -> AgentSessionStart {
    AgentSessionStart(
      permissionMode: permissionMode,
      account: AgentAccount(
        email: reply["account"]?["email"]?.string,
        organization: reply["account"]?["organization"]?.string,
        plan: reply["account"]?["subscriptionType"]?.string
      ),
      models: (reply["models"]?.array ?? []).compactMap(modelChoice),
      commands: (reply["commands"]?.array ?? []).compactMap(commandChoice)
    )
  }

  private static func modelChoice(_ model: WireJSON) -> AgentModelChoice? {
    guard let id = model["value"]?.string else { return nil }

    return AgentModelChoice(
      id: id,
      resolvedID: model["resolvedModel"]?.string,
      name: model["displayName"]?.string ?? id,
      effortLevels: (model["supportedEffortLevels"]?.array ?? []).compactMap(\.string)
    )
  }

  private static func commandChoice(_ command: WireJSON) -> AgentCommandChoice? {
    guard let name = command["name"]?.string else { return nil }

    return AgentCommandChoice(
      name: name,
      summary: command["description"]?.string ?? "",
      argumentHint: command["argumentHint"]?.string
    )
  }

  private static func askEvent(_ ask: ClaudeWireMessage.Ask) -> AgentSessionEvent {
    switch ask.toolName {
    case AgentPresenceOSC.questionToolName:
      .questionAsked(
        AgentQuestionRequest(id: ask.requestID, questions: (ask.input["questions"]?.array ?? []).map(question))
      )
    case AgentPresenceOSC.planToolName:
      .planProposed(AgentPlanProposal(id: ask.requestID, plan: ask.input["plan"]?.string ?? ""))
    default:
      .permissionRequested(
        AgentPermissionRequest(
          id: ask.requestID,
          toolCallID: ask.toolCallID,
          tool: ask.toolName,
          detail: detail(of: ask.input),
          alwaysAllowRule: ask.suggestions.first(where: isAllowRule).flatMap(ruleSummary)
        )
      )
    }
  }

  private static func question(_ question: WireJSON) -> AgentQuestion {
    AgentQuestion(
      question: question["question"]?.string ?? "",
      header: question["header"]?.string ?? "",
      options: (question["options"]?.array ?? []).map { option in
        AgentQuestionOption(label: option["label"]?.string ?? "", detail: option["description"]?.string ?? "")
      },
      allowsSeveral: question["multiSelect"]?.bool == true
    )
  }

  private static func ruleSummary(_ suggestion: WireJSON) -> String? {
    guard let rule = suggestion["rules"]?.array?.first, let tool = rule["toolName"]?.string else { return nil }

    return rule["ruleContent"]?.string.map { "\(tool)(\($0))" } ?? tool
  }

  private static func detail(of input: WireJSON) -> String? {
    AgentPresenceOSC.toolDetail(in: (input.members ?? [:]).compactMapValues(\.string))
  }

  private static func status(forSessionState state: String) -> ClaudeStatus? {
    switch state {
    case "running": .busy
    case "requires_action": .needsInput
    case "idle": .idle
    default: nil
    }
  }

  private static func outcome(of result: ClaudeWireMessage.TurnResult) -> AgentTurnOutcome {
    if result.terminalReason?.hasPrefix("aborted") == true {
      return .stopped
    }

    return result.isError ? .failed(message: result.text ?? "") : .completed
  }
}
