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

  static let awaitingInputToolMatcher = AgentPresenceOSC.unannouncedTools.joined(separator: "|")

  static let needsUserNotificationMatcher =
    "permission_prompt|elicitation_dialog|elicitation_url_dialog|agent_needs_input|quota_auto_resume_stale"

  static let passingNotificationMatcher =
    "idle_prompt|auth_success|auth_storage_failure|elicitation_complete|elicitation_response|agent_completed"
    + "|quota_auto_resume_fired|quota_auto_resume_disabled|plugin_notification"

  static let byEvent: [String: [Group]] = {
    let toolStarted = ClaudeHookCommand.toolStarted(unannouncedTools: AgentPresenceOSC.unannouncedTools)
    let toolEnded = ClaudeHookCommand.composite(events: [.busy], forwardStdinAsNotification: false)
    let awaitingInput = ClaudeHookCommand.composite(events: [.awaitingInput], forwardStdinAsNotification: false)
    let awaitingInputAndNotify = ClaudeHookCommand.composite(
      events: [.awaitingInput], forwardStdinAsNotification: true)

    return [
      "SessionStart": [Group(command: ClaudeHookCommand.sessionStart())],
      "PostModelSwitch": [Group(command: ClaudeHookCommand.modelSwitched())],
      "UserPromptSubmit": [
        Group(command: ClaudeHookCommand.composite(events: [.busy, .promptSubmitted], forwardStdinAsNotification: false))
      ],
      "PreToolUse": [
        Group(matcher: "", command: toolStarted),
        Group(matcher: awaitingInputToolMatcher, command: awaitingInput),
      ],
      "PostToolUse": [Group(matcher: "", command: toolEnded)],
      "PostToolUseFailure": [Group(matcher: "", command: toolEnded)],
      "Notification": [
        Group(matcher: needsUserNotificationMatcher, command: awaitingInputAndNotify),
        Group(
          matcher: passingNotificationMatcher,
          command: ClaudeHookCommand.composite(events: [], forwardStdinAsNotification: true)),
      ],
      "PreCompact": [
        Group(command: ClaudeHookCommand.composite(events: [.compacting], forwardStdinAsNotification: false))
      ],
      "Stop": [Group(command: ClaudeHookCommand.stop())],
      "SessionEnd": [
        Group(
          matcher: "",
          command: ClaudeHookCommand.composite(events: [.sessionEnd, .idle], forwardStdinAsNotification: false))
      ],
    ]
  }()
}
