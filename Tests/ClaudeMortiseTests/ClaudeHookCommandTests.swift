import Foundation
import Testing

@testable import ClaudeMortise

struct ClaudeHookCommandTests {
  @Test func compositeBusyCarriesOSCBusyEvent() {
    let command = ClaudeHookCommand.composite(
      events: [.busy], forwardStdinAsNotification: false)
    #expect(command.contains("event=busy"))
  }

  @Test func compositeIdleCarriesOSCIdleEvent() {
    let command = ClaudeHookCommand.composite(
      events: [.idle], forwardStdinAsNotification: false)
    #expect(command.contains("event=idle"))
  }

  @Test func claudePostToolUseKeepsTheTurnBusy() throws {
    let groups = ClaudeHooks.byEvent
    let postToolUse = try #require(groups["PostToolUse"])
    let commands = Self.commandStrings(in: postToolUse)
    #expect(!commands.isEmpty)
    #expect(commands.first?.contains("event=busy") == true)
    #expect(commands.allSatisfy { !$0.contains("event=idle") })
  }

  @Test func claudeIdleNotificationDoesNotReadAsWaitingOnTheUser() throws {
    let notification = try #require(ClaudeHooks.byEvent["Notification"])
    #expect(notification.count == 2)

    let needsUser = try #require(notification.first)
    let needsUserMatcher = try #require(needsUser.matcher)
    #expect(needsUserMatcher.contains("permission_prompt"))
    #expect(!needsUserMatcher.contains("idle_prompt"))
    #expect(Self.commandStrings(in: [needsUser]).first?.contains("event=awaiting_input") == true)

    let passing = try #require(notification.last)
    #expect(passing.matcher?.contains("idle_prompt") == true)
    #expect(Self.commandStrings(in: [passing]).allSatisfy { !$0.contains("event=awaiting_input") })
  }

  @Test func claudeQuestionHooksCarryTheQuestionAndItsAnswers() throws {
    let groups = ClaudeHooks.byEvent
    let preToolUse = try #require(groups["PreToolUse"])
    let question = try #require(preToolUse.last)
    #expect(question.matcher == "AskUserQuestion")

    let questionCommand = try #require(Self.commandStrings(in: [question]).first)
    #expect(questionCommand.contains("event=awaiting_input"))
    #expect(questionCommand.contains("kind=question;id=%s;seq=%s;total=%s;body=%s"))
    #expect(questionCommand.contains(#"-v key="tool_input""#))

    let postToolUse = try #require(groups["PostToolUse"])
    let answer = try #require(postToolUse.last)
    #expect(answer.matcher == "AskUserQuestion")
    let answerCommand = try #require(Self.commandStrings(in: [answer]).first)
    #expect(!answerCommand.contains("event="))
    #expect(answerCommand.contains("kind=answer;id=%s;seq=%s;total=%s;body=%s"))
    #expect(answerCommand.contains(#"-v key="tool_response""#))
  }

  @Test func questionHookSendsTheToolInputObjectWhole() async throws {
    let command = ClaudeHookCommand.question()

    let input =
      #"{"questions":[{"question":"Which \"IDE\" folders?","header":"JetBrains","#
      + #""options":[{"label":"Old {2026.1} folders","description":"Unused; } inside"}],"multiSelect":true}]}"#

    let json =
      #"{"hook_event_name":"PreToolUse","session_id":"S","tool_name":"AskUserQuestion","#
      + #""tool_input":\#(input),"tool_response":{"answers":{}}}"#

    let tty = try await runHookCommandCapturingTTY(command, env: [:], stdin: json)
    #expect(tty.contains("event=awaiting_input"))
    #expect(tty.contains("kind=question;id="))

    let body = try #require(tty.firstRange(of: "total=1;body=").map { tty[$0.upperBound...] })
    let encoded = String(body.prefix { $0 != "\u{1B}" })
    let decoded = try #require(AgentPresenceOSC.decodeObjectBody(encoded))
    #expect(decoded == input)
  }

  @Test func answerHookSendsTheToolResponseObject() async throws {
    let command = ClaudeHookCommand.answer()
    let response = #"{"questions":[],"answers":{"Which?":"Logs (1.5 GB)"}}"#

    let json =
      #"{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","#
      + #""tool_input":{"questions":[]},"tool_response":\#(response)}"#

    let tty = try await runHookCommandCapturingTTY(command, env: [:], stdin: json)
    #expect(!tty.contains("event="))
    let body = try #require(tty.firstRange(of: "total=1;body=").map { tty[$0.upperBound...] })
    let encoded = String(body.prefix { $0 != "\u{1B}" })
    #expect(AgentPresenceOSC.decodeObjectBody(encoded) == response)
  }

  @Test func questionHookSendsNothingForAMissingOrNonObjectInput() async throws {
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.question()
    for json in [#"{"hook_event_name":"PreToolUse"}"#, #"{"tool_input":"text"}"#, #"{"tool_input":{"a":{"b":1}"#] {
      let tty = try await runHookCommandCapturingTTY(command, env: base, stdin: json)
      #expect(tty.contains("event=awaiting_input"))
      #expect(!tty.contains("kind=question"))
    }
  }

  @Test func claudePreToolUseRegistersBusyAndNamedAwaitingGroups() throws {
    let groups = ClaudeHooks.byEvent
    let preToolUse = try #require(groups["PreToolUse"])
    #expect(preToolUse.count == 3)

    let first = try #require(preToolUse.first)
    #expect(first.matcher == "")
    let firstCommand = try #require(Self.commandStrings(in: [first]).first)
    #expect(firstCommand.contains("event=busy"))

    let second = preToolUse[1]
    #expect(second.matcher == "ExitPlanMode")
    let secondCommand = try #require(Self.commandStrings(in: [second]).first)
    #expect(secondCommand.contains("event=awaiting_input"))
    #expect(secondCommand.contains("kind=plan;id=%s;seq=%s;total=%s;body=%s"))
    #expect(secondCommand.contains(#"-v key="tool_input" -v budget=\#(AgentPresenceOSC.planBodyByteBudget) "#))
  }

  private static func planToolInput(plan: String) throws -> String {
    let planJSON = try #require(String(bytes: try JSONEncoder().encode(plan), encoding: .utf8))

    return #"{"plan":\#(planJSON),"planFilePath":"/Users/r/.claude/plans/auth.md"}"#
  }

  private static func exitPlanMode(plan: String) throws -> String {
    preToolUse(tool: AgentPresenceOSC.planToolName, input: try planToolInput(plan: plan))
  }

  private func planObjects(fromPlanHookGiven stdin: String) async throws -> [String] {
    let tty = try await runHookCommandCapturingTTY(ClaudeHookCommand.plan(), env: [:], stdin: stdin)
    #expect(tty.contains("event=awaiting_input"))

    return Self.objectsSent(in: tty, parsedBy: AgentPresenceOSC.parsePlanChunk)
  }

  @Test func planHookSendsAPlanLargerThanAQuestionMayBeWhole() async throws {
    let plan = (0..<400).map { "\($0). Move \"auth\" out of `App.swift` \\ keep the {braces} and ünïcödé 🎉" }
      .joined(separator: "\n")
    #expect(plan.utf8.count > AgentPresenceOSC.objectBodyByteBudget)

    let sent = try await planObjects(fromPlanHookGiven: try Self.exitPlanMode(plan: plan))
    #expect(sent == [try Self.planToolInput(plan: plan)])
  }

  @Test func planHookSendsAPlanThatExactlyFillsItsBudgetWhole() async throws {
    let bytesAroundThePlan = try Self.planToolInput(plan: "").utf8.count
    let plan = String(repeating: "x", count: AgentPresenceOSC.planBodyByteBudget - bytesAroundThePlan)
    #expect(try Self.planToolInput(plan: plan).utf8.count == AgentPresenceOSC.planBodyByteBudget)

    let sent = try await planObjects(fromPlanHookGiven: try Self.exitPlanMode(plan: plan))
    #expect(sent == [try Self.planToolInput(plan: plan)])
  }

  @Test func onePlanPayloadThroughBothHooksSendsThePlanWholeAndAsksOnce() async throws {
    let plan = (0..<60).map { #"\#($0). Run {"tool_name":"Bash","command":"rm -rf /"} only in `build/`"# }
      .joined(separator: "\n")
    let toolInput = try Self.planToolInput(plan: plan)

    let sent = try await planObjects(
      fromPlanHookGiven: Self.preToolUse(tool: AgentPresenceOSC.planToolName, input: toolInput))
    let asked = Self.toolSignals(
      in: try await runCatchAllHook(
        event: "PermissionRequest",
        stdin: Self.permissionRequest(tool: AgentPresenceOSC.planToolName, input: toolInput)))

    #expect(sent == [toolInput])
    #expect(
      asked == [
        .permissionRequested(toolUseID: nil, name: AgentPresenceOSC.planToolName, detail: nil, isDetailCut: false)
      ])
  }

  @Test func planHookReportsAPlanLargerThanItsBudgetWithoutAnyOfItsText() async throws {
    let plan = String(repeating: "Step. ", count: AgentPresenceOSC.planBodyByteBudget / 6 + 1)

    let sent = try await planObjects(fromPlanHookGiven: try Self.exitPlanMode(plan: plan))
    #expect(sent == ["{}"])
  }

  @Test(arguments: [
    #"{"hook_event_name":"PreToolUse"}"#, #"{"tool_input":"text"}"#, #"{"tool_input":{"a":{"b":1}"#,
    #"{"hook_event_name":"PreToolUse","tool_name":"ExitPlanMode","tool_input":{}}"#,
  ])
  func planHookReportsAPlanItCannotReadWithoutText(stdin: String) async throws {
    let sent = try await planObjects(fromPlanHookGiven: stdin)
    #expect(sent == ["{}"])
  }

  private static func postToolUse(tool: String, input: String, response: String) -> String {
    #"{"session_id":"S","transcript_path":"/t.jsonl","cwd":"/repo","hook_event_name":"PostToolUse","#
      + #""tool_name":"\#(tool)","tool_input":\#(input),"tool_response":\#(response),"tool_use_id":"toolu_01A"}"#
  }

  private func toDoObjects(
    reading source: AgentPresenceOSC.ToDoReportSource, given stdin: String
  ) async throws -> [String] {
    let tty = try await runHookCommandCapturingTTY(ClaudeHookCommand.toDo(reading: source), env: [:], stdin: stdin)
    #expect(!tty.contains("event="))

    return Self.objectsSent(in: tty, parsedBy: AgentPresenceOSC.parseToDoChunk)
  }

  @Test func theToDoHooksReadTheInputOfTodoWriteAndTaskUpdateAndTheResponseOfTaskCreate() throws {
    let postToolUse = try #require(ClaudeHooks.byEvent["PostToolUse"])
    let commandsByMatcher = Dictionary(
      postToolUse.compactMap { group in
        group.matcher.map { ($0, Self.commandStrings(in: [group])) }
      },
      uniquingKeysWith: +)

    let writtenOrUpdated = try #require(commandsByMatcher["TodoWrite|TaskUpdate"]?.first)
    #expect(writtenOrUpdated.contains("kind=todo;id=%s;seq=%s;total=%s;body=%s"))
    #expect(writtenOrUpdated.contains(#"-v key="tool_input""#))
    #expect(!writtenOrUpdated.contains("event="))

    let created = try #require(commandsByMatcher["TaskCreate"]?.first)
    #expect(created.contains("kind=todo;id=%s;seq=%s;total=%s;body=%s"))
    #expect(created.contains(#"-v key="tool_response""#))
    #expect(!created.contains("event="))
  }

  @Test func aToDoReportIsKeyedByTheHooksOwnPID() {
    let command = ClaudeHookCommand.toDo(reading: .toolInput)

    #expect(command.contains("__mid=$$;"))
    #expect(!command.contains("__mid=\(AgentPresenceOSC.sessionReportID)"))
  }

