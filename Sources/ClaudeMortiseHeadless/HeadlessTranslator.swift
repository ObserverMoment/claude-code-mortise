import ClaudeMortise
import Foundation

nonisolated struct HeadlessTranslator: Sendable {
  static let denialThatStopsTheTurn = "The user doesn't want to proceed with this tool use."
  static let declinedQuestion = "The user declined to answer."
  static let rejectedPlan = "The user wants to keep planning."

  enum ToDoReportSource: Equatable, Sendable {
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

  // An app that joins a kept session sees only the answer to a request, so the request's id says what it asked.
  private enum RemoteControlRequest: String, CaseIterable {
    case turnOn = "mortise-remote-control-on-"
    case turnOff = "mortise-remote-control-off-"

    init?(withID requestID: String) {
      guard let request = Self.allCases.first(where: { requestID.hasPrefix($0.rawValue) }) else { return nil }

      self = request
    }
  }

  private let replyTool: AgentReplyTool?
  private let questionToolName: String?
  private let toolsReportedWithTheirInput: Set<String>
  private let makeMessageID: @Sendable () -> String
  private var sentControlRequestCount = 0
  private var idOfMessageRunningItsTurn: String?
  private var idOfMessageBeingTakenBack: String?
  private var textsOfMessagesNotTakenUpByID: [String: String] = [:]
  private var idsOfMessagesWaitingFromElsewhere: Set<String> = []
  private var isTurnOpen = false
  private var isTurnRefusedForItsSignIn = false
  // A sub-agent's call can end after the turn that started it, so a source waits for its call, not its turn.
  private var toDoReportSourcesByCallID: [String: ToDoReportSource] = [:]
  private var runningSubagentsByID: [String: AgentSubagent] = [:]
  private var isBackgroundWorkRunning = false
  private var openAsksByRequestID: [String: ClaudeWireMessage.Ask] = [:]
  private var streamedTextByReplyID: [String: String] = [:]
  private var unfinishedReplyIDsByMessageID: [String: [String]] = [:]
  private var unstreamedReplyCount = 0
  private var unannouncedCallIDs: Set<String> = []
  private var start: AgentSessionStart?
  private var status: ClaudeStatus?
  private var model: String?
  private var effort: String?
  private var permissionMode: String?
  private var permissionModesAskedForByRequestID: [String: String] = [:]
  private var isWaitingForTheIDOfTheConversationAClearStarted = false
  private var remoteControl: AgentRemoteControl?

  static let newMessageID: @Sendable () -> String = { UUID().uuidString.lowercased() }

  init(
    replyTool: AgentReplyTool? = nil,
    questionToolName: String? = nil,
    toolsReportedWithTheirInput: Set<String> = [],
    makeMessageID: @escaping @Sendable () -> String = newMessageID
  ) {
    self.replyTool = replyTool
    self.questionToolName = questionToolName
    self.toolsReportedWithTheirInput = toolsReportedWithTheirInput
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
      [permissionModeRequest(mode)]
    case .rename(let title):
      [controlRequest(ClaudeWireLine.rename(title))]
    case .readUsage:
      [controlRequest(ClaudeWireLine.readUsage)]
    case .turnOnRemoteControl(let name):
      [remoteControlRequest(.turnOn, ClaudeWireLine.turnOnRemoteControl(name: name))]
    case .turnOffRemoteControl:
      [remoteControlRequest(.turnOff, ClaudeWireLine.turnOffRemoteControl)]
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
      guard let messageID = idOfMessageBeingTakenBack else { return [] }

      idOfMessageBeingTakenBack = nil

      return [controlRequest(ClaudeWireLine.takeBack(messageID: messageID))]
    default:
      return []
    }
  }

  private mutating func userMessage(_ text: String, images: [AgentImage]) -> String {
    idOfMessageBeingTakenBack = nil

    let id = makeMessageID()
    textsOfMessagesNotTakenUpByID[id] = text

    return ClaudeWireLine.userMessage(text, images: images, id: id)
  }

  // Claude Code refuses to cut a conversation mid-turn, so the cut waits for the stopped turn's result.
  private mutating func takeBackLines() -> [String] {
    idOfMessageBeingTakenBack = idOfMessageRunningItsTurn

    return [controlRequest(ClaudeWireLine.interrupt)]
  }

  private mutating func permissionModeRequest(_ mode: String) -> String {
    let requestID = nextControlRequestID()
    permissionModesAskedForByRequestID[requestID] = mode

    return ClaudeWireLine.request(id: requestID, ClaudeWireLine.setPermissionMode(mode))
  }

  private mutating func remoteControlRequest(_ kind: RemoteControlRequest, _ request: WireJSON) -> String {
    ClaudeWireLine.request(id: nextControlRequestID(startingWith: kind.rawValue), request)
  }

  private mutating func controlRequest(_ request: WireJSON) -> String {
    ClaudeWireLine.request(id: nextControlRequestID(), request)
  }

  private mutating func nextControlRequestID(startingWith prefix: String = "mortise-") -> String {
    sentControlRequestCount += 1

    return "\(prefix)\(sentControlRequestCount)"
  }

  private mutating func answerLines(
    to requestID: String, of expectedKind: ClaudeWireMessage.Ask.Kind, answer: (ClaudeWireMessage.Ask) -> WireJSON
  ) -> [String] {
    guard let ask = openAsksByRequestID[requestID], kind(of: ask) == expectedKind else { return [] }

    openAsksByRequestID[requestID] = nil

    return [ClaudeWireLine.answer(requestID: requestID, answer(ask))]
  }

  private static func permissionAnswer(_ answer: AgentPermissionAnswer, to ask: ClaudeWireMessage.Ask) -> WireJSON {
    switch answer {
    case .allowOnce:
      allowing(ask.input)
    case .allowAlways:
      allowing(ask.input).setting(.array(ask.suggestionsThatAlwaysAllow), forKey: "updatedPermissions")
    case .deny:
      denying(denialThatStopsTheTurn, stopsTheTurn: true)
    }
  }

  private static func questionAnswer(_ answer: AgentQuestionAnswer, to ask: ClaudeWireMessage.Ask) -> WireJSON {
    switch answer {
    case .answered(let optionLabelsByQuestion, let note):
      allowing(answered(ask.input, optionLabelsByQuestion, note: note))
    case .declined:
      denying(declinedQuestion, stopsTheTurn: true)
    case .refused(let reason):
      denying(reason, stopsTheTurn: false)
    }
  }

  private static func answered(
    _ input: WireJSON, _ optionLabelsByQuestion: [String: [String]], note: String?
  ) -> WireJSON {
    input
      .setting(.object(optionLabelsByQuestion.mapValues(answerText)), forKey: "answers")
      .setting(note.map(WireJSON.string), forKey: "note")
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
    case .sessionStarted, .settingsApplied, .modelSet, .permissionMode, .permissionModeSet, .requestDone,
      .requestRefused, .remoteControlTurnedOn, .remoteControlFailed, .turnOpened, .conversationCompacted,
      .conversationCleared:
      return eventsAboutTheSessionAsAWhole(for: message)
    case .ask(let ask):
      openAsksByRequestID[ask.requestID] = ask
      return [askEvent(ask)]
    case .askWithdrawn(let requestID):
      openAsksByRequestID[requestID] = nil
      return [.requestWithdrawn(requestID: requestID)]
    case .unsupportedRequest:
      return []
    case .sessionState(let state):
      return statusEvents(forSessionState: state)
    case .messageStepped(let messageID, let step):
      return follow(step, of: messageID)
    case .title(let title):
      return [.renamed(title)]
    case .textDelta(let messageID, let blockIndex, let text):
      return [streamedReply(messageID: messageID, blockIndex: blockIndex, adding: text)]
    case .assistant(let assistant):
      return assistantEvents(assistant)
    case .toolResults(let results):
      return results.flatMap { toolEndEvents($0) }
    case .subagentStarted(let subagent):
      runningSubagentsByID[subagent.id] = subagent
      return [.subagentStarted(subagent)]
    case .taskEnded(let id):
      return taskEndEvents(id)
    case .backgroundTasksChanged(let isWorkRunning):
      return backgroundWorkEvents(isRunning: isWorkRunning)
    case .turnResult(let result):
      let outcome = outcome(of: result)
      forgetTurn()
      return [.turnEnded(outcome)]
    case .usageLimits(let limits):
      return limits.map(AgentSessionEvent.usageChanged)
    }
  }

  private mutating func taskEndEvents(_ id: String) -> [AgentSessionEvent] {
    guard runningSubagentsByID.removeValue(forKey: id) != nil else { return [] }

    return [.subagentEnded(id: id)]
  }

  private mutating func backgroundWorkEvents(isRunning: Bool) -> [AgentSessionEvent] {
    guard isBackgroundWorkRunning != isRunning else { return [] }

    isBackgroundWorkRunning = isRunning
    return [.backgroundWorkChanged(isRunning: isRunning)]
  }

  private mutating func statusEvents(forSessionState state: String) -> [AgentSessionEvent] {
    guard let status = Self.status(forSessionState: state) else { return [] }

    self.status = status

    return [.statusChanged(status)]
  }

  private mutating func eventsAboutTheSessionAsAWhole(for message: ClaudeWireMessage) -> [AgentSessionEvent] {
    switch message {
    case .sessionStarted(let start):
      self.start = start
      permissionMode = start.permissionMode
      return [.started(start)]
    case .settingsApplied(let appliedModel, let effort, let reasonRemoteControlIsNotAllowed):
      let startingModel = model == nil ? appliedModel : nil

      return change(\.model, to: startingModel, event: AgentSessionEvent.modelChanged)
        + change(\.effort, to: effort, event: AgentSessionEvent.effortChanged)
        + eventsAllowingRemoteControl(unless: reasonRemoteControlIsNotAllowed)
    case .modelSet(let model):
      return change(\.model, to: model, event: AgentSessionEvent.modelChanged)
    case .turnOpened(let model, let conversationID):
      isTurnOpen = true
      return change(\.model, to: model, event: AgentSessionEvent.modelChanged)
        + eventIfAClearStartedTheConversation(under: conversationID)
    case .permissionMode(let mode):
      return change(\.permissionMode, to: mode, event: AgentSessionEvent.permissionModeChanged)
    case .permissionModeSet(let mode, let requestID):
      return eventsAnswering(permissionModeRequest: requestID, withTheModeNowSet: mode)
    case .requestDone(let requestID):
      return eventsAnsweringWithNothingMore(remoteControlRequest: requestID)
    case .requestRefused(let requestID, let reason):
      return eventsRefusing(permissionModeRequest: requestID)
        + eventsRefusing(remoteControlRequest: requestID, for: reason)
    case .remoteControlTurnedOn(let address):
      return remoteControlBecame(.connected(address))
    case .remoteControlFailed(let reason):
      return remoteControlFailed(for: reason)
    case .conversationCompacted:
      return [.conversationCompacted]
    case .conversationCleared:
      isWaitingForTheIDOfTheConversationAClearStarted = true
      return []
    case .ask, .askWithdrawn, .unsupportedRequest, .sessionState, .messageStepped, .title, .textDelta, .assistant,
      .toolResults, .subagentStarted, .taskEnded, .backgroundTasksChanged, .turnResult, .usageLimits:
      return []
    }
  }

  // An app that asked for a mode waits for its answer, also when the session was in that mode already.
  private mutating func eventsAnswering(
    permissionModeRequest requestID: String, withTheModeNowSet mode: String
  ) -> [AgentSessionEvent] {
    let modeAskedFor = permissionModesAskedForByRequestID.removeValue(forKey: requestID)
    permissionMode = mode

    guard let modeAskedFor, modeAskedFor != mode else { return [.permissionModeChanged(mode)] }

    return [.permissionModeRefused(modeAskedFor), .permissionModeChanged(mode)]
  }

  private mutating func eventsRefusing(permissionModeRequest requestID: String) -> [AgentSessionEvent] {
    guard let modeAskedFor = permissionModesAskedForByRequestID.removeValue(forKey: requestID) else { return [] }

    return [.permissionModeRefused(modeAskedFor)]
  }

  private mutating func eventsAnsweringWithNothingMore(
    remoteControlRequest requestID: String
  ) -> [AgentSessionEvent] {
    switch RemoteControlRequest(withID: requestID) {
    case .turnOn: remoteControlFailed(for: nil)
    case .turnOff: remoteControlBecame(.off)
    case nil: []
    }
  }

  private mutating func eventsRefusing(
    remoteControlRequest requestID: String, for reason: String?
  ) -> [AgentSessionEvent] {
    switch RemoteControlRequest(withID: requestID) {
    case .turnOn: remoteControlFailed(for: reason)
    case .turnOff: remoteControl.map { [.remoteControlChanged($0)] } ?? []
    case nil: []
    }
  }

  // Every read of the settings carries the reason while there is one, and nothing at all once there is none.
  private mutating func eventsAllowingRemoteControl(unless reason: String?) -> [AgentSessionEvent] {
    if let reason {
      return remoteControl == .notAllowed(reason: reason) ? [] : remoteControlBecame(.notAllowed(reason: reason))
    }

    switch remoteControl {
    case nil, .notAllowed: return remoteControlBecame(.off)
    case .off, .connected, .failed: return []
    }
  }

  // An account that is not allowed Remote Control is refused it too, and must not read as one that may try again.
  private mutating func remoteControlFailed(for reason: String?) -> [AgentSessionEvent] {
    if case .notAllowed = remoteControl { return remoteControl.map { [.remoteControlChanged($0)] } ?? [] }

    return remoteControlBecame(.failed(reason: reason ?? ""))
  }

  private mutating func remoteControlBecame(_ state: AgentRemoteControl) -> [AgentSessionEvent] {
    remoteControl = state

    return [.remoteControlChanged(state)]
  }

  // Claude Code names the conversation a clear starts only on the turn it opens next, never on the clear itself.
  private mutating func eventIfAClearStartedTheConversation(under id: String?) -> [AgentSessionEvent] {
    guard isWaitingForTheIDOfTheConversationAClearStarted, let id else { return [] }

    isWaitingForTheIDOfTheConversationAClearStarted = false

    return [.conversationStartedAfresh(id: id)]
  }

  // A message sent during a turn joins that turn or waits for its own, and only Claude Code knows which.
  private mutating func follow(_ step: ClaudeWireMessage.MessageStep, of messageID: String) -> [AgentSessionEvent] {
    switch step {
    case .received:
      guard let text = textsOfMessagesNotTakenUpByID[messageID] else {
        idsOfMessagesWaitingFromElsewhere.insert(messageID)
        return [.messageFromElsewhereReceived(id: messageID)]
      }

      return [.messageReceived(text)]
    case .takenUp:
      let opensTurn = !isTurnOpen
      isTurnOpen = true
      idOfMessageRunningItsTurn = opensTurn ? messageID : nil

      guard let text = textsOfMessagesNotTakenUpByID.removeValue(forKey: messageID) else {
        idsOfMessagesWaitingFromElsewhere.remove(messageID)
        return [.messageFromElsewhereTakenUp(id: messageID, opensTurn: opensTurn)]
      }

      return [.messageTakenUp(text, opensTurn: opensTurn)]
    case .completed:
      forget(messageID)
      return []
    case .cancelled:
      forget(messageID)
      let wasWaitingFromElsewhere = idsOfMessagesWaitingFromElsewhere.remove(messageID) != nil
      return wasWaitingFromElsewhere ? [.messageFromElsewhereCancelled(id: messageID)] : []
    }
  }

  private mutating func forget(_ messageID: String) {
    textsOfMessagesNotTakenUpByID[messageID] = nil
    if idOfMessageRunningItsTurn == messageID { idOfMessageRunningItsTurn = nil }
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
    if let apiError = assistant.apiError {
      if assistant.subagentID == nil { isTurnRefusedForItsSignIn = apiError == .signInRefused }
      return []
    }

    var events: [AgentSessionEvent] = []

    for block in assistant.blocks {
      switch block {
      case .text(let text):
        guard assistant.subagentID == nil else { continue }

        events.append(.replyText(AgentReplyText(id: takeReplyID(finishing: assistant), text: text, isComplete: true)))
      case .toolUse(let id, let name, _) where isUnannounced(name):
        unannouncedCallIDs.insert(id)
      case .toolUse(let id, let name, let input) where isReplyTool(name, calledBy: assistant):
        unannouncedCallIDs.insert(id)
        events += replyEvents(callID: id, input: input)
      case .toolUse(let id, let name, let input):
        toDoReportSourcesByCallID[id] = ToDoReportSource(toolName: name, input: input)
        events.append(
          .toolStarted(
            AgentToolCall(
              id: id, name: name, detail: Self.detail(of: input), subagentID: assistant.subagentID,
              inputJSON: toolsReportedWithTheirInput.contains(name) ? input.encodedLine : nil
            )
          )
        )
      }
    }

    return events
  }

  private func isUnannounced(_ toolName: String) -> Bool {
    toolName == questionToolName || AgentPresenceOSC.unannouncedTools.contains(toolName)
  }

  private func isReplyTool(_ name: String, calledBy assistant: ClaudeWireMessage.Assistant) -> Bool {
    let isMainAgent = assistant.subagentID == nil

    return isMainAgent && name == replyTool?.name
  }

  private func replyEvents(callID: String, input: WireJSON) -> [AgentSessionEvent] {
    guard let replyTool, let text = input[replyTool.textArgument]?.string, !text.allSatisfy(\.isWhitespace)
    else { return [] }

    return [.replyText(AgentReplyText(id: callID, text: text, isComplete: true))]
  }

  private mutating func toolEndEvents(_ result: ClaudeWireMessage.ToolResult) -> [AgentSessionEvent] {
    guard !unannouncedCallIDs.contains(result.callID) else { return [] }

    return [.toolEnded(callID: result.callID, succeeded: !result.isError)] + toDoChange(reportedBy: result)
  }

  private mutating func toDoChange(reportedBy result: ClaudeWireMessage.ToolResult) -> [AgentSessionEvent] {
    guard let source = toDoReportSourcesByCallID.removeValue(forKey: result.callID) else { return [] }

    let wasRefusedByTheTool = result.structuredResult?["success"]?.bool == false
    guard !result.isError, !wasRefusedByTheTool else { return [] }

    let report: WireJSON? =
      switch source {
      case .toolInput(let input): input
      case .toolResult: result.structuredResult
      }

    return report.map { [.toDoChanged(reportJSON: $0.encodedLine)] } ?? []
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
    isTurnOpen = false
    isTurnRefusedForItsSignIn = false
    streamedTextByReplyID = [:]
    unfinishedReplyIDsByMessageID = [:]
    unstreamedReplyCount = 0
    unannouncedCallIDs = []
  }
}

