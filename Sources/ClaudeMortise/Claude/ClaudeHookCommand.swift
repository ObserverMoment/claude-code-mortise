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
  case status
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
    let errorBranch =
      "\(AgentPresenceOSC.emitShell(event: .error)); "
      + "\(mailCurrentTurnTexts(skipsLastMessage: false)); "
      + errorNotifyShell

    let background = AgentPresenceOSC.emitShell(event: .background)
    let idle = AgentPresenceOSC.emitShell(event: .idle)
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

  // Current Claude Code ends a turn on an API error (a usage limit, a lost sign-in) with StopFailure, not Stop.
  static func stopFailure() -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.stopTranscriptProbeShell(),
      AgentPresenceOSC.emitShell(event: .error),
      AgentPresenceOSC.lastMessageRawTextSnippet,
      mailCurrentTurnTexts(skipsLastMessage: true),
      AgentPresenceOSC.emitLastMessageTurnFailureShell(fallback: errorNotifyShell),
    ])
  }

  private static func mailCurrentTurnTexts(skipsLastMessage: Bool) -> String {
    AgentPresenceOSC.emitCurrentTurnTextsMailShell(
      tailBytes: AgentPresenceOSC.stopHookTranscriptTailBytes,
      newestCount: AgentPresenceOSC.stopHookResentTextCount,
      skipsLastMessage: skipsLastMessage)
  }

  static func sessionStart() -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.sessionStartProbeShell(),
      AgentPresenceOSC.emitShell(event: .sessionStart, metadataSuffixVariable: sessionMetadataVariable),
    ])
  }

  // Claude Code reads the status line from settings.json in every session, so it reports only where a tab set the variable.
  static func statusLine(whenSet tabVariable: String) -> String {
    let reportStatus = quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.statusLineShell(),
      AgentPresenceOSC.emitShell(event: .status, metadataSuffixVariable: sessionMetadataVariable),
    ])

    return #"[ -n "${\#(tabVariable):-}" ] && \#(reportStatus)"#
  }

  static func sessionEnd() -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.sessionEndReasonShell(),
      AgentPresenceOSC.emitShell(event: .sessionEnd, metadataSuffixVariable: sessionMetadataVariable),
      AgentPresenceOSC.emitShell(event: .idle),
    ])
  }

  static func promptSubmitted() -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.emitShell(event: .busy),
      AgentPresenceOSC.emitShell(event: .promptSubmitted),
      AgentPresenceOSC.readStdinSnippet,
      AgentPresenceOSC.emitPromptShell(),
    ])
  }

  static func toolStarted(unannouncedTools: [String]) -> String {
    let announceTool = "\(AgentPresenceOSC.emitShell(event: .busy)); \(AgentPresenceOSC.emitToolStartedShell())"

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

  static func toolEnded(outcome: AgentPresenceOSC.ToolSignal.Outcome) -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.emitShell(event: .busy),
      AgentPresenceOSC.toolIdentityFromStdinSnippet,
      AgentPresenceOSC.emitToolEndedShell(outcome: outcome),
    ])
  }

  static func permissionRequested() -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.permissionFieldsFromStdinSnippet,
      AgentPresenceOSC.emitPermissionRequestedShell(),
    ])
  }

  static func subagentStarted() -> String {
    subagent(thenEmitting: AgentPresenceOSC.emitSubagentStartedShell())
  }

  static func subagentStopped() -> String {
    subagent(thenEmitting: AgentPresenceOSC.emitSubagentStoppedShell())
  }

  private static func subagent(thenEmitting emitWhatHappened: String) -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.subagentFieldsFromStdinSnippet,
      emitWhatHappened,
    ])
  }

  static func question() -> String {
    awaitingInput(thenEmitting: AgentPresenceOSC.emitQuestionShell())
  }

  static func plan() -> String {
    awaitingInput(thenEmitting: AgentPresenceOSC.emitPlanShell())
  }

  private static func awaitingInput(thenEmitting emitWhatIsAsked: String) -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.emitShell(event: .awaitingInput),
      AgentPresenceOSC.readStdinSnippet,
      emitWhatIsAsked,
    ])
  }

  static func answer() -> String {
    capturedInput(thenEmitting: AgentPresenceOSC.emitAnswerShell())
  }

  static func toDo(reading source: AgentPresenceOSC.ToDoReportSource) -> String {
    capturedInput(thenEmitting: AgentPresenceOSC.emitToDoShell(reading: source))
  }

  private static func capturedInput(thenEmitting emitWhatWasCaptured: String) -> String {
    quiet([
      AgentPresenceOSC.ttyResolveSnippet,
      AgentPresenceOSC.readStdinSnippet,
      emitWhatWasCaptured,
    ])
  }

  // Some events read a hook's output as a decision or as model context, so this one only reports.
  static func forwarded(event: String) -> String {
    capturedInput(thenEmitting: AgentPresenceOSC.emitForwardedHookShell(event: event))
  }

  private static let errorNotifyShell = AgentPresenceOSC.emitFixedNotifyShell(
    title: errorNotifyTitle, body: errorNotifyBody)

  // A hook's output or failure must never reach Claude Code, which would show it to the user.
  private static func quiet(_ steps: [String]) -> String {
    "{ \(steps.joined(separator: "; ")); } >/dev/null 2>&1 || true"
  }
}
