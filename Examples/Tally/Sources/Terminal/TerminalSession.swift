import ClaudeMortise
import Foundation
import Observation

@MainActor
@Observable
final class TerminalSession {
  enum AgentState {
    case notRunning
    case working
    case needsInput
    case idle

    init?(_ event: HookEvent) {
      switch event {
      case .busy, .promptSubmitted, .compacting: self = .working
      case .awaitingInput: self = .needsInput
      case .sessionStart, .idle, .background, .error: self = .idle
      case .sessionEnd: self = .notRunning
      case .modelSwitched: return nil
      }
    }

    var title: String {
      switch self {
      case .notRunning: "Claude is not running"
      case .working: "Claude is working"
      case .needsInput: "Claude needs you"
      case .idle: "Claude is idle"
      }
    }

    var symbol: String {
      switch self {
      case .notRunning: "moon.zzz"
      case .working: "ellipsis.circle"
      case .needsInput: "exclamationmark.bubble"
      case .idle: "checkmark.circle"
      }
    }
  }

  private static let surfaceIDKey = "terminalSurfaceID"

  private(set) var agentState = AgentState.notRunning

  let surfaceID: UUID
  let workingDirectory: String
  let environment: [String: String]
  let command: String?
  let commandWrapper: [String]

  @ObservationIgnored private var initialInput: String?
  @ObservationIgnored private var lastEvent: HookEvent?
  @ObservationIgnored private let watchers = ZmxSessionWatcherRegistry()

  init(workingDirectory: URL, socketPath: String?) {
    surfaceID = Self.persistentSurfaceID()
    self.workingDirectory = workingDirectory.path(percentEncoded: false)
    environment = MortiseApp.host.tabEnvironment(socketPath: socketPath)

    let sessionID = ZmxSessionID.make(surfaceID: surfaceID)
    let launch = ZmxAttach.resolveLaunch(
      executablePath: ZmxClient.live.executableURL()?.path(percentEncoded: false),
      sessionID: sessionID,
      command: nil
    )
    command = launch.command
    commandWrapper = launch.commandWrapper
    initialInput = Self.sessionIsRunning(sessionID) ? nil : "claude\n"

    watchers.onOSCSequence = { [weak self] _, sequence in self?.receive(sequence) }
  }

  func surfaceStarted() {
    watchers.restart(surfaceID: surfaceID)
  }

  func takeInitialInput() -> String? {
    defer { initialInput = nil }
    return initialInput
  }

  func stop() {
    watchers.stopAll()
  }

  private func receive(_ sequence: ZmxOSCSequence) {
    guard case .context(let id, let metadata)? = TerminalSignal(sequence),
      let signal = AgentPresenceOSC.parse(id: id, metadata: metadata),
      let event = HookEvent(rawValue: signal.eventRawValue)
    else { return }

    // The SessionEnd hook sends idle after session_end, which must not bring Claude back to life.
    let isQuietAfterSessionEnd = lastEvent == .sessionEnd && (event == .idle || event == .background)
    guard !isQuietAfterSessionEnd else { return }

    lastEvent = event
    guard let state = AgentState(event) else { return }

    agentState = state
  }

  private static func persistentSurfaceID() -> UUID {
    let defaults = UserDefaults.standard
    if let stored = defaults.string(forKey: surfaceIDKey).flatMap(UUID.init(uuidString:)) { return stored }

    let surfaceID = UUID()
    defaults.set(surfaceID.uuidString, forKey: surfaceIDKey)
    return surfaceID
  }

  private static func sessionIsRunning(_ sessionID: String) -> Bool {
    FileManager.default.fileExists(atPath: "\(ZmxSocketBudget.socketDir())/\(sessionID)")
  }
}
