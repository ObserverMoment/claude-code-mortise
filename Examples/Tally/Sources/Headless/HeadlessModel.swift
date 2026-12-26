import ClaudeMortise
import ClaudeMortiseHeadless
import Foundation
import Observation

@MainActor
@Observable
final class HeadlessModel {
  nonisolated struct LaunchChoices {
    var folder = TallyFile.folder.path(percentEncoded: false)
    var accountFolder = ""
    var name = ""
    var resumesByName = false
    var modelID = "haiku"
    var clientLabel = ""
  }

  nonisolated struct Entry: Identifiable, Equatable {
    enum Kind: Equatable {
      case you
      case claude
      case tool(ToolState)
      case turnCutShort
    }

    enum ToolState: Equatable {
      case running
      case succeeded
      case failed
    }

    var id: String
    var kind: Kind
    var text: String
  }

  private static let clientLabelVariable = "CLAUDE_CODE_ENTRYPOINT"

  var choices = LaunchChoices()
  var draft = ""

  private(set) var isRunning = false
  private(set) var entries: [Entry] = []
  private(set) var status: ClaudeStatus?
  private(set) var sessionName = ""
  private(set) var account = AgentAccount()
  private(set) var models: [AgentModelChoice] = []
  private(set) var modelID = ""
  private(set) var effort = ""
  private(set) var permissionMode = ""
  private(set) var percentUsedByWindow: [String: Double] = [:]
  private(set) var end: AgentSessionEnd?

  private var permissions: [AgentPermissionRequest] = []
  private var questions: [AgentQuestionRequest] = []
  private var plans: [AgentPlanProposal] = []

  @ObservationIgnored private var commands: AsyncStream<AgentSessionCommand>.Continuation?

  var permission: AgentPermissionRequest? { permissions.first }
  var question: AgentQuestionRequest? { questions.first }
  var plan: AgentPlanProposal? { plans.first }

  var isTurnRunning: Bool {
    status == .busy || status == .needsInput
  }

  var modelChoice: AgentModelChoice? {
    models.first { $0.id == modelID || $0.resolvedID == modelID }
  }

  var effortLevels: [String] {
    modelChoice?.effortLevels ?? []
  }

  var usageSummary: String {
    percentUsedByWindow.sorted { $0.key < $1.key }
      .map { window, percentUsed in
        let share = (percentUsed / 100).formatted(.percent.precision(.fractionLength(1)))

        return "\(window.replacing("_", with: " ")) \(share)"
      }
      .joined(separator: " · ")
  }

  func start() {
    let session = HeadlessSessionClient.live.start(launch)
    let (commands, continuation) = AsyncStream<AgentSessionCommand>.makeStream()

    forgetLastSession()
    self.commands = continuation
    isRunning = true

    Task {
      for await command in commands {
        await session.send(command)
      }
    }

    Task {
      for await event in session.events {
        apply(event)
      }
    }
  }

  func sendDraft() {
    let message = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty else { return }

    draft = ""
    entries.append(Entry(id: UUID().uuidString, kind: .you, text: message))
    commands?.yield(.message(message))
  }

  func stopTurn() {
    commands?.yield(.stopTurn)
  }

  func answer(_ answer: AgentPermissionAnswer, to request: AgentPermissionRequest) {
    withdraw(request.id)
    commands?.yield(.answerPermission(requestID: request.id, answer))
  }

  func answer(_ answer: AgentQuestionAnswer, to request: AgentQuestionRequest) {
    withdraw(request.id)
    commands?.yield(.answerQuestion(requestID: request.id, answer))
  }

  func answer(_ answer: AgentPlanAnswer, to proposal: AgentPlanProposal) {
    withdraw(proposal.id)
    commands?.yield(.answerPlan(requestID: proposal.id, answer))
  }

  func choose(modelID: String) {
    commands?.yield(.setModel(modelID))
  }

  func choose(effort: String) {
    commands?.yield(.setEffort(effort))
  }

  func rename(to name: String) {
    commands?.yield(.rename(name))
  }

  func endSession() {
    commands?.yield(.endSession)
  }

  private var launch: AgentSessionLaunch {
    AgentSessionLaunch(
      workingDirectory: URL(filePath: choices.folder),
      configDirectory: choices.accountFolder.isEmpty
        ? nil : URL(filePath: NSString(string: choices.accountFolder).expandingTildeInPath),
      conversation: choices.resumesByName ? .resumed(idOrName: choices.name) : .new(id: UUID()),
      name: choices.resumesByName || choices.name.isEmpty ? nil : choices.name,
      model: choices.modelID.isEmpty ? nil : choices.modelID,
      extraEnvironment: choices.clientLabel.isEmpty ? [:] : [Self.clientLabelVariable: choices.clientLabel]
    )
  }

