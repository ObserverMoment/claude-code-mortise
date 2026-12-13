import Foundation

nonisolated extension AgentPresenceOSC {
  static let planKind = "plan"
  public static let planBodyKey = "tool_input"
  static let planBodyByteBudget = mailBodyByteBudget
  static let unreadablePlanBody = Data("{}".utf8).base64EncodedString()

  public static func isPlanMetadata(_ metadata: String) -> Bool {
    parseFields(metadata)?[Substring(kindField)] == Substring(planKind)
  }

  public static func parsePlanChunk(id: String, metadata: String) -> MailChunk? {
    parseChunk(id: id, metadata: metadata, kind: planKind)
  }

  static func emitPlanShell() -> String {
    emitObjectChunkedShell(
      kind: planKind, objectKey: planBodyKey, byteBudget: planBodyByteBudget, fallback: emitUnreadablePlanShell)
  }

  // A plan too large or malformed to send whole is still reported, so no card offers to approve the plan before it.
  private static let emitUnreadablePlanShell =
    #"printf '\#(chunkPayload(kind: planKind))' "\#(sessionReportID)" 1 1 \#(unreadablePlanBody) > "$__tty""#
}
