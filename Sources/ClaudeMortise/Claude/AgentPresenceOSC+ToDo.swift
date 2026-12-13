import Foundation

nonisolated extension AgentPresenceOSC {
  static let toDoKind = "todo"
  public static let todoWriteToolName = "TodoWrite"
  public static let taskCreateToolName = "TaskCreate"
  public static let taskUpdateToolName = "TaskUpdate"
  public static let toDoToolNames = [todoWriteToolName, taskCreateToolName, taskUpdateToolName, "TaskList", "TaskGet"]

  enum ToDoReportSource: String {
    case toolInput = "tool_input"
    case toolResponse = "tool_response"
  }

  // Task updates can run side by side, each from a hook of its own, so the session's pid would mix their chunks.
  static let hookReportID = "$$"

  public static func isToDoMetadata(_ metadata: String) -> Bool {
    parseFields(metadata)?[Substring(kindField)] == Substring(toDoKind)
  }

  public static func parseToDoChunk(id: String, metadata: String) -> MailChunk? {
    parseChunk(id: id, metadata: metadata, kind: toDoKind)
  }

  private static let refusedByToolPattern = [
    #"*'"tool_response":{"success":false'*"#,
    #"*'"tool_response":{"success": false'*"#,
    #"*'"tool_response": {"success":false'*"#,
    #"*'"tool_response": {"success": false'*"#,
  ].joined(separator: "|")

  static func emitToDoShell(reading source: ToDoReportSource) -> String {
    let emit = emitObjectChunkedShell(kind: toDoKind, objectKey: source.rawValue, id: hookReportID)

    return #"case "$__in" in \#(refusedByToolPattern)) ;; *) \#(emit);; esac"#
  }
}
