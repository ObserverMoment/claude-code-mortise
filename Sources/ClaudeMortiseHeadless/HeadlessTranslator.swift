import ClaudeMortise
import Foundation

nonisolated struct HeadlessTranslator: Sendable {
  static let denialThatStopsTheTurn = "The user doesn't want to proceed with this tool use."
  static let declinedQuestion = "The user declined to answer."
  static let rejectedPlan = "The user wants to keep planning."

  enum ToDoReport: Equatable, Sendable {
    case toolInput(WireJSON)
    case toolResult

    init?(toolName: String, input: WireJSON) {
      switch toolName {
      case AgentPresenceOSC.todoWriteToolName, AgentPresenceOSC.taskUpdateToolName: self = .toolInput(input)
      case AgentPresenceOSC.taskCreateToolName: self = .toolResult
      default: return nil
      }
    }
  }

  private let makeMessageID: @Sendable () -> String
  private var sentControlRequestCount = 0
  private var isTurnRunning = false
  private var messageThatOpenedTheTurn: String?
  private var messageBeingTakenBack: String?
  private var toDoReportsByCallID: [String: ToDoReport] = [:]
  private var runningSubagentIDs: Set<String> = []
  private var openAsksByRequestID: [String: ClaudeWireMessage.Ask] = [:]
  private var streamedTextByReplyID: [String: String] = [:]
  private var unfinishedReplyIDsByMessageID: [String: [String]] = [:]
  private var unstreamedReplyCount = 0
  private var unannouncedCallIDs: Set<String> = []
  private var model: String?
  private var effort: String?
  private var permissionMode: String?

  static let newMessageID: @Sendable () -> String = { UUID().uuidString.lowercased() }

  init(makeMessageID: @escaping @Sendable () -> String = newMessageID) {
    self.makeMessageID = makeMessageID
  }
}

nonisolated extension HeadlessTranslator {
  mutating func openingLines() -> [String] {
    [controlRequest(ClaudeWireLine.initialize), controlRequest(ClaudeWireLine.readSettings)]
  }

  mutating func lines(for command: AgentSessionCommand) -> [String] {
    switch command {
    case .message(let text, let images):
      [userMessage(text, images: images)]
    case .stopTurn:
      [controlRequest(ClaudeWireLine.interrupt)]
    case .takeBackMessage:
      takeBackLines()
    case .answerPermission(let requestID, let answer):
      answerLines(to: requestID, of: .permission) { Self.permissionAnswer(answer, to: $0) }
    case .answerQuestion(let requestID, let answer):
      answerLines(to: requestID, of: .question) { Self.questionAnswer(answer, to: $0) }
    case .answerPlan(let requestID, let answer):
      answerLines(to: requestID, of: .plan) { Self.planAnswer(answer, to: $0) }
    case .setModel(let model):
      [controlRequest(ClaudeWireLine.setModel(model))]
    case .setEffort(let effort):
      [controlRequest(ClaudeWireLine.setEffort(effort)), controlRequest(ClaudeWireLine.readSettings)]
    case .setPermissionMode(let mode):
      [controlRequest(ClaudeWireLine.setPermissionMode(mode))]
    case .rename(let title):
      [controlRequest(ClaudeWireLine.rename(title))]
    case .readUsage:
      [controlRequest(ClaudeWireLine.readUsage)]
    case .endSession:
      []
    }
  }

  mutating func linesAnswering(_ message: ClaudeWireMessage) -> [String] {
    switch message {
    case .unsupportedRequest(let requestID):
      // Claude Code waits for an answer to every request, so one this engine cannot serve is refused.
      return [ClaudeWireLine.refusal(requestID: requestID)]
    case .turnResult:
      guard let messageID = messageBeingTakenBack else { return [] }

      messageBeingTakenBack = nil

      return [controlRequest(ClaudeWireLine.takeBack(messageID: messageID))]
    default:
      return []
    }
  }

  private mutating func userMessage(_ text: String, images: [AgentImage]) -> String {
    let id = makeMessageID()

    if !isTurnRunning {
      messageThatOpenedTheTurn = id
    }

    isTurnRunning = true
    messageBeingTakenBack = nil

    return ClaudeWireLine.userMessage(text, images: images, id: id)
  }

  // Claude Code refuses to cut a conversation mid-turn, so the cut waits for the stopped turn's result.
  private mutating func takeBackLines() -> [String] {
    messageBeingTakenBack = messageThatOpenedTheTurn

    return [controlRequest(ClaudeWireLine.interrupt)]
  }

  private mutating func controlRequest(_ request: WireJSON) -> String {
    sentControlRequestCount += 1

    return ClaudeWireLine.request(id: "mortise-\(sentControlRequestCount)", request)
  }

  private mutating func answerLines(
    to requestID: String, of kind: ClaudeWireMessage.Ask.Kind, answer: (ClaudeWireMessage.Ask) -> WireJSON
  ) -> [String] {
    guard let ask = openAsksByRequestID[requestID], ask.kind == kind else { return [] }

    openAsksByRequestID[requestID] = nil

    return [ClaudeWireLine.answer(requestID: requestID, answer(ask))]
  }

  private static func permissionAnswer(_ answer: AgentPermissionAnswer, to ask: ClaudeWireMessage.Ask) -> WireJSON {
    switch answer {
    case .allowOnce:
      allowing(ask.input)
    case .allowAlways:
      allowing(ask.input).adding(.array(ask.suggestionsThatAlwaysAllow), forKey: "updatedPermissions")
    case .deny:
      denying(denialThatStopsTheTurn, stopsTheTurn: true)
    }
  }

  private static func questionAnswer(_ answer: AgentQuestionAnswer, to ask: ClaudeWireMessage.Ask) -> WireJSON {
    switch answer {
    case .answered(let optionLabelsByQuestion):
      allowing(ask.input.adding(.object(optionLabelsByQuestion.mapValues(answerText)), forKey: "answers"))
    case .declined:
      denying(declinedQuestion, stopsTheTurn: true)
    }
  }

  private static func planAnswer(_ answer: AgentPlanAnswer, to ask: ClaudeWireMessage.Ask) -> WireJSON {
    switch answer {
    case .approved: allowing(ask.input)
    case .revise(let note): denying(note, stopsTheTurn: false)
    case .rejected: denying(rejectedPlan, stopsTheTurn: true)
    }
  }

  private static func answerText(_ optionLabels: [String]) -> WireJSON {
    .string(optionLabels.joined(separator: ", "))
  }

  private static func allowing(_ input: WireJSON) -> WireJSON {
    ["behavior": "allow", "updatedInput": input]
  }

  private static func denying(_ message: String, stopsTheTurn: Bool) -> WireJSON {
    ["behavior": "deny", "message": .string(message), "interrupt": .bool(stopsTheTurn)]
  }
}

