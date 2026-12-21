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
    var model = "haiku"
    var clientLabel = ""
  }

  nonisolated struct Entry: Identifiable, Equatable {
    enum Kind: Equatable {
      case you
      case claude
      case tool(succeeded: Bool?)
      case turnEnd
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
  private(set) var model = ""
  private(set) var effort = ""
  private(set) var permissionMode = ""
  private(set) var percentUsedByWindow: [String: Double] = [:]
  private(set) var permission: AgentPermissionRequest?
  private(set) var question: AgentQuestionRequest?
  private(set) var plan: AgentPlanProposal?
  private(set) var end: AgentSessionEnd?

  @ObservationIgnored private var commands: AsyncStream<AgentSessionCommand>.Continuation?

  var modelChoice: AgentModelChoice? {
    models.first { $0.id == model || $0.resolvedID == model }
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
    commands?.yield(.send(message))
  }

  func stopTurn() {
    commands?.yield(.stop)
  }

  func answer(_ answer: AgentPermissionAnswer, to request: AgentPermissionRequest) {
    permission = nil
    commands?.yield(.answerPermission(requestID: request.id, answer))
  }

  func answer(_ answer: AgentQuestionAnswer, to request: AgentQuestionRequest) {
    question = nil
    commands?.yield(.answerQuestion(requestID: request.id, answer))
  }

  func answer(_ answer: AgentPlanAnswer, to proposal: AgentPlanProposal) {
    plan = nil
    commands?.yield(.answerPlan(requestID: proposal.id, answer))
  }

  func choose(model: String) {
    commands?.yield(.setModel(model))
  }

  func choose(effort: String) {
    commands?.yield(.setEffort(effort))
  }

  func rename(to name: String) {
    commands?.yield(.rename(name))
  }

  func endSession() {
    commands?.yield(.end)
  }

  private var launch: AgentSessionLaunch {
    AgentSessionLaunch(
      workingDirectory: URL(filePath: choices.folder),
      configDirectory: choices.accountFolder.isEmpty
        ? nil : URL(filePath: NSString(string: choices.accountFolder).expandingTildeInPath),
      conversation: choices.resumesByName ? .resumed(idOrName: choices.name) : .new(id: UUID()),
      name: choices.resumesByName || choices.name.isEmpty ? nil : choices.name,
      model: choices.model.isEmpty ? nil : choices.model,
      extraEnvironment: choices.clientLabel.isEmpty ? [:] : [Self.clientLabelVariable: choices.clientLabel]
    )
  }

  private func forgetLastSession() {
    entries = []
    status = nil
    sessionName = choices.name
    account = AgentAccount()
    models = []
    model = ""
    effort = ""
    permissionMode = ""
    percentUsedByWindow = [:]
    permission = nil
    question = nil
    plan = nil
    end = nil
  }

  private func apply(_ event: AgentSessionEvent) {
    switch event {
    case .replyText(let reply): show(Entry(id: reply.id, kind: .claude, text: reply.text))
    case .toolStarted(let call):
      let line = [call.name, call.detail].compactMap(\.self).joined(separator: "  ")
      show(Entry(id: call.id, kind: .tool(succeeded: nil), text: line))
    case .toolEnded(let callID, let succeeded): toolEnded(callID, succeeded: succeeded)
    case .permissionRequested(let request): permission = request
    case .questionAsked(let request): question = request
    case .planProposed(let proposal): plan = proposal
    case .requestWithdrawn(let requestID): withdraw(requestID)
    case .turnEnded(let outcome): turnEnded(outcome)
    default: applySessionFact(event)
    }
  }

  private func applySessionFact(_ event: AgentSessionEvent) {
    switch event {
    case .started(let start):
      account = start.account
      models = start.models
      permissionMode = start.permissionMode ?? ""
      commands?.yield(.readUsage)
    case .statusChanged(let status): self.status = status
    case .modelChanged(let model): self.model = model
    case .effortChanged(let effort): self.effort = effort
    case .permissionModeChanged(let mode): permissionMode = mode
    case .renamed(let name): sessionName = name
    case .usageChanged(let limit): usageChanged(limit)
    case .ended(let end): sessionEnded(end)
    default: return
    }
  }

  private func show(_ entry: Entry) {
    guard let index = entries.firstIndex(where: { $0.id == entry.id }) else {
      entries.append(entry)
      return
    }

    entries[index] = entry
  }

  private func toolEnded(_ callID: String, succeeded: Bool) {
    guard let index = entries.firstIndex(where: { $0.id == callID }) else { return }

    entries[index].kind = .tool(succeeded: succeeded)
  }

  private func withdraw(_ requestID: String) {
    if permission?.id == requestID { permission = nil }
    if question?.id == requestID { question = nil }
    if plan?.id == requestID { plan = nil }
  }

  private func usageChanged(_ limit: AgentUsageLimit) {
    guard let percentUsed = limit.percentUsed else { return }

    percentUsedByWindow[limit.window] = percentUsed
  }

  private func turnEnded(_ outcome: AgentTurnOutcome) {
    commands?.yield(.readUsage)

    switch outcome {
    case .completed: return
    case .stopped: entries.append(Entry(id: UUID().uuidString, kind: .turnEnd, text: "Stopped"))
    case .failed(let message): entries.append(Entry(id: UUID().uuidString, kind: .turnEnd, text: message))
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
