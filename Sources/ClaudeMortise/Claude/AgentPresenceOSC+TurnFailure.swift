import Foundation

nonisolated extension AgentPresenceOSC {
  static let turnFailureKind = "failure"

  public static func isTurnFailureMetadata(_ metadata: String) -> Bool {
    parseFields(metadata)?[Substring(kindField)] == Substring(turnFailureKind)
  }

  public static func parseTurnFailureChunk(id: String, metadata: String) -> MailChunk? {
    parseChunk(id: id, metadata: metadata, kind: turnFailureKind)
  }

  static func emitLastMessageTurnFailureShell(fallback: String) -> String {
    emitLastMessageShell(kind: turnFailureKind, fallback: fallback)
  }
}