nonisolated extension HeadlessTranslator {
  mutating func events(for message: ClaudeWireMessage) -> [AgentSessionEvent] {
    switch message {
    case .sessionStarted, .settingsApplied, .modelSet, .permissionMode, .turnOpened:
      return settingEvents(for: message)
    case .ask(let ask):
      openAsksByRequestID[ask.requestID] = ask
      return [Self.askEvent(ask)]
    case .askWithdrawn(let requestID):
      openAsksByRequestID[requestID] = nil
      return [.requestWithdrawn(requestID: requestID)]
    case .unsupportedRequest:
      return []
    case .sessionState(let state):
      guard let status = Self.status(forSessionState: state) else { return [] }

      isTurnRunning = isTurnRunning || status == .busy

      return [.statusChanged(status)]
    case .title(let title):
      return [.renamed(title)]
    case .textDelta(let messageID, let blockIndex, let text):
      return [streamedReply(messageID: messageID, blockIndex: blockIndex, adding: text)]
    case .assistant(let assistant):
      return assistantEvents(assistant)
    case .toolResults(let results):
      return results.flatMap { toolEndEvents($0) }
    case .subagentStarted(let subagent):
      runningSubagentIDs.insert(subagent.id)
      return [.subagentStarted(subagent)]
    case .taskEnded(let id):
      guard runningSubagentIDs.remove(id) != nil else { return [] }

      return [.subagentEnded(id: id)]
    case .turnResult(let result):
      forgetTurn()
      return [.turnEnded(Self.outcome(of: result))]
    case .usageLimits(let limits):
      return limits.map(AgentSessionEvent.usageChanged)
    }
  }

  private mutating func settingEvents(for message: ClaudeWireMessage) -> [AgentSessionEvent] {
    switch message {
    case .sessionStarted(let start):
      permissionMode = start.permissionMode
      return [.started(start)]
    case .settingsApplied(let appliedModel, let effort):
      let startingModel = model == nil ? appliedModel : nil

      return change(\.model, to: startingModel, event: AgentSessionEvent.modelChanged)
        + change(\.effort, to: effort, event: AgentSessionEvent.effortChanged)
    case .modelSet(let model), .turnOpened(let model):
      return change(\.model, to: model, event: AgentSessionEvent.modelChanged)
    case .permissionMode(let mode):
      return change(\.permissionMode, to: mode, event: AgentSessionEvent.permissionModeChanged)
    case .ask, .askWithdrawn, .unsupportedRequest, .sessionState, .title, .textDelta, .assistant, .toolResults,
      .subagentStarted, .taskEnded, .turnResult, .usageLimits:
      return []
    }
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

    if streamedTextByReplyID[replyID] == nil {
      unfinishedReplyIDsByMessageID[messageID, default: []].append(replyID)
    }

    let textSoFar = (streamedTextByReplyID[replyID] ?? "") + text
    streamedTextByReplyID[replyID] = textSoFar

    return .replyText(AgentReplyText(id: replyID, text: textSoFar, isComplete: false))
  }

  private mutating func assistantEvents(_ assistant: ClaudeWireMessage.Assistant) -> [AgentSessionEvent] {
    guard !assistant.isAPIError else { return [] }

    var events: [AgentSessionEvent] = []

    for block in assistant.blocks {
      switch block {
      case .text(let text):
        guard assistant.subagentID == nil else { continue }

        events.append(.replyText(AgentReplyText(id: takeReplyID(finishing: assistant), text: text, isComplete: true)))
      case .toolUse(let id, let name, _) where AgentPresenceOSC.unannouncedTools.contains(name):
        unannouncedCallIDs.insert(id)
      case .toolUse(let id, let name, let input):
        toDoReportsByCallID[id] = ToDoReport(toolName: name, input: input)
        events.append(
          .toolStarted(
            AgentToolCall(id: id, name: name, detail: Self.detail(of: input), subagentID: assistant.subagentID)
          )
        )
      }
    }

    return events
  }

  private mutating func toolEndEvents(_ result: ClaudeWireMessage.ToolResult) -> [AgentSessionEvent] {
    let toDoEvents = toDoChange(reportedBy: result)

    guard !unannouncedCallIDs.contains(result.callID) else { return [] }

    return [.toolEnded(callID: result.callID, succeeded: !result.isError)] + toDoEvents
  }

  private mutating func toDoChange(reportedBy result: ClaudeWireMessage.ToolResult) -> [AgentSessionEvent] {
    guard let report = toDoReportsByCallID.removeValue(forKey: result.callID) else { return [] }

    let wasRefusedByTheTool = result.report?["success"]?.bool == false
    guard !result.isError, !wasRefusedByTheTool else { return [] }

    switch report {
    case .toolInput(let input): return [.toDoChanged(reportJSON: input.encodedLine)]
    case .toolResult: return result.report.map { [.toDoChanged(reportJSON: $0.encodedLine)] } ?? []
    }
  }

  private mutating func takeReplyID(finishing assistant: ClaudeWireMessage.Assistant) -> String {
    guard let streamedID = unfinishedReplyIDsByMessageID[assistant.messageID]?.first else {
      unstreamedReplyCount += 1

      return "\(assistant.messageID)/unstreamed-\(unstreamedReplyCount)"
    }

    unfinishedReplyIDsByMessageID[assistant.messageID]?.removeFirst()
    streamedTextByReplyID[streamedID] = nil

    return streamedID
  }

  private mutating func forgetTurn() {
    isTurnRunning = false
    messageThatOpenedTheTurn = nil
    streamedTextByReplyID = [:]
    unfinishedReplyIDsByMessageID = [:]
    unstreamedReplyCount = 0
    unannouncedCallIDs = []
  }
}