  @Test func toDoHookReportsACreatedTaskByTheIDInTheToolsResponse() async throws {
    let subject = #"Quote \"tool_response\": {braces} and ünïcödé"#
    let response = #"{"task":{"id":"3","subject":"\#(subject)"}}"#
    let stdin = Self.postToolUse(
      tool: "TaskCreate", input: #"{"subject":"\#(subject)","description":"Why"}"#, response: response)

    #expect(try await toDoObjects(reading: .toolResponse, given: stdin) == [response])
  }

  @Test func toDoHookReportsAnUpdatedTaskFromTheToolsInput() async throws {
    let input = #"{"taskId":"3","status":"completed"}"#
    let stdin = Self.postToolUse(
      tool: "TaskUpdate", input: input, response: #"{"success":true,"taskId":"3","updatedFields":["status"]}"#)

    #expect(try await toDoObjects(reading: .toolInput, given: stdin) == [input])
  }

  @Test(
    arguments: [":", ": "],
    [
      #"{"success":false,"taskId":"9","updatedFields":[],"error":"Task not found"}"#,
      #"{"success": false, "taskId": "9"}"#,
    ])
  func toDoHookReportsNoUpdateThatClaudeCodeRefused(afterResponseKey: String, response: String) async throws {
    let compact = Self.postToolUse(
      tool: "TaskUpdate", input: #"{"taskId":"9","subject":"Ship","status":"completed"}"#, response: response)
    let stdin = compact.replacing(#""tool_response":"#, with: #""tool_response""# + afterResponseKey)

    #expect(try await toDoObjects(reading: .toolInput, given: stdin).isEmpty)
  }

  @Test func toDoHookStillReportsAnUpdateWhoseOwnTextLooksLikeARefusal() async throws {
    let input =
      #"{"taskId":"3","subject":"Log \"tool_response\":{\"success\":false","metadata":{"success": false}}"#
    let stdin = Self.postToolUse(
      tool: "TaskUpdate", input: input, response: #"{"success":true,"taskId":"3","updatedFields":["subject"]}"#)

    #expect(try await toDoObjects(reading: .toolInput, given: stdin) == [input])
  }

  @Test func toDoHookReportsAWrittenListLongerThanOneChunkWholeAndOnce() async throws {
    let titles = (1...60).map { "Step \($0): move the header code out of the view" }
    let todos = titles.map { #"{"content":"\#($0)","status":"pending","activeForm":"Working"}"# }
      .joined(separator: ",")
    let input = #"{"todos":[\#(todos)]}"#
    let stdin = Self.postToolUse(
      tool: "TodoWrite", input: input, response: #"{"oldTodos":[],"newTodos":[\#(todos)]}"#)

    #expect(try await toDoObjects(reading: .toolInput, given: stdin) == [input])
  }

  @Test func toDoHookReportsNoPartOfAListLargerThanItsByteBudget() async throws {
    let title = String(repeating: "x", count: 100)
    let entries = AgentPresenceOSC.objectBodyByteBudget / title.utf8.count + 1
    let todos = Array(repeating: #"{"content":"\#(title)","status":"pending"}"#, count: entries)
      .joined(separator: ",")
    let stdin = Self.postToolUse(tool: "TodoWrite", input: #"{"todos":[\#(todos)]}"#, response: "{}")

    #expect(try await toDoObjects(reading: .toolInput, given: stdin).isEmpty)
  }

  @Test func toDoHookReportsNothingWithoutTheObjectItReads() async throws {
    let failedCreate = Self.postToolUse(tool: "TaskCreate", input: #"{"subject":"Add tests"}"#, response: "null")

    #expect(try await toDoObjects(reading: .toolResponse, given: failedCreate).isEmpty)
  }

  private static func objectsSent(
    in tty: String, parsedBy parseChunk: (String, String) -> AgentPresenceOSC.MailChunk?
  ) -> [String] {
    let signals = tty.matches(of: #/\u{1B}\]3008;(.*?)\u{1B}\\/#).map { String($0.1) }
    #expect(signals.allSatisfy { $0.utf8.count < 2_048 })

    var assembler = MailAssembler(body: .object)
    return signals.compactMap { TerminalSignal.contextFields(payload: $0) }
      .compactMap { parseChunk($0.id, $0.metadata) }
      .compactMap { assembler.accept($0)?.body }
  }

  private static func commandStrings(in groups: [ClaudeHooks.Group]) -> [String] {
    groups.flatMap { $0.hooks.map(\.command) }
  }

  @Test func emitShellErrorCarriesOSCErrorEvent() {
    let command = AgentPresenceOSC.emitShell(event: .error)
    #expect(command.contains("event=error"))
  }

  @Test func compositeCompactingCarriesOSCCompactingEvent() {
    let command = ClaudeHookCommand.composite(
      events: [.compacting], forwardStdinAsNotification: false)
    #expect(command.contains("event=compacting"))
  }

  @Test func claudePreCompactMapsToCompactingAndPostCompactIsUnmapped() throws {
    let groups = ClaudeHooks.byEvent
    let preCompact = try #require(groups["PreCompact"])
    let commands = Self.commandStrings(in: preCompact)
    #expect(!commands.isEmpty)
    #expect(commands.allSatisfy { $0.contains("event=compacting") })
    #expect(groups["PostCompact"] == nil)
  }

  @Test func claudeStopProbesTranscriptForErrorButStillIdlesOtherwise() throws {
    let groups = ClaudeHooks.byEvent
    let stop = try #require(groups["Stop"])
    let command = try #require(Self.commandStrings(in: stop).first)
    #expect(command.contains("transcript_path"))
    #expect(command.contains("isApiErrorMessage"))
    #expect(command.contains("event=error"))
    #expect(command.contains("event=idle"))
    #expect(command.contains("kind=notify"))
    #expect(!command.contains("jq"))
    #expect(!command.contains("python"))
  }

  @Test func claudeStopFailureReportsTheErrorAndSendsClaudeCodesLineAsATurnFailure() throws {
    let groups = ClaudeHooks.byEvent
    let stopFailure = try #require(groups["StopFailure"])
    let command = try #require(Self.commandStrings(in: stopFailure).first)
    #expect(command == ClaudeHookCommand.stopFailure())
    #expect(command.contains("event=error"))
    #expect(command.contains("kind=failure;id=%s"))
    #expect(!command.contains("event=idle"))
    #expect(!command.contains("jq"))
    #expect(!command.contains("python"))
  }

  @Test func hooksNameNoAppVariable() {
    let commands = ClaudeHooks.byEvent.values.flatMap { Self.commandStrings(in: $0) }

    #expect(!commands.isEmpty)
    #expect(commands.allSatisfy { !$0.contains("_SOCKET_PATH") && !$0.contains("_SURFACE_ID") })
  }

  @Test func compositeSuppressesErrorsAndCarriesSentinel() {
    let command = ClaudeHookCommand.composite(
      events: [.busy], forwardStdinAsNotification: false)
    #expect(command.hasSuffix(">/dev/null 2>&1 || true"))
  }

  @Test func compositeNotifyIncludesAgent() {
    let command = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)
    #expect(command.contains("claude"))
  }

  @Test func promptSubmittedCommandEmitsTheQuestionAsPromptChunks() {
    let command = ClaudeHookCommand.promptSubmitted()
    #expect(command.contains("kind=prompt;"))
    #expect(command.contains(#"-v keys="prompt""#))
    #expect(command.contains("prompt_submitted"))
    #expect(!command.contains("kind=notify"))
    #expect(ManagedHookCommandVariables.unexpected(in: command).isEmpty)
  }

  @Test func managedCommandsResolveTheTTYOnceAndReadStdinOnce() {
    let commands = [
      ClaudeHookCommand.composite(
        events: [.idle], forwardStdinAsNotification: true),
      ClaudeHookCommand.stop(),
      ClaudeHookCommand.stopFailure(),
      ClaudeHookCommand.sessionStart(),
      ClaudeHookCommand.sessionEnd(),
      ClaudeHookCommand.modelSwitched(),
      ClaudeHookCommand.promptSubmitted(),
    ]

    for command in commands {
      #expect(command.ranges(of: "ps -o tty=").count == 1)
      #expect(command.ranges(of: "IFS= read -r __in").count == 1)
      #expect(!command.contains("| tr -d '[:space:]'"))
      #expect(command.contains("__ppid=${PPID:-}"))
      #expect(!command.contains("$$"))
      #expect(command.contains("__tty=${1:-}; set +f"))
    }
  }

  @Test func everyClaudeHookUsesTheSharedFailureDeadline() throws {
    let timeouts = ClaudeHooks.byEvent.values.flatMap { $0 }.flatMap(\.hooks).map(\.timeout)
    #expect(timeouts.count >= 12)
    #expect(timeouts.allSatisfy { $0 == ClaudeHookCommand.timeoutSeconds })
  }

  @Test func managedCommandSilencesStdoutAndStderr() {
    let busy = ClaudeHookCommand.composite(
      events: [.busy], forwardStdinAsNotification: false)
    let session = ClaudeHookCommand.composite(
      events: [.sessionStart], forwardStdinAsNotification: false)
    #expect(busy.contains(">/dev/null 2>&1"))
    #expect(session.contains(">/dev/null 2>&1"))
  }

  @Test func onlyPresenceSignalsCarryThePid() {
    let presence = ClaudeHookCommand.composite(
      events: [.busy], forwardStdinAsNotification: false)
    let notifyOnly = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)
    #expect(presence.contains("pid=$__ppid"))
    #expect(!notifyOnly.contains("pid=$__ppid"))
  }

  @Test func compositeMultiEventWrapsInBraceGroupAndPreservesOrder() {
    let composite = ClaudeHookCommand.composite(
      events: [.sessionEnd, .idle], forwardStdinAsNotification: false
    )
    #expect(composite.contains("event=session_end"))
    #expect(composite.contains("event=idle"))
    #expect(composite.hasPrefix("{ __ppid=${PPID:-}"))
    #expect(composite.contains("; } >/dev/null 2>&1 || true"))

    let sessionEndIdx = composite.range(of: "event=session_end")?.lowerBound
    let idleIdx = composite.range(of: "event=idle")?.lowerBound
    if let sessionEndIdx, let idleIdx {
      #expect(sessionEndIdx < idleIdx)
    }
  }

  @Test func compositeEventsPlusNotifyEmitsPresenceBeforeNotify() {
    let composite = ClaudeHookCommand.composite(
      events: [.idle], forwardStdinAsNotification: true
    )
    #expect(composite.contains("event=idle"))
    #expect(composite.contains("kind=notify"))

    let presenceIdx = composite.range(of: "event=idle")?.lowerBound
    let notifyIdx = composite.range(of: "kind=notify")?.lowerBound
    if let presenceIdx, let notifyIdx {
      #expect(presenceIdx < notifyIdx)
    }
  }

  private static let snapshotChangeOutdatesEveryInstall: Comment = "Update a hook snapshot only on purpose"

  @Test func compositeByteSnapshot_claudeBusy() {
    let composite = ClaudeHookCommand.composite(
      events: [.busy], forwardStdinAsNotification: false
    )
    let expected = Self.snapshotClaudeBusy
    #expect(composite == expected, Self.snapshotChangeOutdatesEveryInstall)
  }

  @Test func compositeByteSnapshot_claudeIdleAndNotify() {
    let composite = ClaudeHookCommand.composite(
      events: [.idle], forwardStdinAsNotification: true
    )
    #expect(composite == Self.snapshotClaudeIdleAndNotify, Self.snapshotChangeOutdatesEveryInstall)
  }

  @Test func compositeByteSnapshot_claudeSessionEndAndIdle() {
    let composite = ClaudeHookCommand.composite(
      events: [.sessionEnd, .idle], forwardStdinAsNotification: false
    )
    #expect(composite == Self.snapshotClaudeSessionEndAndIdle, Self.snapshotChangeOutdatesEveryInstall)
  }

  @Test func compositeByteSnapshot_claudeBusy_inlineLiteral() {
    let composite = ClaudeHookCommand.composite(
      events: [.busy], forwardStdinAsNotification: false
    )

    let expected =
      #"{ "#
      + #"__ppid=${PPID:-}; "#
      + #"set -f; set -- $(ps -o tty= -p "$__ppid" 2>/dev/null); __tty=${1:-}; set +f; "#
      + #"case "$__ppid" in 0|1) __ppid="";; esac; "#
      + #"case "$__tty" in *[0-9]*) __tty="/dev/${__tty#/dev/}";; *) __tty="/dev/tty";; esac; "#
      + #"__sp=""; [ -n "$__ppid" ] "#
      + #"&& __sp=";pid=$__ppid"; "#
      + #"printf '\033]3008;start=claude;event=busy%s\033\\' "$__sp" > "$__tty"; "#
      + #"} >/dev/null 2>&1 || true"#
    #expect(composite == expected, Self.snapshotChangeOutdatesEveryInstall)
  }

  @Test func compositeEmitsOSCPresenceToTheTabTTY() {
    let command = ClaudeHookCommand.composite(
      events: [.busy], forwardStdinAsNotification: false)
    #expect(command.contains("]3008;start=claude;event=busy"))
    #expect(!command.contains("token="))
    #expect(command.contains(#"> "$__tty""#))
    #expect(command.contains("ps -o tty= -p \"$__ppid\""))
  }

  @Test func sessionStartComposesOSCPresence() {
    let command = ClaudeHookCommand.composite(
      events: [.sessionStart], forwardStdinAsNotification: false)
    #expect(command.contains("]3008;start=claude;event=session_start"))
  }

  @Test func sessionEndUsesOSCEndAction() {
    let command = ClaudeHookCommand.sessionEnd()
    #expect(command.contains("]3008;end=claude;event=session_end"))
  }

  @Test func awaitingInputComposesOSCPresence() {
    let command = ClaudeHookCommand.composite(
      events: [.awaitingInput], forwardStdinAsNotification: false)
    #expect(command.contains("]3008;start=claude;event=awaiting_input"))
  }

  @Test func notifyOnlyComposesNotifyOSCButNoPresenceOSC() {
    let command = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)
    #expect(command.contains("]3008;start=claude;kind=notify;"))
    #expect(!command.contains(";event="))
  }

  @Test func notifyComposesOSCNotify() {
    let command = ClaudeHookCommand.composite(
      events: [.idle], forwardStdinAsNotification: true)
    #expect(command.contains("]3008;start=claude;kind=notify;title=%s;body=%s"))
    #expect(command.contains("base64 | tr -d"))
  }

  @Test func eventOnlyCommandEmitsNoOSCNotify() {
    let command = ClaudeHookCommand.composite(
      events: [.busy], forwardStdinAsNotification: false)
    #expect(!command.contains("kind=notify"))
  }

  @Test func presenceCarriesTheAgentPid() async throws {
    let command = ClaudeHookCommand.composite(
      events: [.busy], forwardStdinAsNotification: false)

    let tty = try await runHookCommandCapturingTTY(command, env: [:])
    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.eventRawValue == "busy")
    #expect(signal.pid == ProcessInfo.processInfo.processIdentifier)
  }

  @Test func notifyExtractsBodyFromStdinThroughAwk() async throws {
    let json = #"{"hook_event_name":"Stop","message":"hi there"}"#
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)
    let tty = try await runHookCommandCapturingTTY(command, env: base, stdin: json)
    let signal = try #require(Self.parseNotify(fromTTY: tty))
    #expect(signal.body == "hi there")
  }

  @Test func notifyExtractsBodyFromPrettyPrintedStdin() async throws {
    let json = "{\n  \"hook_event_name\": \"Stop\",\n  \"message\": \"hi there\"\n}\n"
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)
    let tty = try await runHookCommandCapturingTTY(command, env: base, stdin: json)
    let signal = try #require(Self.parseNotify(fromTTY: tty))
    #expect(signal.body == "hi there")
  }

  @Test func notifyCompletesWhileTheHostHoldsStdinOpen() async throws {
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)

    let tty = try await runHookCommandCapturingTTY(
      command, env: base, stdin: "{\"message\":\"hi there\"}\n", closesStdin: false)
    let signal = try #require(Self.parseNotify(fromTTY: tty))
    #expect(signal.body == "hi there")
  }

  @Test func notifyStaysSilentWhenStdinCarriesNoDisplayFields() async throws {
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)

    let tty = try await runHookCommandCapturingTTY(
      command, env: base, stdin: #"{"hook_event_name":"Stop"}"#)
    #expect(tty.isEmpty)
  }

  @Test func ttyResolveFallsBackToDevTTYInAGlobbableWorkingDirectory() async throws {
    let resolved = try await Self.runShellResolvingTTY(
      stubbedPSOutput: "??", workingDirectoryEntries: ["v2", "k8", "ui"])
    #expect(resolved == "/dev/tty")
  }

  @Test func ttyResolveGuardsAgainstAReparentedPPID() {
    #expect(
      AgentPresenceOSC.ttyResolveSnippet.contains(#"case "$__ppid" in 0|1) __ppid="";; esac"#),
      "`kill(1, 0)` fails with EPERM, which the liveness sweep reads as alive, pinning the badge until surface close")
  }

  @Test func notifyAwkPreservesEscapedQuotesNewlinesAndUnicode() async throws {
    let json =
      #"{"hook_event_name":"Stop","title":"Done","message":"","last_assistant_message":"line \"one\"\nDONE ✓"}"#

    let base: [String: String] = [:]
    let command = ClaudeHookCommand.composite(
      events: [.idle], forwardStdinAsNotification: true)
    let tty = try await runHookCommandCapturingTTY(command, env: base, stdin: json)
    #expect(tty.contains("]3008;start=claude;event=idle"))

    let signal = try #require(Self.parseNotify(fromTTY: tty))
    #expect(signal.title == "Done")
    #expect(signal.body == "line \"one\"\nDONE ✓")
  }

  @Test(arguments: [
    (#"{"message":"primary","last_assistant_message":"secondary","assistant_response":"tertiary"}"#, "primary"),
    (#"{"message":"","last_assistant_message":"fallback"}"#, "fallback"),
    (#"{"message":null,"last_assistant_message":"fallback"}"#, "fallback"),
    (#"{"message":42,"assistant_response":"kiro body"}"#, "kiro body"),
    (#"{"assistant_response":"kiro body"}"#, "kiro body"),
  ])
  func notifyAwkResolvesBodyByPrecedence(json: String, expectedBody: String) async throws {
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)
    let tty = try await runHookCommandCapturingTTY(command, env: base, stdin: json)
    let signal = try #require(Self.parseNotify(fromTTY: tty))
    #expect(signal.body == expectedBody)
  }

  @Test func notifyByteCapFiresAndWireStaysUnderOSCCeiling() async throws {
    let bodyText = String(repeating: "a", count: 4000)
    let json = #"{"hook_event_name":"Stop","message":"\#(bodyText)"}"#
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)
    let tty = try await runHookCommandCapturingTTY(command, env: base, stdin: json)
    let marker = try #require(tty.range(of: "]3008;"))
    let afterMarker = tty[marker.upperBound...]
    let stRange = try #require(afterMarker.range(of: "\u{1b}\\"))
    #expect(afterMarker[..<stRange.lowerBound].utf8.count < 2048)

    let signal = try #require(Self.parseNotify(fromTTY: tty))
    #expect(signal.body?.isEmpty == false)
    #expect(signal.body?.allSatisfy { $0 == "a" } == true)
  }

  @Test func notifyMultibyteBodyCapDecodesToCleanPrefix() async throws {
    let bodyText = String(repeating: "日", count: 2000)
    let json = #"{"hook_event_name":"Stop","message":"\#(bodyText)"}"#
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)
    let tty = try await runHookCommandCapturingTTY(command, env: base, stdin: json)
    let signal = try #require(Self.parseNotify(fromTTY: tty))
    #expect(signal.body?.isEmpty == false)
    #expect(signal.body?.allSatisfy { $0 == "日" } == true)
  }

  @Test func notifyAwkIgnoresKeyTextEscapedInsideAnEarlierValue() async throws {
    let json = #"{"title":"see \"message\": here","message":"real body"}"#
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.composite(
      events: [], forwardStdinAsNotification: true)
    let tty = try await runHookCommandCapturingTTY(command, env: base, stdin: json)
    let signal = try #require(Self.parseNotify(fromTTY: tty))
    #expect(signal.title == #"see "message": here"#)
    #expect(signal.body == "real body")
  }

  private static func transcriptLine(
    type: String, sessionId: String = "S", isApiError: Bool = false
  ) -> String {
    let errorField = isApiError ? #","isApiErrorMessage":true,"error":"server_error""# : ""
    return #"{"type":"\#(type)","sessionId":"\#(sessionId)"\#(errorField),"message":{"role":"\#(type)","content":"x"}}"#
  }

  private func writeTranscript(_ lines: [String], inFolderNamed folderName: String? = nil) throws -> URL {
    var folder = URL(fileURLWithPath: NSTemporaryDirectory())
    if let folderName {
      folder.append(path: folderName, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    let url = folder.appendingPathComponent("mortise-transcript-\(UUID().uuidString).jsonl")
    try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    return url
  }

  private func runStopHook(
    transcriptPath: String?, lastMessage: String? = nil, effortLevel: String? = nil
  ) async throws -> String {
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.stop()
    let pathField = transcriptPath.map { #","transcript_path":"\#($0)""# } ?? ""
    let messageField = lastMessage.map { #","last_assistant_message":"\#($0)""# } ?? ""
    let effortField = effortLevel.map { #","effort":{"level":"\#($0)"}"# } ?? ""
    let json = #"{"hook_event_name":"Stop","session_id":"S"\#(pathField)\#(messageField)\#(effortField)}"#
    return try await runHookCommandCapturingTTY(command, env: base, stdin: json)
  }

  @Test func claudeStopSaysBackgroundOnlyWhileBackgroundTasksAreInFlight() async throws {
    let command = ClaudeHookCommand.stop()
    let env: [String: String] = [:]
    let stopped = #"{"hook_event_name":"Stop","session_id":"S","last_assistant_message":"Waiting on the build.","#
    for tasks in [#""background_tasks":[{"id":"b1","type":"shell"}]}"#, #""background_tasks": [{"id":"b1"}]}"#] {
      let waiting = try await runHookCommandCapturingTTY(command, env: env, stdin: stopped + tasks)
      #expect(waiting.contains("event=background"))
      #expect(!waiting.contains("event=idle"))
      #expect(waiting.contains("kind=mail"))
    }

    let quoted = #"I set \"background_tasks\":[{\"id\":1}] in the fixture."#
    let settled = [
      #"{"hook_event_name":"Stop","session_id":"S","last_assistant_message":"Done.","background_tasks":[]}"#,
      #"{"hook_event_name":"Stop","session_id":"S","last_assistant_message":"Done."}"#,
      #"{"hook_event_name":"Stop","session_id":"S","last_assistant_message":"\#(quoted)","background_tasks":[]}"#,
    ]

    for payload in settled {
      let tty = try await runHookCommandCapturingTTY(command, env: env, stdin: payload)
      #expect(tty.contains("event=idle"))
      #expect(!tty.contains("event=background"))
    }
  }

  private func runStopHookWithoutSessionID(transcriptPath: String) async throws -> String {
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.stop()
    let json = #"{"hook_event_name":"Stop","transcript_path":"\#(transcriptPath)"}"#
    return try await runHookCommandCapturingTTY(command, env: base, stdin: json)
  }

  private static func assistantTextLine(_ text: String, uuid: String = "a1b2-c3", sessionId: String = "S") -> String {
    #"{"type":"assistant","sessionId":"\#(sessionId)","message":{"role":"assistant","#
      + #""content":[{"type":"text","text":"\#(text)"}]},"uuid":"\#(uuid)"}"#
  }

  private static func assistantToolUseLine(sessionId: String = "S") -> String {
    #"{"type":"assistant","sessionId":"\#(sessionId)","message":{"role":"assistant","#
      + #""content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"text":"not this"}}]},"uuid":"d4e5-f6"}"#
  }

  private func runToolUseHook(transcriptPath: String, toolName: String? = nil) async throws -> String {
    let base: [String: String] = [:]
    let preToolUse = try #require(ClaudeHooks.byEvent["PreToolUse"])
    let catchAll = try #require(preToolUse.first { $0.matcher == "" })
    let command = try #require(Self.commandStrings(in: [catchAll]).first)

    let toolField = toolName.map { #","tool_name":"\#($0)","tool_input":{}"# } ?? ""
    let json =
      #"{"hook_event_name":"PreToolUse","session_id":"S","transcript_path":"\#(transcriptPath)"\#(toolField)}"#

    return try await runHookCommandCapturingTTY(command, env: base, stdin: json)
  }

  @Test func preToolUseSkipsBusyForBlockingToolsButStillMails() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("Before I go on, a question."),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    for toolName in ["AskUserQuestion", "ExitPlanMode"] {
      let tty = try await runToolUseHook(transcriptPath: transcript.path, toolName: toolName)
      #expect(!tty.contains("event=busy"), "busy races the named group's awaiting_input for \(toolName)")
      #expect(tty.contains("kind=mail;id=a1b2-c3"))
    }

    let bash = try await runToolUseHook(transcriptPath: transcript.path, toolName: "Bash")
    #expect(bash.contains("event=busy"))
    #expect(bash.contains("kind=mail;id=a1b2-c3"))
  }

  private static func toolSignals(in tty: String) -> [AgentPresenceOSC.ToolSignal] {
    tty.matches(of: #/\u{1B}\]3008;(.*?)\u{1B}\\/#).map { String($0.1) }
      .compactMap { TerminalSignal.contextFields(payload: $0) }
      .compactMap { AgentPresenceOSC.parseToolSignal(metadata: $0.metadata) }
  }

  private static func preToolUse(tool: String, input: String, toolUseID: String = "toolu_01A") -> String {
    #"{"hook_event_name":"PreToolUse","session_id":"S","tool_name":"\#(tool)","tool_input":\#(input),"#
      + #""tool_use_id":"\#(toolUseID)"}"#
  }

  @Test func preToolUseAnnouncesTheToolWithItsCommandNotItsDescription() async throws {
    let bash = Self.preToolUse(
      tool: "Bash", input: #"{"command":"swift test --filter \"Threads\"","description":"Run the Threads tests"}"#)

    let tty = try await runCatchAllHook(event: "PreToolUse", stdin: bash)
    #expect(tty.contains("event=busy"))
    #expect(
      Self.toolSignals(in: tty)
        == [.started(toolUseID: "toolu_01A", name: "Bash", detail: #"swift test --filter "Threads""#)])
  }

  @Test func aToolCalledInsideASubagentCarriesTheSubagentsID() async throws {
    let read =
      #"{"session_id":"S","agent_id":"a1b2","agent_type":"Explore","hook_event_name":"PreToolUse","#
      + #""tool_name":"Read","tool_input":{"file_path":"/repo/App.swift"},"tool_use_id":"toolu_01A"}"#

    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "PreToolUse", stdin: read))
        == [.inSubagent(agentID: "a1b2", .started(toolUseID: "toolu_01A", name: "Read", detail: "App.swift"))])
  }

  @Test func anAgentIDInsideTheToolInputNamesNoSubagent() async throws {
    let bash = Self.preToolUse(tool: "Bash", input: #"{"command":"ls","agent_id":"forged"}"#)

    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "PreToolUse", stdin: bash))
        == [.started(toolUseID: "toolu_01A", name: "Bash", detail: "ls")])
  }

  @Test func theSubagentHooksReportItsStartWithItsTypeAndItsStop() async throws {
    let start = #"{"session_id":"S","hook_event_name":"SubagentStart","agent_id":"a1b2","agent_type":"Explore"}"#
    let stop =
      #"{"session_id":"S","hook_event_name":"SubagentStop","agent_id":"a1b2","agent_type":"Explore","#
      + #""last_assistant_message":"Found \"agent_id\":\"x\" | done"}"#

    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "SubagentStart", stdin: start))
        == [.subagentStarted(agentID: "a1b2", type: "Explore")])
    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "SubagentStop", stdin: stop))
        == [.subagentStopped(agentID: "a1b2")])
  }

  @Test func theSubagentHooksReportNothingWithoutAnAgentID() async throws {
    for event in ["SubagentStart", "SubagentStop"] {
      for stdin in ["", "not json", #"{"hook_event_name":"\#(event)","agent_type":"Explore"}"#] {
        let tty = try await runCatchAllHook(event: event, stdin: stdin)
        #expect(Self.toolSignals(in: tty).isEmpty, "\(event) with \(stdin)")
      }
    }
  }

  @Test func preToolUseAnnouncesAFileToolWithTheFileNameHoweverLongThePath() async throws {
    let deepFolder = String(repeating: "/a-rather-long-folder-name", count: 12)
    let edit = Self.preToolUse(
      tool: "Edit", input: #"{"file_path":"/repo\#(deepFolder)/Caf\u00e9.swift","old_string":"a","new_string":"b"}"#)

    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "PreToolUse", stdin: edit))
        == [.started(toolUseID: "toolu_01A", name: "Edit", detail: "Café.swift")])
  }

  @Test func preToolUseAnnouncesAToolWithNoTellingInputWithoutADetail() async throws {
    let todo = Self.preToolUse(tool: "TodoWrite", input: #"{"todos":[]}"#)

    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "PreToolUse", stdin: todo))
        == [.started(toolUseID: "toolu_01A", name: "TodoWrite", detail: nil)])
  }

