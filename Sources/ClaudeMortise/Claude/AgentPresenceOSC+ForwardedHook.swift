import Foundation

nonisolated extension AgentPresenceOSC {
  public static let forwardedHookEvents = [
    "UserPromptExpansion", "PreSkillShellCommand", "PermissionDenied", "PostToolBatch", "TaskCreated",
    "TaskCompleted", "Interrupt", "TeammateIdle", "InstructionsLoaded", "ConfigChange", "CwdChanged",
    "DirectoryAdded", "PostCompact", "PreModelSwitch", "PostModelSwitch", "Elicitation", "ElicitationResult",
  ]

  public static let forwardedHookPayloadByteBudget = 8_192

  static let forwardedHookKindPrefix = "hook."

  public struct ForwardedHookChunk: Equatable, Sendable {
    public let event: String
    public let chunk: MailChunk
  }

  public static func isForwardedHookMetadata(_ metadata: String) -> Bool {
    forwardedHookEvent(in: metadata) != nil
  }

  public static func parseForwardedHookChunk(id: String, metadata: String) -> ForwardedHookChunk? {
    guard let event = forwardedHookEvent(in: metadata),
      let chunk = parseChunk(id: id, metadata: metadata, kind: forwardedHookKindPrefix + event)
    else { return nil }

    return ForwardedHookChunk(event: event, chunk: chunk)
  }

  public static func decodeForwardedHookPayload(_ base64: String) -> String? {
    guard let data = Data(base64Encoded: base64) else { return nil }

    for cutCharacterByteCount in 0..<longestUTF8CharacterByteCount {
      if let text = String(bytes: data.dropLast(cutCharacterByteCount), encoding: .utf8) { return text }
    }

    return nil
  }

  private static let longestUTF8CharacterByteCount = 4

  private static func forwardedHookEvent(in metadata: String) -> String? {
    guard let kind = parseFields(metadata)?[Substring(kindField)], kind.hasPrefix(forwardedHookKindPrefix)
    else { return nil }

    let event = String(kind.dropFirst(forwardedHookKindPrefix.count))
    return forwardedHookEvents.contains(event) ? event : nil
  }

  static func emitForwardedHookShell(event: String) -> String {
    emitChunkedShell(
      kind: forwardedHookKindPrefix + event,
      extract: #"printf '%s' "$__in" | head -c \#(forwardedHookPayloadByteBudget)"#,
      fallback: nil,
      id: hookReportID)
  }
}
