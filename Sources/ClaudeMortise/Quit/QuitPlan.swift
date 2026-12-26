public nonisolated enum QuitPlan: Equatable, Sendable {
  case quit(closingSessions: Bool)
  case ask(QuitQuestion)

  public static func askingIfAnyIsOpen(_ openSessions: [OpenSession]) -> QuitPlan {
    openSessions.isEmpty ? .quit(closingSessions: false) : .ask(QuitQuestion(openSessions: openSessions))
  }
}