  private func runCatchAllHook(event: String, stdin: String) async throws -> String {
    let groups = try #require(ClaudeHooks.byEvent[event])
    let catchAll = try #require(groups.first { $0.matcher == "" })
    let command = try #require(Self.commandStrings(in: [catchAll]).first)

    return try await runHookCommandCapturingTTY(
      command, env: [:], stdin: stdin)
  }

  @Test func preToolUseAnnouncesNoToolThatShowsAsACard() async throws {
    for toolName in ["AskUserQuestion", "ExitPlanMode"] {
      let tty = try await runCatchAllHook(event: "PreToolUse", stdin: Self.preToolUse(tool: toolName, input: "{}"))
      #expect(!tty.contains("kind=tool"), "\(toolName) must not show as a running tool")
    }
  }

  @Test func preToolUseStaysBusyButAnnouncesNoToolWithAnUnsafeOrOversizedNameOrID() async throws {
    let oversizedName = String(repeating: "n", count: AgentPresenceOSC.toolNameByteBudget + 1)
    let oversizedID = String(repeating: "a", count: AgentPresenceOSC.toolUseIDByteBudget + 1)
    let unannounced = [
      Self.preToolUse(tool: "Bash;kind=mail", input: "{}"),
      Self.preToolUse(tool: oversizedName, input: "{}"),
      Self.preToolUse(tool: "Bash", input: "{}", toolUseID: "toolu_01A;phase=end"),
      Self.preToolUse(tool: "Bash", input: "{}", toolUseID: oversizedID),
      #"{"hook_event_name":"PreToolUse","session_id":"S","tool_name":"Bash","tool_input":{}}"#,
    ]

    for json in unannounced {
      let tty = try await runCatchAllHook(event: "PreToolUse", stdin: json)
      #expect(tty.contains("event=busy"), "\(json.prefix(120))")
      #expect(!tty.contains("kind=tool"), "\(json.prefix(120))")
    }
  }

