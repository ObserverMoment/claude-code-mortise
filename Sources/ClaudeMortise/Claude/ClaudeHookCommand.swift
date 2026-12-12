public nonisolated enum HookEvent: String, CaseIterable, Sendable {
  case sessionStart = "session_start"
  case sessionEnd = "session_end"
  case busy
  case awaitingInput = "awaiting_input"
  case idle
  case background
  case error
  case compacting
  case promptSubmitted = "prompt_submitted"
  case modelSwitched = "model_switched"
}

nonisolated enum ClaudeHookCommand {
  static let timeoutSeconds = 2

  static let errorNotifyTitle = "Agent error"
  static let errorNotifyBody = "Session stopped on an error"

  private static let sessionMetadataVariable = "$__me"

  private static let backgroundTasksInFlightPattern =
    #"*'"background_tasks":[{'*|*'"background_tasks": [{'*"#

  static func composite(events: [HookEvent], forwardStdinAsNotification: Bool) -> String {
    precondition(
      !events.isEmpty || forwardStdinAsNotification,
      "A hook command needs at least one event or a forwarded notification."
    )

    var steps: [String] = [AgentPresenceOSC.ttyResolveSnippet]
    steps += events.map { AgentPresenceOSC.emitShell(event: $0) }
    if forwardStdinAsNotification { steps.append(AgentPresenceOSC.emitNotifyShell()) }
    return quiet(steps)
  }

  static func stop() -> String {
    func mailCurrentTurnTexts(skipsLastMessage: Bool) -> String {
      AgentPresenceOSC.emitCurrentTurnTextsMailShell(
        tailBytes: AgentPresenceOSC.stopHookTranscriptTailBytes,
        newestCount: AgentPresenceOSC.stopHookResentTextCount,
        skipsLastMessage: skipsLastMessage)
    }

    let errorBranch =
      "\(AgentPresenceOSC.emitShell(event: .error, metadataSuffixVariable: sessionMetadataVariable)); "
      + "\(mailCurrentTurnTexts(skipsLastMessage: false)); "
      + AgentPresenceOSC.emitFixedNotifyShell(title: errorNotifyTitle, body: errorNotifyBody)

    let background = AgentPresenceOSC.emitShell(event: .background, metadataSuffixVariable: sessionMetadataVariable)
    let idle = AgentPresenceOSC.emitShell(event: .idle, metadataSuffixVariable: sessionMetadataVariable)
    let turnEndBranch =
      #"case "$__in" in \#(backgroundTasksInFlightPattern)) \#(background);; *) \#(idle);; esac; "#
      + "\(AgentPresenceOSC.lastMessageRawTextSnippet); "
      + "\(mailCurrentTurnTexts(skipsLastMessage: true)); "
      + AgentPresenceOSC.emitLastMessageMailShell(fallback: AgentPresenceOSC.emitNotifyShell(readsStdin: false))

    return quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.stopTranscriptProbeShell(),
      #"if [ -n "$__apierr" ]; then \#(errorBranch); else \#(turnEndBranch); fi"#,
    ])
  }

  static func sessionStart() -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.sessionStartProbeShell(),
      AgentPresenceOSC.emitShell(event: .sessionStart, metadataSuffixVariable: sessionMetadataVariable),
    ])
  }

  static func modelSwitched() -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.switchedModelShell(),
      AgentPresenceOSC.emitShell(event: .modelSwitched, metadataSuffixVariable: sessionMetadataVariable),
    ])
  }

  static func toolStarted(unannouncedTools: [String]) -> String {
    let announceTool = AgentPresenceOSC.emitShell(event: .busy)
    let announceUnlessUnannounced =
      unannouncedTools.isEmpty
      ? announceTool
      : #"case "$__tn" in \#(unannouncedTools.joined(separator: "|"))) ;; *) \#(announceTool);; esac"#

    return quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.readStdinSnippet,
      AgentPresenceOSC.toolFieldsFromCapturedInputSnippet,
      announceUnlessUnannounced,
      AgentPresenceOSC.emitCurrentTurnTextsMailShell(
        tailBytes: AgentPresenceOSC.toolHookTranscriptTailBytes,
        newestCount: AgentPresenceOSC.toolHookResentTextCount,
        skipsLastMessage: false),
    ])
  }

  // A hook's output or failure must never reach Claude Code, which would show it to the user.
  private static func quiet(_ steps: [String]) -> String {
    "{ \(steps.joined(separator: "; ")); } >/dev/null 2>&1 || true"
  }
}