nonisolated extension HeadlessTranslator {
  mutating func forgetAsks(answered requestIDs: [String]) {
    for requestID in requestIDs {
      openAsksByRequestID[requestID] = nil
    }
  }

  // Sub-agents and asks are sorted, so an app that joins hears them in the same order every time.
  var standingEvents: [AgentSessionEvent] {
    let sessionFacts: [AgentSessionEvent] = [
      start.map(AgentSessionEvent.started), model.map(AgentSessionEvent.modelChanged),
      effort.map(AgentSessionEvent.effortChanged), permissionMode.map(AgentSessionEvent.permissionModeChanged),
      remoteControl.map(AgentSessionEvent.remoteControlChanged),
      isBackgroundWorkRunning ? .backgroundWorkChanged(isRunning: true) : nil,
      status.map(AgentSessionEvent.statusChanged),
    ].compactMap(\.self)
    let subagents = runningSubagentsByID.values.sorted { $0.id < $1.id }.map(AgentSessionEvent.subagentStarted)
    let asks = openAsksByRequestID.values.sorted { $0.requestID < $1.requestID }.map(askEvent)

    return sessionFacts + subagents + asks
  }
}

nonisolated extension HeadlessTranslator {
  private func kind(of ask: ClaudeWireMessage.Ask) -> ClaudeWireMessage.Ask.Kind {
    ask.toolName == questionToolName ? .question : ask.kindByClaudesOwnTools
  }

  private func askEvent(_ ask: ClaudeWireMessage.Ask) -> AgentSessionEvent {
    switch kind(of: ask) {
    case .question:
      .questionAsked(
        AgentQuestionRequest(
          id: ask.requestID,
          questions: (ask.input["questions"]?.array ?? []).map(Self.question),
          toolName: ask.toolName,
          subagentID: ask.subagentID,
          inputJSON: ask.input.encodedLine
        )
      )
    case .plan:
      .planProposed(AgentPlanProposal(id: ask.requestID, plan: ask.input["plan"]?.string ?? ""))
    case .permission:
      .permissionRequested(
        AgentPermissionRequest(
          id: ask.requestID,
          toolCallID: ask.toolCallID,
          toolName: ask.toolName,
          detail: Self.permissionDetail(of: ask),
          alwaysAllowRules: ask.suggestionsThatAlwaysAllow.flatMap(Self.ruleSummaries)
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

  private func outcome(of result: ClaudeWireMessage.TurnResult) -> AgentTurnOutcome {
    if result.terminalReason?.hasPrefix("aborted") == true {
      return .stopped
    }

    guard result.isError else { return .completed }

    let message = result.text ?? ""
    return isTurnRefusedForItsSignIn ? .signInRefused(message: message) : .failed(message: message)
  }
}
