public nonisolated struct QuitQuestion: Equatable, Sendable {
  public enum Answer: Equatable, Sendable {
    case closeSessionsAndQuit
    case keepRunningAndQuit
    case quit
    case cancel

    public var label: String {
      switch self {
      case .closeSessionsAndQuit: "Close Sessions and Quit"
      case .keepRunningAndQuit: "Keep Running and Quit"
      case .quit: "Quit"
      case .cancel: "Cancel"
      }
    }
  }

  public static let mostSessionsNamed = 8

  public var appName: String
  public var openSessions: [OpenSession]
  public var warning: String?
  public var canKeepSessionsRunning: Bool

  public init(
    appName: String = MortiseApp.host.name,
    openSessions: [OpenSession],
    warning: String? = nil,
    canKeepSessionsRunning: Bool = true
  ) {
    self.appName = appName
    self.openSessions = openSessions
    self.warning = warning
    self.canKeepSessionsRunning = canKeepSessionsRunning
  }

  public var title: String {
    switch openSessions.count {
    case 0: "Quit \(appName)?"
    case 1: "Close 1 active session?"
    default: "Close \(openSessions.count) active sessions?"
    }
  }

  public var answers: [Answer] {
    guard !openSessions.isEmpty else { return [.quit, .cancel] }

    return canKeepSessionsRunning
      ? [.closeSessionsAndQuit, .keepRunningAndQuit, .cancel]
      : [.closeSessionsAndQuit, .cancel]
  }

  public var namedSessions: ArraySlice<OpenSession> {
    let namesFit = openSessions.count <= Self.mostSessionsNamed
    return openSessions.prefix(namesFit ? Self.mostSessionsNamed : Self.mostSessionsNamed - 1)
  }

  public var countOfUnnamedSessions: Int { openSessions.count - namedSessions.count }
}

public nonisolated enum QuitPlan: Equatable, Sendable {
  case quit(closingSessions: Bool)
  case ask(QuitQuestion)

  public static func askingIfAnyIsOpen(_ openSessions: [OpenSession]) -> QuitPlan {
    openSessions.isEmpty ? .quit(closingSessions: false) : .ask(QuitQuestion(openSessions: openSessions))
  }
}