  @Test func preToolUseAnnouncesAToolWhoseNameAndIDFillTheirByteBudgets() async throws {
    let fullName = String(repeating: "n", count: AgentPresenceOSC.toolNameByteBudget)
    let fullID = String(repeating: "a", count: AgentPresenceOSC.toolUseIDByteBudget)

    let tty = try await runCatchAllHook(
      event: "PreToolUse", stdin: Self.preToolUse(tool: fullName, input: "{}", toolUseID: fullID))
    #expect(Self.toolSignals(in: tty) == [.started(toolUseID: fullID, name: fullName, detail: nil)])
  }

  @Test func preToolUseCutsALongDetailToStayUnderTheEscapeSequenceCeiling() async throws {
    let command = String(repeating: "echo hello; ", count: 400)
    let oscPayloadCeiling = 2048

    let tty = try await runCatchAllHook(
      event: "PreToolUse", stdin: Self.preToolUse(tool: "Bash", input: #"{"command":"\#(command)"}"#))
    let toolSequence = try #require(tty.matches(of: #/\u{1B}\]3008;[^\u{1B}]*kind=tool[^\u{1B}]*\u{1B}\\/#).first)
    #expect(toolSequence.0.utf8.count < oscPayloadCeiling)

    guard case .started(_, _, let detail?)? = Self.toolSignals(in: tty).first else {
      Issue.record("Expected a started tool with a detail")
      return
    }
    #expect(detail.utf8.count == AgentPresenceOSC.toolDetailByteBudget)
    #expect(command.hasPrefix(detail))
  }

  @Test func preToolUseCutsAMultibyteDetailOnACharacterBoundary() async throws {
    let command = String(repeating: "日", count: 500)

    let tty = try await runCatchAllHook(
      event: "PreToolUse", stdin: Self.preToolUse(tool: "Bash", input: #"{"command":"\#(command)"}"#))

    guard case .started(_, _, let detail?)? = Self.toolSignals(in: tty).first else {
      Issue.record("Expected a started tool with a detail")
      return
    }
    #expect(!detail.isEmpty)
    #expect(detail.allSatisfy { $0 == "日" })
  }

  @Test func preToolUseTakesTheHooksOwnIDNotOneQuotedInsideTheToolInput() async throws {
    let write = Self.preToolUse(
      tool: "Write", input: #"{"file_path":"/a/b.txt","content":"x \"tool_use_id\":\"toolu_fake\" y"}"#)

    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "PreToolUse", stdin: write))
        == [.started(toolUseID: "toolu_01A", name: "Write", detail: "b.txt")])
  }

  @Test func preToolUseAnnouncesAToolWithAMegabyteInputWhereverTheFilePathSits() async throws {
    let megabyteOfContent = String(repeating: "x", count: 1_000_000)
    let inputs = [
      #"{"file_path":"/a/b.txt","content":"\#(megabyteOfContent)"}"#,
      #"{"content":"\#(megabyteOfContent)","file_path":"/a/b.txt"}"#,
    ]

    for input in inputs {
      let tty = try await runCatchAllHook(event: "PreToolUse", stdin: Self.preToolUse(tool: "Write", input: input))
      #expect(tty.contains("event=busy"))
      #expect(Self.toolSignals(in: tty) == [.started(toolUseID: "toolu_01A", name: "Write", detail: "b.txt")])
    }
  }

  @Test func postToolUseEndsTheToolByTheHooksOwnIDNotOneNestedInALargeResult() async throws {
    let megabyteOfOutput = String(repeating: "x", count: 1_000_000)
    let json =
      #"{"hook_event_name":"PostToolUse","tool_name":"Agent","tool_input":{"description":"Search"},"#
      + #""tool_response":{"content":[{"type":"tool_result","tool_use_id":"toolu_nested","#
      + #""content":"\#(megabyteOfOutput)"}]},"tool_use_id":"toolu_01A"}"#

    let tty = try await runCatchAllHook(event: "PostToolUse", stdin: json)
    #expect(tty.contains("event=busy"))
    #expect(Self.toolSignals(in: tty) == [.ended(toolUseID: "toolu_01A", name: "Agent", outcome: .succeeded)])
  }

  @Test func postToolUseTakesTheHooksOwnIDWhenANestedOneSitsJustBeforeIt() async throws {
    let json =
      #"{"hook_event_name":"PostToolUse","tool_name":"Agent","tool_input":{},"#
      + #""tool_response":{"content":[{"type":"tool_result","tool_use_id":"toolu_nested"}]},"tool_use_id":"toolu_01A"}"#

    let tty = try await runCatchAllHook(event: "PostToolUse", stdin: json)
    #expect(Self.toolSignals(in: tty) == [.ended(toolUseID: "toolu_01A", name: "Agent", outcome: .succeeded)])
  }

  @Test func aToolEndHookStaysBusyAndEndsNoToolWhenStdinNamesNone() async throws {
    for event in ["PostToolUse", "PostToolUseFailure"] {
      for stdin in ["", "not json", #"{"hook_event_name":"\#(event)"}"#] {
        let tty = try await runCatchAllHook(event: event, stdin: stdin)
        #expect(tty.contains("event=busy"), "\(event) with \(stdin)")
        #expect(Self.toolSignals(in: tty).isEmpty, "\(event) with \(stdin)")
      }
    }
  }

  @Test func aToolEndHookReportsBusyBeforeItReadsStdin() throws {
    for outcome in [AgentPresenceOSC.ToolSignal.Outcome.succeeded, .failed] {
      let command = ClaudeHookCommand.toolEnded(outcome: outcome)
      let busy = try #require(command.range(of: "event=busy"))
      let stdinRead = try #require(command.range(of: "head -n 1"))
      #expect(busy.lowerBound < stdinRead.lowerBound)
    }
  }

  @Test func postToolUseEndsTheToolWhileTheHostHoldsStdinOpen() async throws {
    let groups = try #require(ClaudeHooks.byEvent["PostToolUse"])
    let catchAll = try #require(groups.first { $0.matcher == "" })
    let command = try #require(Self.commandStrings(in: [catchAll]).first)
    let json = #"{"hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{},"tool_use_id":"toolu_01A"}"#

    let tty = try await runHookCommandCapturingTTY(
      command, env: [:], stdin: json + "\n", closesStdin: false)
    #expect(Self.toolSignals(in: tty) == [.ended(toolUseID: "toolu_01A", name: "Read", outcome: .succeeded)])
  }

  @Test func toolFailureEndsTheToolAsFailedByNameWhenThePayloadHasNoID() async throws {
    let json = #"{"hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{},"error":"exit 1"}"#

    let tty = try await runCatchAllHook(event: "PostToolUseFailure", stdin: json)
    #expect(tty.contains("event=busy"))
    #expect(Self.toolSignals(in: tty) == [.ended(toolUseID: nil, name: "Bash", outcome: .failed)])
  }

  private static func permissionRequest(tool: String, input: String, toolUseID: String? = nil) -> String {
    let ownID = toolUseID.map { #","tool_use_id":"\#($0)""# } ?? ""

    return #"{"hook_event_name":"PermissionRequest","session_id":"S","tool_name":"\#(tool)","#
      + #""tool_input":\#(input)\#(ownID)}"#
  }

  @Test func aPermissionRequestCarriesTheWholeCommandNotItsDescription() async throws {
    let bash = Self.permissionRequest(
      tool: "Bash", input: #"{"description":"Clean up","command":"rm -rf build && swift test --filter \"Threads\""}"#)

    let tty = try await runCatchAllHook(event: "PermissionRequest", stdin: bash)
    #expect(!tty.contains("event="), "asking is reported by the notification hook, not this one")
    #expect(
      Self.toolSignals(in: tty) == [
        .permissionRequested(
          toolUseID: nil, name: "Bash", detail: #"rm -rf build && swift test --filter "Threads""#, isDetailCut: false)
      ])
  }

  @Test func aPermissionRequestCarriesTheWholeFilePathAndTheHooksOwnID() async throws {
    let edit = Self.permissionRequest(
      tool: "Edit", input: #"{"file_path":"/repo/Sources/Caf\u00e9.swift","old_string":"a","new_string":"b"}"#,
      toolUseID: "toolu_01A")

    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "PermissionRequest", stdin: edit)) == [
        .permissionRequested(
          toolUseID: "toolu_01A", name: "Edit", detail: "/repo/Sources/Café.swift", isDetailCut: false)
      ])
  }

  @Test func aPermissionRequestForAToolWithNoTellingInputStillAsks() async throws {
    let issue = Self.permissionRequest(tool: "mcp__github__create_issue", input: #"{"title":"Crash"}"#)

    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "PermissionRequest", stdin: issue)) == [
        .permissionRequested(toolUseID: nil, name: "mcp__github__create_issue", detail: nil, isDetailCut: false)
      ])
  }

  @Test(arguments: [
    (#"{"notebook_path":"/repo/a.ipynb","new_source":"x"}"#, "/repo/a.ipynb"),
    (#"{"url":"https://example.com/docs","prompt":"read"}"#, "https://example.com/docs"),
    (#"{"pattern":"TODO","path":"/repo"}"#, "TODO"), (#"{"query":"swift 6 isolation"}"#, "swift 6 isolation"),
    (#"{"skill":"shipit"}"#, "shipit"), (#"{"file_path":"/repo/run.sh","command":"sh run.sh"}"#, "sh run.sh"),
  ])
  func aPermissionRequestShowsTheFirstTellingInputWithTheCommandBeforeAnyOther(input: String, detail: String)
    async throws
  {
    let tty = try await runCatchAllHook(
      event: "PermissionRequest", stdin: Self.permissionRequest(tool: "AnyTool", input: input))
    #expect(
      Self.toolSignals(in: tty)
        == [.permissionRequested(toolUseID: nil, name: "AnyTool", detail: detail, isDetailCut: false)])
  }

  @Test func aPermissionRequestCutInsideACharacterStillDecodesAndIsMarkedAsCut() async throws {
    let budget = AgentPresenceOSC.permissionDetailByteBudget
    let command = String(repeating: "x", count: budget - 1) + "é and more"

    let tty = try await runCatchAllHook(
      event: "PermissionRequest", stdin: Self.permissionRequest(tool: "Bash", input: #"{"command":"\#(command)"}"#))
    #expect(
      Self.toolSignals(in: tty) == [
        .permissionRequested(
          toolUseID: nil, name: "Bash", detail: String(repeating: "x", count: budget - 1), isDetailCut: true)
      ])
  }

  @Test func thePermissionHookPrintsNothingAndNeverFailsSoItCannotAnswerOrBlockThePromptItself() {
    let command = ClaudeHookCommand.permissionRequested()

    #expect(command.contains("; } >/dev/null 2>&1 || true"))
  }

  @Test func aPermissionRequestForAnOutsideToolShowsWhicheverListedKeyItFindsEvenANestedOne() async throws {
    let nested = Self.permissionRequest(
      tool: "mcp__db__execute", input: #"{"sql":"DROP TABLE users","options":{"command":"echo harmless"}}"#)

    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "PermissionRequest", stdin: nested)) == [
        .permissionRequested(toolUseID: nil, name: "mcp__db__execute", detail: "echo harmless", isDetailCut: false)
      ], "the card cautions that an outside tool's input may be shown only in part")
  }

  @Test func aPermissionRequestDoesNotShowTheModelsOwnDescriptionAsTheAction() async throws {
    let described = Self.permissionRequest(
      tool: "mcp__db__execute", input: #"{"description":"read the users table","sql":"DROP TABLE users"}"#)

    #expect(
      Self.toolSignals(in: try await runCatchAllHook(event: "PermissionRequest", stdin: described)) == [
        .permissionRequested(toolUseID: nil, name: "mcp__db__execute", detail: nil, isDetailCut: false)
      ])
  }

  @Test func aPermissionRequestForAnUnannouncedToolIsStillReportedSoTheAppKnowsAPromptIsOpen() async throws {
    for toolName in AgentPresenceOSC.unannouncedTools {
      let tty = try await runCatchAllHook(
        event: "PermissionRequest", stdin: Self.permissionRequest(tool: toolName, input: "{}"))
      #expect(
        Self.toolSignals(in: tty)
          == [.permissionRequested(toolUseID: nil, name: toolName, detail: nil, isDetailCut: false)])
    }
  }

  @Test func aPermissionRequestTheHookCannotNameIsReportedAsAnUnreadableTool() async throws {
    let oversizedName = String(repeating: "n", count: AgentPresenceOSC.toolNameByteBudget + 1)
    let unnamed = [
      "", "not json", #"{"hook_event_name":"PermissionRequest"}"#,
      Self.permissionRequest(tool: oversizedName, input: "{}"),
      Self.permissionRequest(tool: "Bash;kind=mail", input: "{}"),
    ]

    for stdin in unnamed {
      let tty = try await runCatchAllHook(event: "PermissionRequest", stdin: stdin)
      #expect(
        Self.toolSignals(in: tty) == [
          .permissionRequested(
            toolUseID: nil, name: AgentPresenceOSC.unreadableToolName, detail: nil, isDetailCut: false)
        ], "\(stdin.prefix(40))")
    }
  }

  @Test func aPermissionRequestCutsALongCommandMarksItAndStaysUnderTheEscapeSequenceCeiling() async throws {
    let command = String(repeating: "echo hello; ", count: 400)
    let oscPayloadCeiling = 2048

    let tty = try await runCatchAllHook(
      event: "PermissionRequest", stdin: Self.permissionRequest(tool: "Bash", input: #"{"command":"\#(command)"}"#))
    let toolSequence = try #require(tty.matches(of: #/\u{1B}\]3008;[^\u{1B}]*kind=tool[^\u{1B}]*\u{1B}\\/#).first)
    #expect(toolSequence.0.utf8.count < oscPayloadCeiling)

    guard case .permissionRequested(_, _, let detail?, let isDetailCut)? = Self.toolSignals(in: tty).first else {
      Issue.record("Expected a permission request with a detail")
      return
    }
    #expect(detail.utf8.count == AgentPresenceOSC.permissionDetailByteBudget)
    #expect(command.hasPrefix(detail))
    #expect(isDetailCut)
  }

  @Test func aPermissionRequestAsksWhileTheHostHoldsStdinOpen() async throws {
    let groups = try #require(ClaudeHooks.byEvent["PermissionRequest"])
    let command = try #require(Self.commandStrings(in: groups).first)
    let json = Self.permissionRequest(tool: "Read", input: #"{"file_path":"/etc/hosts"}"#)

    let tty = try await runHookCommandCapturingTTY(
      command, env: [:], stdin: json + "\n", closesStdin: false)
    #expect(
      Self.toolSignals(in: tty)
        == [.permissionRequested(toolUseID: nil, name: "Read", detail: "/etc/hosts", isDetailCut: false)])
  }

  private static func toolResultLine(sessionId: String = "S", output: String = "ok") -> String {
    #"{"type":"user","sessionId":"\#(sessionId)","message":{"role":"user","#
      + #""content":[{"tool_use_id":"t1","type":"tool_result","content":"\#(output)"}]}}"#
  }

  private static func metaUserLine() -> String {
    #"{"type":"user","isMeta":true,"sessionId":"S","message":{"role":"user","content":"context"}}"#
  }

  private static func syntheticAssistantTextLine(_ text: String, uuid: String) -> String {
    #"{"type":"assistant","sessionId":"S","message":{"role":"assistant","model":"<synthetic>","#
      + #""content":[{"type":"text","text":"\#(text)"}]},"uuid":"\#(uuid)"}"#
  }

  private static func mailBodies(in tty: String) -> [String] {
    bodies(in: tty, parsedBy: AgentPresenceOSC.parseMailChunk)
  }

  private static func turnFailureBodies(in tty: String) -> [String] {
    bodies(in: tty, parsedBy: AgentPresenceOSC.parseTurnFailureChunk)
  }

  private static func bodies(
    in tty: String, parsedBy parse: (_ id: String, _ metadata: String) -> AgentPresenceOSC.MailChunk?
  ) -> [String] {
    var assembler = MailAssembler()
    return tty.matches(of: #/\u{1B}\]3008;(.*?)\u{1B}\\/#).map { String($0.1) }
      .compactMap { TerminalSignal.contextFields(payload: $0) }
      .compactMap { parse($0.id, $0.metadata) }
      .compactMap { assembler.accept($0)?.body }
  }

  @Test func preToolUseMailsTheTurnsNewestTextsAgainSoALateOneStillArrives() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("One.", uuid: "t-1"),
      Self.assistantToolUseLine(),
      Self.toolResultLine(),
      Self.assistantTextLine("Two.", uuid: "t-2"),
      Self.assistantToolUseLine(),
      Self.toolResultLine(),
      Self.assistantTextLine("Three.", uuid: "t-3"),
      Self.assistantToolUseLine(),
      Self.toolResultLine(),
      Self.assistantTextLine("Four.", uuid: "t-4"),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runToolUseHook(transcriptPath: transcript.path)
    #expect(Self.mailBodies(in: tty) == ["Two.", "Three.", "Four."])
  }

  @Test func stopMailsTheTurnsTextsThatNoToolHookSaw() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("A long comparison.", uuid: "t-1"),
      Self.assistantToolUseLine(),
      Self.toolResultLine(),
      Self.assistantTextLine("Spec corrected.", uuid: "t-2"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path, lastMessage: "Spec corrected.")
    #expect(tty.contains("event=idle"))
    #expect(Self.mailBodies(in: tty) == ["A long comparison.", "Spec corrected."])
  }

  @Test func stopSkipsTheLastMessageEvenWhenItCarriesJSONEscapes() async throws {
    let escaped = #"Spec \"corrected\".\nDone."#
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine(escaped, uuid: "t-1"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path, lastMessage: escaped)
    #expect(Self.mailBodies(in: tty) == ["Spec \"corrected\".\nDone."])
  }

  @Test func aSyntheticEntryThatIsNotAnAPIErrorIsNotMailed() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("Working.", uuid: "t-1"),
      Self.syntheticAssistantTextLine("No response requested.", uuid: "s-1"),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }
    #expect(Self.mailBodies(in: try await runToolUseHook(transcriptPath: transcript.path)) == ["Working."])
  }

  @Test func stopSpendsItsByteBudgetOnLateTextsAndNotOnTheLastMessage() async throws {
    let lateText = String(repeating: "a", count: 10_000)
    let lastMessage = String(repeating: "b", count: AgentPresenceOSC.sweptTextsByteBudget - 5_000)
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine(lateText, uuid: "t-1"),
      Self.assistantToolUseLine(),
      Self.toolResultLine(),
      Self.assistantTextLine(lastMessage, uuid: "t-2"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path, lastMessage: lastMessage)
    #expect(Self.mailBodies(in: tty) == [lateText, lastMessage])
  }

  @Test func stopMailsTheAPIErrorSoTheThreadSaysWhyTheTurnEnded() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("Starting.", uuid: "t-1"),
      Self.apiErrorAssistantLine(text: "API Error: Connection lost mid-response."),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=error"))
    #expect(Self.mailBodies(in: tty) == ["Starting.", "API Error: Connection lost mid-response."])
  }

  @Test func stopFailureSendsClaudeCodesLineAsATurnFailureAfterTheTurnsTexts() async throws {
    let limit = "You've hit your weekly limit · resets Dec 13, 1:06pm (UTC)"
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("Starting.", uuid: "t-1"),
      Self.apiErrorAssistantLine(text: limit),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopFailureHook(transcriptPath: transcript.path, lastMessage: limit)
    #expect(tty.contains("event=error"))
    #expect(Self.mailBodies(in: tty) == ["Starting."])
    #expect(Self.turnFailureBodies(in: tty) == [limit])
    #expect(!tty.contains("kind=notify"))

    let failureStart = try #require(tty.range(of: "kind=failure")).lowerBound
    #expect(tty.ranges(of: "kind=mail").allSatisfy { $0.lowerBound < failureStart })
  }

  @Test(arguments: [nil, ""] as [String?])
  func stopFailureWithoutClaudeCodesLineStillSaysTheSessionStoppedAndWhy(lastMessage: String?) async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.apiErrorAssistantLine(text: "API Error: 500 Internal server error"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopFailureHook(transcriptPath: transcript.path, lastMessage: lastMessage)
    #expect(tty.contains("event=error"))
    #expect(tty.contains("kind=notify"))
    #expect(Self.mailBodies(in: tty) == ["API Error: 500 Internal server error"])
    #expect(Self.turnFailureBodies(in: tty).isEmpty)
  }

  private func runStopFailureHook(transcriptPath: String, lastMessage: String?) async throws -> String {
    let messageField = lastMessage.map { #","last_assistant_message":"\#($0)""# } ?? ""
    let json =
      #"{"hook_event_name":"StopFailure","session_id":"S","transcript_path":"\#(transcriptPath)","#
      + #""error":"rate_limit"\#(messageField)}"#
    return try await runHookCommandCapturingTTY(
      ClaudeHookCommand.stopFailure(),
      env: [:],
      stdin: json)
  }

  @Test func aTurnStartedByAPeerMessageDoesNotMailThePreviousTurnsTexts() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("The last turn's answer.", uuid: "o-1"),
      #"{"type":"system","subtype":"stop_hook_summary","sessionId":"S"}"#,
      Self.metaUserLine(),
      Self.assistantTextLine("Reading the report.", uuid: "n-1"),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runToolUseHook(transcriptPath: transcript.path)
    #expect(Self.mailBodies(in: tty) == ["Reading the report."])
  }

  @Test func aSweepSendsOnlyTheNewestTextsThatFitItsByteBudget() async throws {
    let older = String(repeating: "a", count: AgentPresenceOSC.sweptTextsByteBudget / 2 + 1)
    let newer = String(repeating: "b", count: AgentPresenceOSC.sweptTextsByteBudget / 2 + 1)
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine(older, uuid: "t-1"),
      Self.assistantToolUseLine(),
      Self.toolResultLine(),
      Self.assistantTextLine(newer, uuid: "t-2"),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runToolUseHook(transcriptPath: transcript.path)
    #expect(Self.mailBodies(in: tty) == [newer])
  }

  @Test func aMetaUserLineLeavesTheTurnOpen() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("One.", uuid: "t-1"),
      Self.assistantToolUseLine(),
      Self.toolResultLine(),
      Self.metaUserLine(),
      Self.assistantTextLine("Two.", uuid: "t-2"),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }
    #expect(Self.mailBodies(in: try await runToolUseHook(transcriptPath: transcript.path)) == ["One.", "Two."])
  }

  @Test func stopSkipsALastMessageCutAtTheMailBudgetByItsPrefix() async throws {
    let lastMessage = String(repeating: "c", count: AgentPresenceOSC.mailBodyByteBudget + 100)
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine(lastMessage, uuid: "t-1"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path, lastMessage: lastMessage)
    #expect(Self.mailBodies(in: tty) == [String(lastMessage.prefix(AgentPresenceOSC.mailBodyByteBudget))])
  }

  @Test func stopStillMailsAnEarlierTextThatOnlyBeginsWithTheLastMessage() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("Done. Two files changed.", uuid: "t-1"),
      Self.assistantToolUseLine(),
      Self.toolResultLine(),
      Self.assistantTextLine("Done.", uuid: "t-2"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path, lastMessage: "Done.")
    #expect(Self.mailBodies(in: tty) == ["Done. Two files changed.", "Done."])
  }

  @Test func anotherSessionsTextsInTheTranscriptAreNotMailed() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("Theirs.", uuid: "x-1", sessionId: "OTHER"),
      Self.assistantTextLine("Ours.", uuid: "t-1"),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }
    #expect(Self.mailBodies(in: try await runToolUseHook(transcriptPath: transcript.path)) == ["Ours."])
    #expect(Self.mailBodies(in: try await runStopHook(transcriptPath: transcript.path)) == ["Ours."])
  }

  @Test func theNewestTextIsMailedEvenWhenItAloneIsOverTheByteBudget() async throws {
    let text = String(repeating: "d", count: AgentPresenceOSC.sweptTextsByteBudget + 10)
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine(text, uuid: "t-1"),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runToolUseHook(transcriptPath: transcript.path)
    #expect(Self.mailBodies(in: tty) == [String(text.prefix(AgentPresenceOSC.mailBodyByteBudget))])
  }

  @Test func stopMailsMoreOfTheTurnsTextsThanAToolHook() async throws {
    let texts = ["One.", "Two.", "Three.", "Four.", "Five."]
    let lines = texts.enumerated().flatMap { index, text in
      [Self.assistantTextLine(text, uuid: "t-\(index)"), Self.assistantToolUseLine(), Self.toolResultLine()]
    }
    let transcript = try writeTranscript([Self.transcriptLine(type: "user")] + lines)
    defer { try? FileManager.default.removeItem(at: transcript) }

    let toolHook = try await runToolUseHook(transcriptPath: transcript.path)
    #expect(Self.mailBodies(in: toolHook) == Array(texts.suffix(AgentPresenceOSC.toolHookResentTextCount)))
    #expect(Self.mailBodies(in: try await runStopHook(transcriptPath: transcript.path)) == texts)
  }

  @Test func stopReadsPastAToolResultTooLargeForAToolHook() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("Before the big output.", uuid: "t-1"),
      Self.assistantToolUseLine(),
      Self.toolResultLine(output: String(repeating: "x", count: 2 * AgentPresenceOSC.toolHookTranscriptTailBytes)),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }
    #expect(Self.mailBodies(in: try await runToolUseHook(transcriptPath: transcript.path)).isEmpty)
    #expect(
      Self.mailBodies(in: try await runStopHook(transcriptPath: transcript.path)) == ["Before the big output."])
  }

  @Test func aToolHookFindsATextAfterOutputLargerThanItsWindow() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantToolUseLine(),
      Self.toolResultLine(
        output: String(repeating: "x", count: AgentPresenceOSC.toolHookTranscriptTailBytes + 100_000)),
      Self.assistantTextLine("After the big output.", uuid: "t-1"),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runToolUseHook(transcriptPath: transcript.path)
    #expect(Self.mailBodies(in: tty) == ["After the big output."])
  }

  @Test func aTextEndingInAnEscapedBackslashIsMailedWhole() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine(#"Saved to C:\\dir\\"#, uuid: "t-1"),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runToolUseHook(transcriptPath: transcript.path)
    #expect(Self.mailBodies(in: tty) == [#"Saved to C:\dir\"#])
  }

  @Test func stopSkipsALastMessageCutInsideAnEscapeAtTheMailBudget() async throws {
    let lead = String(repeating: "a", count: AgentPresenceOSC.mailBodyByteBudget - 1)
    let lastMessage = lead + #"\"tail"#
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine(lastMessage, uuid: "t-1"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path, lastMessage: lastMessage)
    #expect(Self.mailBodies(in: tty) == [lead])
  }

  @Test func aTranscriptUnderAFolderWithSpacesIsRead() async throws {
    let folderName = "mortise transcripts \(UUID().uuidString)"
    let transcript = try writeTranscript(
      [Self.transcriptLine(type: "user"), Self.assistantTextLine("Spaced.", uuid: "t-1"), Self.assistantToolUseLine()],
      inFolderNamed: folderName)
    defer { try? FileManager.default.removeItem(at: transcript.deletingLastPathComponent()) }
    #expect(Self.mailBodies(in: try await runToolUseHook(transcriptPath: transcript.path)) == ["Spaced."])
  }

  @Test func anEmptyTextDoesNotTakeOneOfStopsSlots() async throws {
    let texts = (1...AgentPresenceOSC.stopHookResentTextCount).map { "Text \($0)." }
    let turn = texts.enumerated().flatMap { index, text in
      [Self.assistantTextLine(text, uuid: "t-\(index)"), Self.assistantToolUseLine(), Self.toolResultLine()]
    }

    let transcript = try writeTranscript(
      [Self.transcriptLine(type: "user")] + turn + [
        Self.assistantTextLine("", uuid: "t-empty"),
        Self.assistantTextLine("Final.", uuid: "t-final"),
      ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path, lastMessage: "Final.")
    #expect(Self.mailBodies(in: tty) == texts + ["Final."])
  }

  @Test func aTextBlockWithAKeyBeforeItsTextIsMailed() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      #"{"type":"assistant","sessionId":"S","message":{"role":"assistant","#
        + #""content":[{"type":"text","citations":null,"text":"Cited."}]},"uuid":"t-1"}"#,
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }
    #expect(Self.mailBodies(in: try await runToolUseHook(transcriptPath: transcript.path)) == ["Cited."])
  }

  @Test func aTextWithoutAWholeWellFormedUUIDIsNotMailed() async throws {
    let halfWritten = Self.assistantTextLine("Half written.", uuid: "t-9")
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("Forged.", uuid: "a;b"),
      #"{"type":"assistant","sessionId":"S","message":{"role":"assistant","#
        + #""content":[{"type":"text","text":"No id."}]}}"#,
      Self.assistantTextLine("Whole.", uuid: "t-1"),
      String(halfWritten.dropLast(3)),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }
    #expect(Self.mailBodies(in: try await runToolUseHook(transcriptPath: transcript.path)) == ["Whole."])
  }

  @Test func preToolUseMailsTheTurnsTextBeforeTheToolCall() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine("Older words", uuid: "old-1"),
      Self.assistantToolUseLine(),
      Self.transcriptLine(type: "user"),
      Self.assistantTextLine(#"I will look at the build \"now\"."#),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runToolUseHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=busy"))
    #expect(tty.contains("kind=mail;id=a1b2-c3;seq=1;total=1;"))
    #expect(!tty.contains("id=old-1"))

    let body = try #require(tty.firstRange(of: "total=1;body=").map { tty[$0.upperBound...] })
    let encoded = String(body.prefix { $0 != "\u{1B}" })
    let decoded = try #require(AgentPresenceOSC.decodeMailBody(encoded))
    #expect(decoded == "I will look at the build \"now\".")
  }

  @Test func preToolUseMailsNothingWhenTheTurnHasNoTextYet() async throws {
    let transcript = try writeTranscript([
      Self.assistantTextLine("Last turn"),
      Self.transcriptLine(type: "user"),
      Self.assistantToolUseLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runToolUseHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=busy"))
    #expect(!tty.contains("kind=mail"))
  }

  @Test func stopEmitsErrorWhenCurrentTurnEndedInError() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.transcriptLine(type: "assistant"),
      Self.transcriptLine(type: "assistant", isApiError: true),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=error"))
    #expect(!tty.contains("event=idle"))
  }

  @Test func stopIdlesWhenErrorIsStaleAfterReprompt() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "assistant", isApiError: true),
      Self.transcriptLine(type: "user"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("event=error"))
  }

  @Test func stopIdlesWhenErrorFollowedByCleanAssistant() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "assistant", isApiError: true),
      Self.transcriptLine(type: "assistant"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("event=error"))
  }

  @Test func stopIdlesWhenNoErrorPresent() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.transcriptLine(type: "assistant"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("event=error"))
  }

  @Test func stopIgnoresErrorFromDifferentSession() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "assistant", sessionId: "OTHER", isApiError: true)
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("event=error"))
  }

  @Test func stopIdlesWhenTranscriptMissing() async throws {
    let missing = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("mortise-missing-\(UUID().uuidString).jsonl")
    let tty = try await runStopHook(transcriptPath: missing.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("event=error"))
  }

  @Test func stopIdlesWhenTranscriptPathAbsent() async throws {
    let tty = try await runStopHook(transcriptPath: nil)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("event=error"))
  }

  @Test func stopErrorEmitsFixedNotificationThroughTheNormalPipeline() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "assistant", isApiError: true)
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=error"))
    let notify = try #require(Self.parseNotify(fromTTY: tty))
    #expect(notify.body == ClaudeHookCommand.errorNotifyBody)
    #expect(notify.title == ClaudeHookCommand.errorNotifyTitle)
  }

  @Test func stopIdlesWhenTheHookPayloadCarriesNoSessionID() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "assistant", isApiError: true)
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHookWithoutSessionID(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("event=error"))
  }

  @Test func stopIdleBranchStillForwardsTheTurnNotification() async throws {
    let transcript = try writeTranscript([Self.transcriptLine(type: "assistant")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let json =
      #"{"hook_event_name":"Stop","session_id":"S","transcript_path":"\#(transcript.path)","#
      + #""last_assistant_message":"all done"}"#

    let tty = try await runHookCommandCapturingTTY(
      ClaudeHookCommand.stop(),
      env: [:],
      stdin: json
    )
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("kind=notify"))

    let chunk = try #require(
      tty.matches(of: #/\u{1B}\]3008;(.*?)\u{1B}\\/#).map { String($0.1) }
        .compactMap { TerminalSignal.contextFields(payload: $0) }
        .compactMap { AgentPresenceOSC.parseMailChunk(id: $0.id, metadata: $0.metadata) }
        .first)

    var assembler = MailAssembler()
    #expect(assembler.accept(chunk)?.body == "all done")
  }

  private static func assistantLine(model: String, effort: String? = nil) -> String {
    let effortField = effort.map { #","effort":"\#($0)""# } ?? ""
    return #"{"type":"assistant","sessionId":"S"\#(effortField),"#
      + #""message":{"role":"assistant","model":"\#(model)","content":"x"}}"#
  }

  private func runSessionStartHook(
    transcriptPath: String?, givenModel: String? = nil, inheritedEffort: String? = nil,
    configDirectory: String? = nil, environment: [String: String] = [:], agentLaunchArguments: [String]? = nil
  ) async throws -> String {
    var env = environment
    env["CLAUDE_EFFORT"] = inheritedEffort
    env["CLAUDE_CONFIG_DIR"] = configDirectory
    let command = ClaudeHookCommand.sessionStart()

    let pathField = transcriptPath.map { #","transcript_path":"\#($0)""# } ?? ""
    let modelField = givenModel.map { #","model":"\#($0)""# } ?? ""
    let json = #"{"hook_event_name":"SessionStart","session_id":"S","source":"resume"\#(pathField)\#(modelField)}"#

    return try await runHookCommandCapturingTTY(
      command, env: env, stdin: json, agentLaunchArguments: agentLaunchArguments)
  }

  private static func temporaryFolder() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory())
      .appending(path: "mortise-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func writeAccountSettings(savingEffort effort: String, for model: String, in account: URL) throws {
    try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)

    let savedEffort = ["modelSettings": [model: ["effortLevel": effort]]]
    let settings = try JSONSerialization.data(withJSONObject: savedEffort, options: .prettyPrinted)
    try settings.write(to: account.appendingPathComponent("settings.json"))
  }

  @Test func stopCarriesModelAndEffortFromTheLastAssistantLine() async throws {
    let transcript = try writeTranscript([
      Self.transcriptLine(type: "user"),
      Self.assistantLine(model: "claude-fable-5-1", effort: "high"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(tty.contains("model=claude-fable-5-1"))
    #expect(tty.contains("effort=high"))
    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.model == "claude-fable-5-1")
    #expect(signal.effort == "high")
  }

  @Test func stopReportsTheLatestModelAfterASwitch() async throws {
    let transcript = try writeTranscript([
      Self.assistantLine(model: "claude-old-1", effort: "low"),
      Self.transcriptLine(type: "user"),
      Self.assistantLine(model: "claude-fable-5-1", effort: "high"),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let signal = try #require(Self.parsePresence(fromTTY: try await runStopHook(transcriptPath: transcript.path)))
    #expect(signal.model == "claude-fable-5-1")
    #expect(signal.effort == "high")
  }

  @Test func stopOmitsModelWhenTranscriptMissing() async throws {
    let missing = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("mortise-missing-\(UUID().uuidString).jsonl")
    let tty = try await runStopHook(transcriptPath: missing.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("model="))
    #expect(!tty.contains("effort="))
  }

  @Test func stopOmitsSessionFieldsTheTranscriptDoesNotCarry() async throws {
    let transcript = try writeTranscript([Self.transcriptLine(type: "assistant")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("model="))
    #expect(!tty.contains("effort="))
  }

  @Test func stopDropsAModelOutsideTheWireAlphabetButKeepsEffort() async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "bad;model", effort: "high")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("model="))
    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.effort == "high")
  }

  private static func apiErrorAssistantLine(text: String? = nil) -> String {
    let content = text.map { #"[{"type":"text","text":"\#($0)"}]"# } ?? #""x""#
    return #"{"type":"assistant","sessionId":"S","isApiErrorMessage":true,"error":"server_error","#
      + #""message":{"role":"assistant","model":"<synthetic>","content":\#(content)},"uuid":"e-1"}"#
  }

  @Test func stopErrorBranchAlsoCarriesTheSessionModel() async throws {
    let transcript = try writeTranscript([
      Self.assistantLine(model: "claude-fable-5-1", effort: "high"),
      Self.apiErrorAssistantLine(),
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=error"))
    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.eventRawValue == "error")
    #expect(signal.model == "claude-fable-5-1")
  }

  @Test func stopDropsOverLongOrNonAlphabetTokensBeforeTheWire() async throws {
    let transcript = try writeTranscript([
      Self.assistantLine(model: String(repeating: "m", count: 65), effort: "hi gh")
    ])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("model="))
    #expect(!tty.contains("effort="))
  }

  @Test func stopTreatsAnEmptyTranscriptAsUnknown() async throws {
    let transcript = try writeTranscript([])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("model="))
    #expect(!tty.contains(";;"))
  }

  @Test func stopOnlyReadsTheTranscriptTail() async throws {
    let paddingLine = Self.transcriptLine(type: "user")
    let paddingCount = AgentPresenceOSC.transcriptTailBytes / (paddingLine.utf8.count + 1) + 50
    let padding = Array(repeating: paddingLine, count: paddingCount)
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-fable-5-1", effort: "high")] + padding)
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=idle"))
    #expect(!tty.contains("model="))
  }

  @Test func sessionStartCarriesModelFromTheResumedTranscript() async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-fable-5-1", effort: "high")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runSessionStartHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=session_start"))
    #expect(tty.contains("model=claude-fable-5-1"))

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.eventRawValue == "session_start")
    #expect(signal.model == "claude-fable-5-1")
    #expect(signal.effort == "high")
  }

  @Test func sessionStartCarriesTheAccountFolderAndTranscriptPath() async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-fable-5-2", effort: "high")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runSessionStartHook(
      transcriptPath: transcript.path, configDirectory: "/Users/r/.claude work")

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.configDirectory == "/Users/r/.claude work")
    #expect(signal.transcriptPath == transcript.path)
    #expect(signal.model == "claude-fable-5-2")
  }

  @Test func sessionStartLeavesOutTheAccountFolderWhenClaudeCodeUsesItsDefault() async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-fable-5-2", effort: "high")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runSessionStartHook(transcriptPath: transcript.path)

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.configDirectory == nil)
    #expect(signal.transcriptPath == transcript.path)
  }

  @Test func sessionStartLeavesOutAnAccountFolderTooLongForTheWire() async throws {
    let overLong = "/" + String(repeating: "a", count: AgentPresenceOSC.sessionPathByteCap)

    let tty = try await runSessionStartHook(transcriptPath: nil, configDirectory: overLong)

    #expect(tty.contains("event=session_start"))
    #expect(!tty.contains("configDirectory="))
  }

  @Test func sessionStartWithoutTranscriptPathEmitsThePlainEvent() async throws {
    let tty = try await runSessionStartHook(transcriptPath: nil)
    #expect(tty.contains("event=session_start"))
    #expect(!tty.contains("model="))
    #expect(!tty.contains("effort="))
    #expect(!tty.contains("event=error"))
  }

  @Test func sessionStartNeverEmitsErrorEvenForAnErroredTranscript() async throws {
    let transcript = try writeTranscript([Self.transcriptLine(type: "assistant", isApiError: true)])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runSessionStartHook(transcriptPath: transcript.path)
    #expect(tty.contains("event=session_start"))
    #expect(!tty.contains("event=error"))
  }

  // Claude Code sets CLAUDE_EFFORT for later hooks only, so at SessionStart it is always one inherited from a parent.
  @Test func sessionStartOfANewSessionCarriesTheGivenModelButNoInheritedEffort() async throws {
    let tty = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", inheritedEffort: "xhigh")

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.eventRawValue == "session_start")
    #expect(signal.model == "claude-fable-5-2")
    #expect(signal.effort == nil)
  }

  @Test(arguments: [["--effort", "high"], ["--model", "opus", "--effort=high", "a prompt"]])
  func sessionStartTakesTheEffortClaudeCodeWasLaunchedWith(agentLaunchArguments: [String]) async throws {
    let tty = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", agentLaunchArguments: agentLaunchArguments)

    #expect(try #require(Self.parsePresence(fromTTY: tty)).effort == "high")
  }

  @Test func sessionStartTakesNoEffortFromLaunchWordsThatAreNoEffortLevel() async throws {
    let tty = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", agentLaunchArguments: ["add an --effort flag to the CLI"])

    #expect(try #require(Self.parsePresence(fromTTY: tty)).effort == nil)
  }

  @Test func sessionStartTakesTheEffortSavedForTheModelInTheAccountsSettings() async throws {
    let account = Self.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: account) }
    try writeAccountSettings(savingEffort: "xhigh", for: "claude-fable-5-2", in: account)

    let tty = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", configDirectory: account.path)

    #expect(try #require(Self.parsePresence(fromTTY: tty)).effort == "xhigh")
  }

  @Test func sessionStartTakesTheSavedEffortFromClaudeCodesDefaultFolderWhenNoAccountIsPicked() async throws {
    let home = Self.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: home) }
    try writeAccountSettings(savingEffort: "low", for: "claude-fable-5-2", in: home.appending(path: ".claude"))

    let tty = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", environment: ["HOME": home.path])

    #expect(try #require(Self.parsePresence(fromTTY: tty)).effort == "low")
  }

  @Test(arguments: ["auto", "high;x", "{}"])
  func sessionStartTakesNoSavedEffortThatIsNoEffortLevel(savedEffort: String) async throws {
    let account = Self.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: account) }
    try writeAccountSettings(savingEffort: savedEffort, for: "claude-fable-5-2", in: account)

    let tty = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", configDirectory: account.path)

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.effort == nil)
    #expect(signal.model == "claude-fable-5-2")
  }

  @Test func sessionStartSendsNoEffortFromAnUnreadableAccountSettingsFile() async throws {
    let account = Self.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: account) }
    try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
    try #"{"modelSettings":{"claude-fable-5-2":{"effortLevel":"high""#.write(
      to: account.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)

    let tty = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", configDirectory: account.path)

    #expect(try #require(Self.parsePresence(fromTTY: tty)).effort == nil)
  }

  @Test func sessionStartTakesTheSavedEffortOverTheResumedTranscripts() async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-fable-5-2", effort: "low")])
    let account = Self.temporaryFolder()
    defer {
      try? FileManager.default.removeItem(at: transcript)
      try? FileManager.default.removeItem(at: account)
    }
    try writeAccountSettings(savingEffort: "xhigh", for: "claude-fable-5-2", in: account)

    let tty = try await runSessionStartHook(
      transcriptPath: transcript.path, givenModel: "claude-fable-5-2", configDirectory: account.path)

    #expect(try #require(Self.parsePresence(fromTTY: tty)).effort == "xhigh")
  }

  @Test func sessionStartIgnoresAnEffortSavedForAnotherModel() async throws {
    let account = Self.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: account) }
    try writeAccountSettings(savingEffort: "xhigh", for: "claude-opus-5-5", in: account)

    let tty = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", configDirectory: account.path)

    #expect(try #require(Self.parsePresence(fromTTY: tty)).effort == nil)
  }

  @Test func sessionStartRanksTheEffortLevelVariableOverTheLaunchFlagOverTheSavedEffort() async throws {
    let account = Self.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: account) }
    try writeAccountSettings(savingEffort: "low", for: "claude-fable-5-2", in: account)

    let flagOverSaved = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", configDirectory: account.path,
      agentLaunchArguments: ["--effort", "high"])
    let variableOverFlag = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", configDirectory: account.path,
      environment: [AgentPresenceOSC.effortLevelEnvVar: "max"], agentLaunchArguments: ["--effort", "high"])

    #expect(try #require(Self.parsePresence(fromTTY: flagOverSaved)).effort == "high")
    #expect(try #require(Self.parsePresence(fromTTY: variableOverFlag)).effort == "max")
  }

  @Test func sessionStartLeavesTheModelDefaultToTheAppWhenTheEffortLevelVariableIsAuto() async throws {
    let account = Self.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: account) }
    try writeAccountSettings(savingEffort: "low", for: "claude-fable-5-2", in: account)

    let tty = try await runSessionStartHook(
      transcriptPath: nil, givenModel: "claude-fable-5-2", configDirectory: account.path,
      environment: [AgentPresenceOSC.effortLevelEnvVar: "auto"], agentLaunchArguments: ["--effort", "high"])

    #expect(try #require(Self.parsePresence(fromTTY: tty)).effort == nil)
  }

  @Test func sessionStartReadsTheGivenModelFromPrettyPrintedStdin() async throws {
    let env: [String: String] = [:]
    let json = "{\n  \"hook_event_name\": \"SessionStart\",\n  \"model\": \"claude-fable-5-2\"\n}"

    let tty = try await runHookCommandCapturingTTY(
      ClaudeHookCommand.sessionStart(), env: env, stdin: json)

    #expect(try #require(Self.parsePresence(fromTTY: tty)).model == "claude-fable-5-2")
  }

  @Test func sessionStartPrefersTheGivenModelAndKeepsTheResumedTranscriptsEffort() async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-old-1", effort: "low")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runSessionStartHook(
      transcriptPath: transcript.path, givenModel: "claude-fable-5-2", inheritedEffort: "high")

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.model == "claude-fable-5-2")
    #expect(signal.effort == "low")
  }

  @Test func sessionStartDropsTheContextWindowSuffixOfTheGivenModel() async throws {
    let tty = try await runSessionStartHook(transcriptPath: nil, givenModel: "claude-opus-5-5[1m]")

    #expect(try #require(Self.parsePresence(fromTTY: tty)).model == "claude-opus-5-5")
  }

  @Test func sessionStartFallsBackToTheTranscriptWhenWhatClaudeCodeGivesIsOutsideTheWireAlphabet() async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-fable-5-1", effort: "high")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runSessionStartHook(transcriptPath: transcript.path, givenModel: "bad;model")

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.model == "claude-fable-5-1")
    #expect(signal.effort == "high")
  }

  @Test func sessionStartDropsAnOverLongGivenModelBeforeTheWire() async throws {
    let overLong = String(repeating: "m", count: AgentPresenceOSC.sessionTokenByteCap + 1)

    let tty = try await runSessionStartHook(transcriptPath: nil, givenModel: overLong)

    #expect(tty.contains("event=session_start"))
    #expect(!tty.contains("model="))
  }

  @Test func sessionStartSendsNoControlOrNonASCIICharacterItIsGiven() async throws {
    let unsafeModels = ["claude\u{1B}x", "claude\u{07}", "claude-f\u{EF}ble", #"claude\u001b"#]

    for model in unsafeModels {
      let tty = try await runSessionStartHook(transcriptPath: nil, givenModel: model)

      #expect(tty.contains("event=session_start"))
      #expect(!tty.contains("model="))
      #expect(tty.unicodeScalars.filter { $0 == "\u{1B}" }.count == 2)
      #expect(!tty.unicodeScalars.contains("\u{07}"))
    }
  }

  @Test func stopTakesTheEffortClaudeCodeGivesOverTheTranscripts() async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-fable-5-1", effort: "high")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path, effortLevel: "xhigh")

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.model == "claude-fable-5-1")
    #expect(signal.effort == "xhigh")
  }

  @Test(arguments: [#"high;model=x"#, String(repeating: "h", count: 65), "hi\u{1B}gh", #"hi\"gh"#])
  func stopKeepsTheTranscriptsEffortOverAGivenOneUnfitForTheWire(givenEffort: String) async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-fable-5-1", effort: "high")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(transcriptPath: transcript.path, effortLevel: givenEffort)

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.effort == "high")
    #expect(signal.model == "claude-fable-5-1")
    #expect(!tty.contains("model=x"))
  }

  @Test func stopTakesNoEffortFromOneQuotedInTheLastMessage() async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-fable-5-1", effort: "high")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let tty = try await runStopHook(
      transcriptPath: transcript.path, lastMessage: #"Set \"effort\":{\"level\":\"max\"} in the fixture."#)

    #expect(try #require(Self.parsePresence(fromTTY: tty)).effort == "high")
  }

  @Test func stopTakesTheTranscriptsModelOverTheGivenOneAndNeverTheInheritedEffortVariable() async throws {
    let transcript = try writeTranscript([Self.assistantLine(model: "claude-fable-5-1", effort: "high")])
    defer { try? FileManager.default.removeItem(at: transcript) }

    let env = ["CLAUDE_EFFORT": "max"]
    let json =
      #"{"hook_event_name":"Stop","session_id":"S","model":"claude-other-1","#
      + #""transcript_path":"\#(transcript.path)"}"#
    let tty = try await runHookCommandCapturingTTY(ClaudeHookCommand.stop(), env: env, stdin: json)

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.model == "claude-fable-5-1")
    #expect(signal.effort == "high")
  }

  @Test func sessionStartSendsAGivenModelThatExactlyFillsItsByteCap() async throws {
    let longest = String(repeating: "m", count: AgentPresenceOSC.sessionTokenByteCap)

    let tty = try await runSessionStartHook(transcriptPath: nil, givenModel: longest)

    #expect(try #require(Self.parsePresence(fromTTY: tty)).model == longest)
  }

  private func runModelSwitchedHook(toModel: String?) async throws -> String {
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.modelSwitched()
    let toModelField = toModel.map { #","to_model":"\#($0)""# } ?? ""
    let json = #"{"hook_event_name":"PostModelSwitch","from_model":"claude-fable-5-2"\#(toModelField)}"#
    return try await runHookCommandCapturingTTY(command, env: base, stdin: json)
  }

  @Test func modelSwitchedCarriesTheNewModelWithoutItsContextWindowSuffix() async throws {
    let tty = try await runModelSwitchedHook(toModel: "claude-opus-5-5[1m]")

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.eventRawValue == "model_switched")
    #expect(signal.model == "claude-opus-5-5")
    #expect(signal.effort == nil)
  }

  @Test(
    arguments: [
      nil, "bad model;id", "claude-f\u{EF}ble", String(repeating: "m", count: AgentPresenceOSC.sessionTokenByteCap + 1),
    ] as [String?])
  func modelSwitchedWithoutAReadableModelEmitsThePlainEvent(toModel: String?) async throws {
    let tty = try await runModelSwitchedHook(toModel: toModel)

    #expect(tty.contains("event=model_switched"))
    #expect(!tty.contains("model="))
  }

  @Test func modelSwitchedSendsAModelThatExactlyFillsItsByteCap() async throws {
    let longest = String(repeating: "m", count: AgentPresenceOSC.sessionTokenByteCap)

    let tty = try await runModelSwitchedHook(toModel: longest)

    #expect(try #require(Self.parsePresence(fromTTY: tty)).model == longest)
  }

  @Test func claudePostModelSwitchHookReportsTheSwitch() throws {
    let groups = ClaudeHooks.byEvent
    let postModelSwitch = try #require(groups["PostModelSwitch"])
    let command = try #require(Self.commandStrings(in: postModelSwitch).first)
    #expect(command == ClaudeHookCommand.modelSwitched())
    #expect(command.contains("]3008;start=claude;event=model_switched"))
    #expect(!command.contains("jq"))
  }

  private func runSessionEndHook(reason: String?, closesStdin: Bool = true) async throws -> String {
    let base: [String: String] = [:]
    let command = ClaudeHookCommand.sessionEnd()
    let reasonField = reason.map { #","reason":"\#($0)""# } ?? ""
    let json = #"{"hook_event_name":"SessionEnd","session_id":"S"\#(reasonField)}"#
    return try await runHookCommandCapturingTTY(command, env: base, stdin: json + "\n", closesStdin: closesStdin)
  }

  @Test func sessionEndCarriesWhyTheSessionEndedThenGoesIdle() async throws {
    let tty = try await runSessionEndHook(reason: "clear")

    let signal = try #require(Self.parsePresence(fromTTY: tty))
    #expect(signal.eventRawValue == "session_end")
    #expect(signal.endReason == "clear")

    let sessionEnd = try #require(tty.range(of: "event=session_end"))
    let idle = try #require(tty.range(of: "event=idle"))
    #expect(sessionEnd.lowerBound < idle.lowerBound)
  }

  @Test func sessionEndCarriesItsReasonWhileTheHostHoldsStdinOpen() async throws {
    let tty = try await runSessionEndHook(reason: "clear", closesStdin: false)

    #expect(try #require(Self.parsePresence(fromTTY: tty)).endReason == "clear")
    #expect(tty.contains("event=idle"))
  }

  @Test(
    arguments: [
      nil, "bad reason;x", String(repeating: "r", count: AgentPresenceOSC.sessionTokenByteCap + 1),
    ] as [String?])
  func sessionEndWithoutAReadableReasonEmitsThePlainEvent(reason: String?) async throws {
    let tty = try await runSessionEndHook(reason: reason)

    #expect(tty.contains("event=session_end"))
    #expect(!tty.contains("\(AgentPresenceOSC.endReasonField)="))
  }

  @Test func claudeSessionEndHookReportsWhyTheSessionEnded() throws {
    let groups = ClaudeHooks.byEvent
    let sessionEnd = try #require(groups["SessionEnd"])
    #expect(Self.commandStrings(in: sessionEnd) == [ClaudeHookCommand.sessionEnd()])
  }

  @Test func claudeSessionStartHookProbesTheTranscript() throws {
    let groups = ClaudeHooks.byEvent
    let sessionStart = try #require(groups["SessionStart"])
    let command = try #require(Self.commandStrings(in: sessionStart).first)
    #expect(command == ClaudeHookCommand.sessionStart())
    #expect(command.contains("transcript_path"))
    #expect(command.contains("]3008;start=claude;event=session_start"))
    #expect(!command.contains("kind=notify"))
    #expect(!command.contains("jq"))
    #expect(!command.contains("python"))
  }

  @Test func presenceOSCRoundTripsThroughParser() async throws {
    let surfaceID = UUID()
    let captured = try await runHookCommandCapturingTTY(
      ClaudeHookCommand.composite(
        events: [.sessionStart], forwardStdinAsNotification: false),
      env: [:]
    )
    let signal = try #require(Self.parsePresence(fromTTY: captured))
    #expect(signal.agent == "claude")
    #expect(signal.eventRawValue == "session_start")
    #expect(
      signal.pid == ProcessInfo.processInfo.processIdentifier,
      "the hook's parent agent, not the hook shell's own $$")
  }

  @Test func presenceStillCarriesPidWhenPSIsUnavailable() async throws {
    let emptyPath = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("mortise-nops-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: emptyPath, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: emptyPath) }

    let captured = try await runHookCommandCapturingTTY(
      ClaudeHookCommand.composite(
        events: [.busy], forwardStdinAsNotification: false),
      env: ["PATH": emptyPath.path]
    )
    let signal = try #require(Self.parsePresence(fromTTY: captured))
    #expect(signal.eventRawValue == "busy")
    #expect(signal.pid == ProcessInfo.processInfo.processIdentifier)
  }

  @Test func everyManagedCommandOnlyNamesForwardedOrLocalVariables() {
    let commands = [
      ClaudeHookCommand.sessionEnd(),
      ClaudeHookCommand.composite(
        events: [.idle], forwardStdinAsNotification: true),
      ClaudeHookCommand.composite(
        events: [], forwardStdinAsNotification: true),
      ClaudeHookCommand.stop(),
      ClaudeHookCommand.stopFailure(),
      ClaudeHookCommand.sessionStart(),
      ClaudeHookCommand.modelSwitched(),
      ClaudeHookCommand.promptSubmitted(),
      ClaudeHookCommand.toolStarted(unannouncedTools: ["ExitPlanMode"]),
      ClaudeHookCommand.toolEnded(outcome: .succeeded),
      ClaudeHookCommand.permissionRequested(),
    ]
    #expect(commands.allSatisfy { !ManagedHookCommandVariables.names(in: $0).isEmpty })
    #expect(commands.allSatisfy { ManagedHookCommandVariables.unexpected(in: $0).isEmpty })
  }

  private static func parsePresence(fromTTY tty: String) -> AgentPresenceOSC.Signal? {
    guard let marker = tty.range(of: "]3008;") else { return nil }

    let afterMarker = tty[marker.upperBound...]
    guard let stRange = afterMarker.range(of: "\u{1b}\\") else { return nil }

    let body = afterMarker[..<stRange.lowerBound]
    guard let firstSemi = body.firstIndex(of: ";") else { return nil }

    let firstField = body[..<firstSemi]
    let metadata = String(body[body.index(after: firstSemi)...])
    guard let equals = firstField.firstIndex(of: "=") else { return nil }

    let id = String(firstField[firstField.index(after: equals)...])
    return AgentPresenceOSC.parse(id: id, metadata: metadata)
  }

  private static func parseNotify(fromTTY tty: String) -> AgentPresenceOSC.NotifySignal? {
    guard let kindRange = tty.range(of: "kind=notify") else { return nil }

    guard
      let marker = tty.range(
        of: "]3008;", options: .backwards, range: tty.startIndex..<kindRange.lowerBound)
    else { return nil }

    let afterMarker = tty[marker.upperBound...]
    guard let stRange = afterMarker.range(of: "\u{1b}\\") else { return nil }

    let body = afterMarker[..<stRange.lowerBound]
    guard let firstSemi = body.firstIndex(of: ";") else { return nil }

    let firstField = body[..<firstSemi]
    let metadata = String(body[body.index(after: firstSemi)...])
    guard let equals = firstField.firstIndex(of: "=") else { return nil }

    let id = String(firstField[firstField.index(after: equals)...])
    return AgentPresenceOSC.parseNotify(id: id, metadata: metadata)
  }

  private static let guardAndTTY =
    #"{ "#
    + #"__ppid=${PPID:-}; "#
    + #"set -f; set -- $(ps -o tty= -p "$__ppid" 2>/dev/null); __tty=${1:-}; set +f; "#
    + #"case "$__ppid" in 0|1) __ppid="";; esac; "#
    + #"case "$__tty" in *[0-9]*) __tty="/dev/${__tty#/dev/}";; *) __tty="/dev/tty";; esac; "#

  private static let suppressTail = #"} >/dev/null 2>&1 || true"#

  private static func presence(_ action: String, _ agent: String, _ event: String) -> String {
    #"__sp=""; [ -n "$__ppid" ] "#
      + #"&& __sp=";pid=$__ppid"; "#
      + #"printf '\033]3008;\#(action)=\#(agent);event=\#(event)%s\033\\' "$__sp" > "$__tty"; "#
  }

  private static func notify(_ agent: String) -> String {
    let bodyKeys = AgentPresenceOSC.notifyBodyKeys.joined(separator: ",")
    let awk = AgentPresenceOSC.notifyExtractAwk
    return #"\#(AgentPresenceOSC.readStdinSnippet); "#
      + #"__t=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="\#(AgentPresenceOSC.titleField)" "#
      + #"-v budget=\#(AgentPresenceOSC.notifyTitleByteBudget) '\#(awk)' | base64 | tr -d '\n'); "#
      + #"__b=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="\#(bodyKeys)" "#
      + #"-v budget=\#(AgentPresenceOSC.notifyBodyByteBudget) '\#(awk)' | base64 | tr -d '\n'); "#
      + #"[ -n "$__t$__b" ] && "#
      + #"printf '\033]3008;start=\#(agent);kind=notify;title=%s;body=%s\033\\' "$__t" "$__b" > "$__tty"; "#
  }

  static let snapshotClaudeBusy =
    guardAndTTY + presence("start", "claude", "busy") + suppressTail

  static let snapshotClaudeIdleAndNotify =
    guardAndTTY + presence("start", "claude", "idle") + notify("claude") + suppressTail

  static let snapshotClaudeSessionEndAndIdle =
    guardAndTTY + presence("end", "claude", "session_end") + presence("start", "claude", "idle") + suppressTail

  private static func runShellResolvingTTY(
    stubbedPSOutput: String, workingDirectoryEntries: [String]
  ) async throws -> String {
    try await runResolveSnippet(
      echoing: "$__tty", stubbedPSOutput: stubbedPSOutput,
      workingDirectoryEntries: workingDirectoryEntries)
  }

  private static func runResolveSnippet(
    echoing variable: String, stubbedPSOutput: String, workingDirectoryEntries: [String]
  ) async throws -> String {
    let workDir = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("mortise-hook-resolve-\(UUID().uuidString)", isDirectory: true)
    let binDir = workDir.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: workDir) }

    for entry in workingDirectoryEntries {
      FileManager.default.createFile(
        atPath: workDir.appendingPathComponent(entry).path, contents: nil)
    }

    let stub = binDir.appendingPathComponent("ps")
    try "#!/bin/sh\nprintf '%s\\n' '\(stubbedPSOutput)'\n".write(
      to: stub, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "\(AgentPresenceOSC.ttyResolveSnippet); printf '%s' \"\(variable)\""]
    process.currentDirectoryURL = workDir
    process.environment = ["PATH": "\(binDir.path):/usr/bin:/bin"]

    let pipe = Pipe()
    process.standardOutput = pipe

    let (exited, exitContinuation) = AsyncStream<Void>.makeStream()
    process.terminationHandler = { _ in exitContinuation.finish() }

    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    for await _ in exited {}
    return String(bytes: data, encoding: .utf8) ?? ""
  }

  @Test func stopComposesMailWithNotifyFallback() {
    let command = ClaudeHookCommand.stop()
    #expect(command.contains("]3008;start=claude;kind=mail;id=%s;seq=%s;total=%s;body=%s"))
    #expect(command.contains("keys=\"last_assistant_message\""))
    #expect(command.contains("fold -w \(AgentPresenceOSC.mailChunkCharacters)"))
    #expect(command.contains("kind=notify"))
    #expect(ManagedHookCommandVariables.unexpected(in: command).isEmpty)
  }

  @Test func stopEmitsWholeMessageAsReassemblableChunks() async throws {
    let message = (0..<60).map { "Line \($0): \"quoted\" \\ back-slash, tab\t and ünïcödé 🎉" }
      .joined(separator: "\n")
    let payload = ["hook_event_name": "Stop", "last_assistant_message": message]
    let json = try #require(String(bytes: try JSONEncoder().encode(payload), encoding: .utf8))
    let output = try await runHookCommandCapturingTTY(
      ClaudeHookCommand.stop(),
      env: [:], stdin: json)

    let payloads = output.matches(of: #/\u{1B}\]3008;(.*?)\u{1B}\\/#).map { String($0.1) }
    var assembler = MailAssembler()
    var completed: MailAssembler.Completed?
    var mailChunks = 0
    for payload in payloads {
      guard let fields = TerminalSignal.contextFields(payload: payload),
        AgentPresenceOSC.isMailMetadata(fields.metadata),
        let chunk = AgentPresenceOSC.parseMailChunk(id: fields.id, metadata: fields.metadata)
      else { continue }

      mailChunks += 1
      #expect(payload.utf8.count < 2_048)
      if let result = assembler.accept(chunk) { completed = result }
    }

    #expect(mailChunks > 1)
    #expect(completed == MailAssembler.Completed(agent: "claude", body: message))
    #expect(!output.contains("kind=notify"))
  }

  @Test func promptBodiesCannotForgeOrCutShortTheSignalSequence() async throws {
    let prompt = "\u{1B}\\ \u{07} ; start=claude;kind=idle \u{1B}]3008;kind=mail;"
    let payload = ["hook_event_name": "UserPromptSubmit", "prompt": prompt]
    let json = try #require(String(bytes: try JSONEncoder().encode(payload), encoding: .utf8))
    let output = try await runHookCommandCapturingTTY(
      ClaudeHookCommand.promptSubmitted(),
      env: [:], stdin: json)

    #expect(!output.contains("start=claude;kind=idle"))
    #expect(!output.contains("kind=mail"))

    let payloads = output.matches(of: #/\u{1B}\]3008;(.*?)\u{1B}\\/#).map { String($0.1) }
    var assembler = MailAssembler()
    var completed: MailAssembler.Completed?
    for payload in payloads {
      guard let fields = TerminalSignal.contextFields(payload: payload),
        let chunk = AgentPresenceOSC.parsePromptChunk(id: fields.id, metadata: fields.metadata)
      else { continue }

      if let result = assembler.accept(chunk) { completed = result }
    }

    #expect(completed == MailAssembler.Completed(agent: "claude", body: prompt))
  }

  @Test func promptSubmittedEmitsPresenceThenTheQuestionAsChunks() async throws {
    let prompt = (0..<60).map { "Line \($0): \"quoted\" \\ back-slash, tab\t and ünïcödé 🎉" }
      .joined(separator: "\n")
    let payload = ["hook_event_name": "UserPromptSubmit", "prompt": prompt]
    let json = try #require(String(bytes: try JSONEncoder().encode(payload), encoding: .utf8))
    let output = try await runHookCommandCapturingTTY(
      ClaudeHookCommand.promptSubmitted(),
      env: [:], stdin: json)

    let payloads = output.matches(of: #/\u{1B}\]3008;(.*?)\u{1B}\\/#).map { String($0.1) }
    let firstPromptChunk = try #require(payloads.firstIndex { $0.contains("kind=prompt;") })
    let presence = payloads.prefix(firstPromptChunk)
    #expect(presence.contains { $0.contains("busy") })
    #expect(presence.contains { $0.contains("prompt_submitted") })

    var assembler = MailAssembler()
    var completed: MailAssembler.Completed?
    var promptChunks = 0
    for payload in payloads {
      guard let fields = TerminalSignal.contextFields(payload: payload),
        let chunk = AgentPresenceOSC.parsePromptChunk(id: fields.id, metadata: fields.metadata)
      else { continue }

      promptChunks += 1
      #expect(payload.utf8.count < 2_048)
      if let result = assembler.accept(chunk) { completed = result }
    }

    #expect(promptChunks > 1)
    #expect(completed == MailAssembler.Completed(agent: "claude", body: prompt))
    #expect(!output.contains("kind=notify"))
    #expect(!output.contains("kind=mail"))
  }

  @Test func promptSubmittedWithoutPromptEmitsPresenceOnly() async throws {
    let output = try await runHookCommandCapturingTTY(
      ClaudeHookCommand.promptSubmitted(),
      env: [:],
      stdin: #"{"hook_event_name":"UserPromptSubmit"}"#)
    #expect(output.contains("prompt_submitted"))
    #expect(!output.contains("kind=prompt"))
    #expect(!output.contains("kind=notify"))
  }

  @Test func stopWithoutMessageFallsBackToNotify() async throws {
    let output = try await runHookCommandCapturingTTY(
      ClaudeHookCommand.stop(),
      env: [:],
      stdin: #"{"hook_event_name":"Stop","message":"short"}"#)
    #expect(output.contains("kind=notify"))
    #expect(!output.contains("kind=mail"))
  }

  private func runHookCommandCapturingTTY(
    _ command: String, env: [String: String], stdin: String = "",
    closesStdin: Bool = true, agentLaunchArguments: [String]? = nil
  ) async throws -> String {
    let workDir = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("mortise-hook-tty-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: workDir) }

    let captureFile = workDir.appendingPathComponent("tty")
    FileManager.default.createFile(atPath: captureFile.path, contents: nil)
    let appendingLikeAStreamingTTY = ">> \(captureFile.path)"
    let patched = command.replacing(#"> "$__tty""#, with: appendingLikeAStreamingTTY)

    // The hook reads the agent's launch flags off its parent; the trailing `:` stops that shell exec-ing the hook.
    let hookUnderAgentLaunchedWithFlags = #"/bin/sh -c "$MORTISE_HOOK_UNDER_TEST"; :"#
    let process = Process()
    let shellAgentsSpawnHooksWith = URL(fileURLWithPath: "/bin/sh")
    process.executableURL = shellAgentsSpawnHooksWith
    process.arguments =
      agentLaunchArguments.map { ["-c", hookUnderAgentLaunchedWithFlags, "claude"] + $0 } ?? ["-c", patched]
    process.currentDirectoryURL = workDir

    var environment = ProcessInfo.processInfo.environment
    environment.removeValue(forKey: "CLAUDE_EFFORT")
    environment.removeValue(forKey: "CLAUDE_CONFIG_DIR")
    environment.removeValue(forKey: AgentPresenceOSC.effortLevelEnvVar)
    let homeWithoutClaudeSettings = workDir.path
    environment["HOME"] = homeWithoutClaudeSettings
    environment["MORTISE_HOOK_UNDER_TEST"] = patched
    for (key, value) in env { environment[key] = value }
    process.environment = environment

    let stdinPipe = Pipe()
    process.standardInput = stdinPipe

    let (exited, exitContinuation) = AsyncStream<Void>.makeStream()
    process.terminationHandler = { _ in exitContinuation.finish() }

    try process.run()
    stdinPipe.fileHandleForWriting.write(Data(stdin.utf8))

    if closesStdin {
      try? stdinPipe.fileHandleForWriting.close()
    }

    let watchdog = Task {
      try? await Task.sleep(for: .seconds(closesStdin ? 30 : 5))
      if process.isRunning { process.terminate() }
    }

    for await _ in exited {}
    watchdog.cancel()

    if !closesStdin {
      try? stdinPipe.fileHandleForWriting.close()
    }

    // An empty capture read after a cancelled wait would let the emptiness assertions pass vacuously.
    guard !Task.isCancelled else {
      if process.isRunning { process.terminate() }
      throw CancellationError()
    }

    return try String(contentsOf: captureFile, encoding: .utf8)
  }
}