  private func forgetLastSession() {
    entries = []
    status = nil
    sessionName = choices.name
    account = AgentAccount()
    models = []
    modelID = ""
    effort = ""
    permissionMode = ""
    percentUsedByWindow = [:]
    permissions = []
    questions = []
    plans = []
    end = nil
  }

  private func apply(_ event: AgentSessionEvent) {
    switch event {
    case .replyText(let reply): show(Entry(id: reply.id, kind: .claude, text: reply.text))
    case .toolStarted(let call): toolStarted(call)
    case .toolEnded(let callID, let succeeded): toolEnded(callID, succeeded: succeeded)
    case .permissionRequested(let request): permissions.append(request)
    case .questionAsked(let request): questions.append(request)
    case .planProposed(let proposal): plans.append(proposal)
    case .requestWithdrawn(let requestID): withdraw(requestID)
    case .turnEnded(let outcome): turnEnded(outcome)
    case .subagentStarted(let subagent): subagentStarted(subagent)
    case .subagentEnded(let id): toolEnded(id, succeeded: true)
    case .messageReceived, .messageTakenUp, .messageFromElsewhereReceived, .messageFromElsewhereTakenUp,
      .messageFromElsewhereCancelled, .toDoChanged, .backgroundWorkChanged, .conversationCompacted,
      .conversationStartedAfresh, .permissionModeRefused, .remoteControlChanged:
      return
    case .started, .statusChanged, .modelChanged, .effortChanged, .permissionModeChanged, .renamed, .usageChanged,
      .ended:
      applySessionFact(event)
    }
  }

  private func applySessionFact(_ event: AgentSessionEvent) {
    switch event {
    case .started(let start): started(start)
    case .statusChanged(let status): self.status = status
    case .modelChanged(let modelID): self.modelID = modelID
    case .effortChanged(let effort): self.effort = effort
    case .permissionModeChanged(let mode): permissionMode = mode
    case .renamed(let name): sessionName = name
    case .usageChanged(let limit): usageChanged(limit)
    case .ended(let end): sessionEnded(end)
    case .messageReceived, .messageTakenUp, .messageFromElsewhereReceived, .messageFromElsewhereTakenUp,
      .messageFromElsewhereCancelled, .replyText, .toolStarted, .toolEnded, .toDoChanged, .subagentStarted,
      .subagentEnded, .backgroundWorkChanged, .permissionRequested, .questionAsked, .planProposed, .requestWithdrawn,
      .turnEnded, .conversationCompacted, .conversationStartedAfresh, .permissionModeRefused, .remoteControlChanged:
      return
    }
  }

  private func started(_ start: AgentSessionStart) {
    account = start.account
    models = start.models
    permissionMode = start.permissionMode ?? ""
    commands?.yield(.readUsage)
  }

  private func toolStarted(_ call: AgentToolCall) {
    let line = [call.name, call.detail].compactMap(\.self).joined(separator: "  ")

    show(Entry(id: call.id, kind: .tool(.running), text: line))
  }

  private func subagentStarted(_ subagent: AgentSubagent) {
    let line = ["Sub-agent", subagent.type].compactMap(\.self).joined(separator: "  ")

    show(Entry(id: subagent.id, kind: .tool(.running), text: line))
  }

  private func show(_ entry: Entry) {
    guard let index = entries.lastIndex(where: { $0.id == entry.id }) else {
      entries.append(entry)
      return
    }

    entries[index] = entry
  }

  private func toolEnded(_ callID: String, succeeded: Bool) {
    guard let index = entries.lastIndex(where: { $0.id == callID }) else { return }

    entries[index].kind = .tool(succeeded ? .succeeded : .failed)
  }

  private func withdraw(_ requestID: String) {
    permissions.removeAll { $0.id == requestID }
    questions.removeAll { $0.id == requestID }
    plans.removeAll { $0.id == requestID }
  }

  private func usageChanged(_ limit: AgentUsageLimit) {
    guard let percentUsed = limit.percentUsed else { return }

    percentUsedByWindow[limit.window] = percentUsed
  }

  private func turnEnded(_ outcome: AgentTurnOutcome) {
    commands?.yield(.readUsage)

    switch outcome {
    case .completed: return
    case .stopped: entries.append(Entry(id: UUID().uuidString, kind: .turnCutShort, text: "Stopped"))
    case .failed(let message), .signInRefused(let message):
      entries.append(Entry(id: UUID().uuidString, kind: .turnCutShort, text: message))
    }
  }

  private func sessionEnded(_ end: AgentSessionEnd) {
    self.end = end
    isRunning = false
    status = nil
    commands?.finish()
    commands = nil
  }
}
