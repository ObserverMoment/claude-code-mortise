nonisolated enum ClaudeHooks {
  struct Group: Encodable, Equatable {
    let matcher: String?
    let hooks: [Command]

    init(matcher: String? = nil, command: String) {
      self.matcher = matcher
      self.hooks = [Command(command: command)]
    }
  }

  struct Command: Encodable, Equatable {
    let type = "command"
    let command: String
    let timeout = ClaudeHookCommand.timeoutSeconds
  }

  static let planToolMatcher = AgentPresenceOSC.planToolName
  static let questionToolMatcher = AgentPresenceOSC.questionToolName
  static let toDoWrittenOrUpdatedMatcher =
    "\(AgentPresenceOSC.todoWriteToolName)|\(AgentPresenceOSC.taskUpdateToolName)"
  static let toDoCreatedMatcher = AgentPresenceOSC.taskCreateToolName

  static let needsUserNotificationMatcher =
    "permission_prompt|elicitation_dialog|elicitation_url_dialog|agent_needs_input|quota_auto_resume_stale"

  static let passingNotificationMatcher =
    "idle_prompt|auth_success|auth_storage_failure|elicitation_complete|elicitation_response|agent_completed"
    + "|quota_auto_resume_fired|quota_auto_resume_disabled|plugin_notification"

  static let byEvent: [String: [Group]] = {
    let toolStarted = ClaudeHookCommand.toolStarted(unannouncedTools: AgentPresenceOSC.unannouncedTools)
    let awaitingInputAndNotify = ClaudeHookCommand.composite(
      events: [.awaitingInput], forwardStdinAsNotification: true)
    let notifyOnly = ClaudeHookCommand.composite(events: [], forwardStdinAsNotification: true)
    let compacting = ClaudeHookCommand.composite(events: [.compacting], forwardStdinAsNotification: false)

    let handled = [
      "SessionStart": [Group(command: ClaudeHookCommand.sessionStart())],
      "UserPromptSubmit": [Group(command: ClaudeHookCommand.promptSubmitted())],
      "PreToolUse": [
        Group(matcher: "", command: toolStarted),
        Group(matcher: planToolMatcher, command: ClaudeHookCommand.plan()),
        Group(matcher: questionToolMatcher, command: ClaudeHookCommand.question()),
      ],
      "PostToolUse": [
        Group(matcher: "", command: ClaudeHookCommand.toolEnded(outcome: .succeeded)),
        Group(matcher: toDoWrittenOrUpdatedMatcher, command: ClaudeHookCommand.toDo(reading: .toolInput)),
        Group(matcher: toDoCreatedMatcher, command: ClaudeHookCommand.toDo(reading: .toolResponse)),
        Group(matcher: questionToolMatcher, command: ClaudeHookCommand.answer()),
      ],
      "PostToolUseFailure": [Group(matcher: "", command: ClaudeHookCommand.toolEnded(outcome: .failed))],
      "PermissionRequest": [Group(matcher: "", command: ClaudeHookCommand.permissionRequested())],
      "SubagentStart": [Group(matcher: "", command: ClaudeHookCommand.subagentStarted())],
      "SubagentStop": [Group(matcher: "", command: ClaudeHookCommand.subagentStopped())],
      "Notification": [
        Group(matcher: needsUserNotificationMatcher, command: awaitingInputAndNotify),
        Group(matcher: passingNotificationMatcher, command: notifyOnly),
      ],
      "PreCompact": [Group(command: compacting)],
      "Stop": [Group(command: ClaudeHookCommand.stop())],
      "StopFailure": [Group(command: ClaudeHookCommand.stopFailure())],
      "SessionEnd": [Group(matcher: "", command: ClaudeHookCommand.sessionEnd())],
    ]

    return handled.merging(forwardedByEvent) { handled, forwarded in handled + forwarded }
  }()

  static func byEvent(adding extraHooks: [String: [String]]) -> [String: [Group]] {
    byEvent.merging(groups(running: extraHooks)) { ours, extra in ours + extra }
  }

  static func groups(running commandsByEvent: [String: [String]]) -> [String: [Group]] {
    commandsByEvent.mapValues { commands in commands.map { Group(command: $0) } }
  }

  private static let forwardedByEvent: [String: [Group]] = Dictionary(
    uniqueKeysWithValues: AgentPresenceOSC.forwardedHookEvents.map { event in
      (event, [Group(command: ClaudeHookCommand.forwarded(event: event))])
    })
}