nonisolated extension HeadlessTranslator {
  private static func askEvent(_ ask: ClaudeWireMessage.Ask) -> AgentSessionEvent {
    switch ask.kind {
    case .question:
      .questionAsked(
        AgentQuestionRequest(id: ask.requestID, questions: (ask.input["questions"]?.array ?? []).map(question))
      )
    case .plan:
      .planProposed(AgentPlanProposal(id: ask.requestID, plan: ask.input["plan"]?.string ?? ""))
    case .permission:
      .permissionRequested(
        AgentPermissionRequest(
          id: ask.requestID,
          toolCallID: ask.toolCallID,
          toolName: ask.toolName,
          detail: permissionDetail(of: ask),
          alwaysAllowRules: ask.suggestionsThatAlwaysAllow.flatMap(ruleSummaries)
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

  private static func ruleSummaries(_ suggestion: WireJSON) -> [String] {
    (suggestion["rules"]?.array ?? []).map { rule in
      let toolName = rule["toolName"]?.string ?? ""

      return rule["ruleContent"]?.string.map { "\(toolName)(\($0))" } ?? toolName
    }
  }

  private static let outsideToolPrefix = "mcp__"

  // One field can stand for a Claude Code tool's input. An outside tool's fields are unknown, so all are shown.
  private static func permissionDetail(of ask: ClaudeWireMessage.Ask) -> String? {
    let members = ask.input.members ?? [:]
    let wholeInput = members.isEmpty ? nil : ask.input.encodedLine

    guard !ask.toolName.hasPrefix(outsideToolPrefix) else { return wholeInput }

    return AgentPresenceOSC.permissionDetail(in: members.compactMapValues(\.string)) ?? wholeInput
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
