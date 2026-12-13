import Foundation
import Testing

@testable import ClaudeMortise

struct AgentPresenceOSCTests {
  @Test func chunkParseRejectsATotalOrMessageIDNoHookSends() {
    let max = AgentPresenceOSC.maxChunkCount
    let longID = String(repeating: "a", count: AgentPresenceOSC.maxMessageIDLength + 1)

    #expect(
      AgentPresenceOSC.parseMailChunk(id: "claude", metadata: "kind=mail;id=7;seq=1;total=\(max);body=QUJD") != nil)
    #expect(
      AgentPresenceOSC.parseMailChunk(id: "claude", metadata: "kind=mail;id=7;seq=1;total=\(max + 1);body=QUJD") == nil)
    #expect(
      AgentPresenceOSC.parsePromptChunk(id: "claude", metadata: "kind=prompt;id=7;seq=1;total=999999999;body=QUJD")
        == nil)
    #expect(
      AgentPresenceOSC.parseMailChunk(id: "claude", metadata: "kind=mail;id=\(longID);seq=1;total=1;body=QUJD") == nil)
  }

  @Test func aRepeatedEventOrKindKeyRejectsTheWholeSignal() {
    #expect(AgentPresenceOSC.parse(id: "claude", metadata: "event=busy;event=idle") == nil)
    #expect(AgentPresenceOSC.parseFields("kind=mail;kind=notify") == nil)
    #expect(!AgentPresenceOSC.isNotifyMetadata("kind=mail;kind=notify"))
    #expect(AgentPresenceOSC.parse(id: "claude", metadata: "event=busy;pid=1;pid=2")?.pid == 2)
  }

  @Test func aSubagentStartCarriesItsIDAndTypeAndAStopItsID() {
    let type = Data("plugin:code reviewer".utf8).base64EncodedString()

    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=agentstart;id=;name=;subagent=a1b2;body=\(type)")
        == .subagentStarted(agentID: "a1b2", type: "plugin:code reviewer"))
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=agentstart;id=;name=;subagent=a1b2;body=")
        == .subagentStarted(agentID: "a1b2", type: nil))
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=agentstop;id=;name=;subagent=a1b2")
        == .subagentStopped(agentID: "a1b2"))
  }

  @Test func aSubagentSignalNeedsASafeAgentID() {
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=agentstart;subagent=;body=") == nil)
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=agentstop;subagent=a/b") == nil)
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=agentstop") == nil)
  }

  @Test func aToolSignalFromASubagentIsWrappedWithItsAgentID() {
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=start;id=toolu_01A;name=Read;subagent=a1b2;body=")
        == .inSubagent(agentID: "a1b2", .started(toolUseID: "toolu_01A", name: "Read", detail: nil)))
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=fail;id=toolu_01A;name=Read;subagent=a1b2")
        == .inSubagent(agentID: "a1b2", .ended(toolUseID: "toolu_01A", name: "Read", outcome: .failed)))
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=end;id=toolu_01A;name=Read;subagent=")
        == .ended(toolUseID: "toolu_01A", name: "Read", outcome: .succeeded))
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=start;id=;name=Read;subagent=a1b2") == nil)
  }

  @Test func aStartToolSignalCarriesItsIDNameAndDetail() {
    let detail = Data("Run the tests".utf8).base64EncodedString()

    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=start;id=toolu_01A;name=Bash;body=\(detail)")
        == .started(toolUseID: "toolu_01A", name: "Bash", detail: "Run the tests"))
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=start;id=toolu_01B;name=TodoWrite;body=")
        == .started(toolUseID: "toolu_01B", name: "TodoWrite", detail: nil))
  }

  @Test func anEndToolSignalCarriesItsOutcomeAndNoDetail() {
    let detail = Data("Run the tests".utf8).base64EncodedString()

    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=end;id=toolu_01A;name=Bash;body=\(detail)")
        == .ended(toolUseID: "toolu_01A", name: "Bash", outcome: .succeeded))
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=fail;id=toolu_01A;name=Bash")
        == .ended(toolUseID: "toolu_01A", name: "Bash", outcome: .failed))
  }

  @Test func aToolSignalNeedsBothIDAndNameToStartButEitherToEnd() {
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=start;id=;name=Bash") == nil)
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=start;id=toolu_01A;name=") == nil)

    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=end;id=;name=Bash")
        == .ended(toolUseID: nil, name: "Bash", outcome: .succeeded))
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=end;id=toolu_01A;name=")
        == .ended(toolUseID: "toolu_01A", name: nil, outcome: .succeeded))
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=end;id=;name=") == nil)
  }

  @Test func aToolSignalWithAnUnknownPhaseOrAnotherKindIsRejected() {
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=later;id=t;name=Bash") == nil)
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;id=t;name=Bash") == nil)
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=mail;phase=end;id=t;name=Bash") == nil)
  }

  @Test func aToolSignalDropsAnOversizedOrUnsafeIDOrName() {
    let longName = String(repeating: "a", count: AgentPresenceOSC.toolNameByteBudget + 1)
    let longID = String(repeating: "a", count: AgentPresenceOSC.toolUseIDByteBudget + 1)

    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=end;id=;name=\(longName)") == nil)
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=end;id=;name=Ba sh") == nil)
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=start;id=\(longID);name=Bash") == nil)
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=end;id=t/1;name=Bash")
        == .ended(toolUseID: nil, name: "Bash", outcome: .succeeded))
  }

  @Test func aToolSignalKeepsAnIDAndNameAtExactlyTheirByteBudgets() {
    let fullID = String(repeating: "a", count: AgentPresenceOSC.toolUseIDByteBudget)
    let fullName = String(repeating: "n", count: AgentPresenceOSC.toolNameByteBudget)

    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=start;id=\(fullID);name=\(fullName)")
        == .started(toolUseID: fullID, name: fullName, detail: nil))
  }

  @Test func aToolSignalDropsANonASCIIName() {
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=start;id=toolu_01A;name=Bäsh") == nil)
  }

  @Test func aStartToolSignalWithAnUndecodableDetailStartsWithoutOne() {
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=start;id=toolu_01A;name=Bash;body=!!not-base64!!")
        == .started(toolUseID: "toolu_01A", name: "Bash", detail: nil))
  }

  @Test func aPermissionSignalCarriesItsToolAndDetailWithOrWithoutAnID() {
    let command = Data("rm -rf build".utf8).base64EncodedString()

    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=ask;id=toolu_01A;name=Bash;body=\(command)")
        == .permissionRequested(toolUseID: "toolu_01A", name: "Bash", detail: "rm -rf build", isDetailCut: false))
    #expect(
      AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=ask;id=;name=mcp__github__create_issue;body=")
        == .permissionRequested(toolUseID: nil, name: "mcp__github__create_issue", detail: nil, isDetailCut: false))
  }

  @Test func aPermissionSignalWithoutAToolNameIsDropped() {
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=ask;id=toolu_01A;name=") == nil)
    #expect(AgentPresenceOSC.parseToolSignal(metadata: "kind=tool;phase=ask;id=toolu_01A;name=Ba sh") == nil)
  }

  @Test func aPermissionDetailThatFillsItsByteBudgetIsMarkedAsCut() {
    let budget = AgentPresenceOSC.permissionDetailByteBudget
    let detail = { (byteCount: Int) in Data(String(repeating: "x", count: byteCount).utf8).base64EncodedString() }

    guard
      case .permissionRequested(_, _, _, let isShortCut)? = AgentPresenceOSC.parseToolSignal(
        metadata: "kind=tool;phase=ask;id=;name=Bash;body=\(detail(budget - 1))"),
      case .permissionRequested(_, _, let full?, let isFullCut)? = AgentPresenceOSC.parseToolSignal(
        metadata: "kind=tool;phase=ask;id=;name=Bash;body=\(detail(budget))")
    else {
      Issue.record("Expected two permission requests")
      return
    }

    #expect(!isShortCut)
    #expect(isFullCut)
    #expect(full.utf8.count == budget)
  }

  @Test func onlyToolKindMetadataIsToolMetadata() {
    #expect(AgentPresenceOSC.isToolMetadata("kind=tool;phase=end"))
    #expect(!AgentPresenceOSC.isToolMetadata("event=busy"))
    #expect(!AgentPresenceOSC.isToolMetadata("kind=notify;title=;body="))
  }

  @Test func aToolsDetailIsItsFirstTellingInputWithTheCommandAheadOfItsDescription() {
    #expect(
      AgentPresenceOSC.toolDetailKeys
        == ["file_path", "notebook_path", "command", "description", "pattern", "url", "query", "skill"])
    #expect(AgentPresenceOSC.toolDetail(in: ["description": "Run the tests", "command": "swift test"]) == "swift test")
    #expect(AgentPresenceOSC.toolDetail(in: ["command": "", "description": "Run the tests"]) == "Run the tests")
    #expect(AgentPresenceOSC.toolDetail(in: ["skill": "shipit", "query": "swift 6"]) == "swift 6")
    #expect(AgentPresenceOSC.toolDetail(in: ["todos": "[]"]) == nil)
    #expect(AgentPresenceOSC.toolDetail(in: [:]) == nil)
  }

  @Test func aToolsDetailReducesAPathToItsFileName() {
    #expect(AgentPresenceOSC.toolDetail(in: ["file_path": "/repo/Sources/App.swift", "command": "ls"]) == "App.swift")
    #expect(AgentPresenceOSC.toolDetail(in: ["notebook_path": "/repo/notes/a.ipynb"]) == "a.ipynb")
    #expect(AgentPresenceOSC.toolDetail(in: ["url": "https://example.com/docs"]) == "https://example.com/docs")
  }

  @Test func parsesValidSignal() {
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=busy")
    #expect(signal?.agent == "claude")
    #expect(signal?.eventRawValue == "busy")
  }

  @Test func parsesASignalNamingAnUnknownAgentWithoutResolvingIt() {
    let signal = AgentPresenceOSC.parse(id: "otheragent", metadata: "event=busy")
    #expect(signal?.agent == "otheragent")
    #expect(signal?.eventRawValue == "busy")
    #expect(signal?.agent != AgentPresenceOSC.agentID)
  }

  @Test func rejectsEmptyId() {
    #expect(AgentPresenceOSC.parse(id: "", metadata: "event=busy") == nil)
  }

  @Test func rejectsMissingEvent() {
    #expect(AgentPresenceOSC.parse(id: "claude", metadata: "pid=5") == nil)
  }

  @Test func rejectsUnknownEvent() {
    #expect(AgentPresenceOSC.parse(id: "claude", metadata: "event=not_a_real_event") == nil)
  }

  @Test func ignoresUnknownFieldsAndOrdering() {
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "extra=1;token=zzz;event=session_start")
    #expect(signal?.eventRawValue == "session_start")
    #expect(signal?.agent == "claude")
  }

  @Test func skipsBareSegmentWithoutEquals() {
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "garbage;event=idle")
    #expect(signal?.eventRawValue == "idle")
  }

  @Test func emitMetadataRoundTripsThroughParse() {
    for event in [HookEvent.sessionStart, .sessionEnd, .busy, .awaitingInput, .idle] {
      let metadata = AgentPresenceOSC.metadata(event: event)
      let signal = AgentPresenceOSC.parse(id: "claude", metadata: metadata)
      #expect(signal?.eventRawValue == event.rawValue)
    }
  }

  @Test func parsesPositivePidField() {
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=busy;pid=4321")
    #expect(signal?.pid == 4321)
  }

  @Test func absentPidParsesAsNil() {
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=busy")
    #expect(signal?.eventRawValue == "busy")
    #expect(signal?.pid == nil)
  }

  @Test func rejectsNonPositiveAndGarbagePid() {
    for raw in ["0", "-7", "abc", ""] {
      let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=busy;pid=\(raw)")
      #expect(signal?.eventRawValue == "busy")
      #expect(signal?.pid == nil)
    }
  }

  @Test func rejectsPidThatOverflowsPidT() {
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=busy;pid=99999999999999")
    #expect(signal?.pid == nil)
  }

  @Test func metadataPidSuffixRoundTripsThroughParse() {
    let metadata = AgentPresenceOSC.metadata(event: .busy, pidSuffix: ";pid=99")
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: metadata)
    #expect(signal?.pid == 99)
  }

  @Test func actionMapsSessionEndToEndElseStart() {
    #expect(AgentPresenceOSC.action(for: .sessionEnd) == "end")

    for event in [HookEvent.sessionStart, .busy, .awaitingInput, .idle] {
      #expect(AgentPresenceOSC.action(for: event) == "start")
    }
  }

  @Test func parsesModelAndEffortFields() {
    let signal = AgentPresenceOSC.parse(
      id: "claude", metadata: "event=idle;model=claude-fable-5-1;effort=high")
    #expect(signal?.eventRawValue == "idle")
    #expect(signal?.model == "claude-fable-5-1")
    #expect(signal?.effort == "high")
  }

  @Test func signalWithoutSessionFieldsHasNilModelAndEffort() {
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=busy;pid=7")
    #expect(signal != nil)
    #expect(signal?.model == nil)
    #expect(signal?.effort == nil)
  }

  @Test(arguments: [
    "bad model",
    "bad/model",
    "",
    String(repeating: "a", count: 65),
  ])
  func rejectsMalformedModelWithoutDroppingTheSignal(model: String) {
    let signal = AgentPresenceOSC.parse(
      id: "claude", metadata: "event=idle;model=\(model);effort=high")
    #expect(signal?.eventRawValue == "idle")
    #expect(signal?.model == nil)
    #expect(signal?.effort == "high")
  }

  @Test func acceptsModelAtTheByteCap() {
    let model = String(repeating: "m", count: AgentPresenceOSC.sessionTokenByteCap)
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=idle;model=\(model)")
    #expect(signal?.model == model)
  }

  @Test func aSessionEndForClearCarriesItsReason() {
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=session_end;pid=42;endReason=clear")

    #expect(signal?.eventRawValue == "session_end")
    #expect(signal?.endReason == AgentPresenceOSC.clearReason)
  }

  @Test(arguments: ["prompt_input_exit", "logout", ""])
  func aSessionEndForAnyOtherReasonCarriesNoClearReason(reason: String) {
    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=session_end;pid=42;endReason=\(reason)")

    #expect(signal?.eventRawValue == "session_end")
    #expect(signal?.endReason != AgentPresenceOSC.clearReason)
  }

  @Test func parsesTheAccountFolderAndTranscriptPathFromPaddedBase64() {
    let folder = Data("/Users/r/.claude personal".utf8).base64EncodedString()
    let transcript = Data("/Users/r/projects/p/S2.jsonl".utf8).base64EncodedString()

    let signal = AgentPresenceOSC.parse(
      id: "claude", metadata: "event=session_start;configDirectory=\(folder);transcriptPath=\(transcript)")

    #expect(folder.hasSuffix("=") && transcript.hasSuffix("="))
    #expect(signal?.configDirectory == "/Users/r/.claude personal")
    #expect(signal?.transcriptPath == "/Users/r/projects/p/S2.jsonl")
  }

  @Test func acceptsASessionPathAtTheByteCap() {
    let longest = String(repeating: "a", count: AgentPresenceOSC.sessionPathByteCap)
    let value = Data(longest.utf8).base64EncodedString()

    let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=session_start;transcriptPath=\(value)")

    #expect(signal?.transcriptPath == longest)
  }

  @Test func dropsASessionPathThatIsNotBase64HasControlCharactersOrIsTooLong() {
    let control = Data("/Users/r/\u{1B}]0;x".utf8).base64EncodedString()
    let tooLong = Data(String(repeating: "a", count: AgentPresenceOSC.sessionPathByteCap + 1).utf8)
      .base64EncodedString()

    for value in ["not base64!", control, tooLong, ""] {
      let signal = AgentPresenceOSC.parse(id: "claude", metadata: "event=session_start;transcriptPath=\(value)")
      #expect(signal?.transcriptPath == nil)
      #expect(signal?.eventRawValue == "session_start")
    }
  }

  private static func field(_ text: String) -> String {
    guard let json = try? JSONEncoder().encode(text) else { return "" }

    return Data(json.dropFirst().dropLast()).base64EncodedString()
  }

  private static func notifyMeta(title: String? = nil, body: String? = nil) -> String {
    AgentPresenceOSC.notifyMetadata(title: title.map(field) ?? "", body: body.map(field) ?? "")
  }

  @Test func parsesValidNotify() {
    let signal = AgentPresenceOSC.parseNotify(id: "claude", metadata: Self.notifyMeta(body: "hi"))
    #expect(signal?.agent == "claude")
    #expect(signal?.title == nil)
    #expect(signal?.body == "hi")
  }

  @Test func parsesNotifyWithTitleAndBody() {
    let signal = AgentPresenceOSC.parseNotify(
      id: "claude", metadata: Self.notifyMeta(title: "Done", body: "all good"))
    #expect(signal?.title == "Done")
    #expect(signal?.body == "all good")
  }

  @Test func decodesEscapedQuotesNewlinesAndUnicode() {
    let signal = AgentPresenceOSC.parseNotify(
      id: "claude", metadata: Self.notifyMeta(body: "line \"one\"\nDONE ✓"))
    #expect(signal?.body == "line \"one\"\nDONE ✓")
  }

  @Test func rejectsNotifyWithoutKind() {
    #expect(AgentPresenceOSC.parseNotify(id: "claude", metadata: "body=\(Self.field("x"))") == nil)
  }

  @Test func notifyWithoutBodyParsesAsTitleOnly() {
    let signal = AgentPresenceOSC.parseNotify(id: "claude", metadata: Self.notifyMeta(title: "Heads up"))
    #expect(signal?.title == "Heads up")
    #expect(signal?.body == nil)
  }

  @Test func rejectsNotifyWithEmptyId() {
    #expect(AgentPresenceOSC.parseNotify(id: "", metadata: Self.notifyMeta(body: "x")) == nil)
  }

  @Test func invalidBase64FieldDecodesToNil() {
    let signal = AgentPresenceOSC.parseNotify(id: "claude", metadata: "kind=notify;body=!!notb64")
    #expect(signal?.body == nil)
  }

  @Test func decodeToleratesTrailingPartialEscapeFromEmitCut() {
    let escaped = #"say \"#
    let signal = AgentPresenceOSC.parseNotify(
      id: "claude", metadata: "kind=notify;body=\(Data(escaped.utf8).base64EncodedString())")
    #expect(signal?.body == "say ")
  }

  @Test func decodeShedsCutSurrogatePairEscapeToPreview() {
    let escaped = #"done \uD83D\uDE0"#
    let signal = AgentPresenceOSC.parseNotify(
      id: "claude", metadata: "kind=notify;body=\(Data(escaped.utf8).base64EncodedString())")

    // The exact trailing text depends on Foundation's lone-surrogate handling, so assert only the surviving prefix.
    #expect(signal?.body?.hasPrefix("done") == true)
  }

  @Test func base64TruncatedBodyDecodesToNilTitleOnly() {
    let valid = Data("hello world body".utf8).base64EncodedString()
    let cut = String(valid.dropLast())
    let signal = AgentPresenceOSC.parseNotify(
      id: "claude", metadata: "kind=notify;title=\(Self.field("Done"));body=\(cut)")
    #expect(signal?.title == "Done")
    #expect(signal?.body == nil)
  }

  @Test func notifyMetadataRoundTripsThroughParseNotify() {
    let metadata = Self.notifyMeta(title: "T", body: "round trip")
    let signal = AgentPresenceOSC.parseNotify(id: "claude", metadata: metadata)
    #expect(signal?.title == "T")
    #expect(signal?.body == "round trip")
  }

  @Test func presenceParseRejectsNotifyMetadata() {
    #expect(AgentPresenceOSC.parse(id: "claude", metadata: Self.notifyMeta(body: "x")) == nil)
  }

  @Test func aContextSignalIDIsOneToSixtyFourPrintableASCIICharacters() {
    let longest = String(repeating: "a", count: 64)
    #expect(TerminalSignal.contextFields(payload: "start=\(longest);meta")?.id == longest)
    #expect(TerminalSignal.contextFields(payload: "end=\(longest)a;meta") == nil)
    #expect(TerminalSignal.contextFields(payload: "start=ab\u{7}c;meta") == nil)
    #expect(TerminalSignal.contextFields(payload: "start=caf\u{E9};meta") == nil)
  }

  @Test func emitNotifyShellCapturesStdinByDefault() {
    let shell = AgentPresenceOSC.emitNotifyShell()
    #expect(shell.hasPrefix("\(AgentPresenceOSC.readStdinSnippet); "))
    #expect(shell.contains("start=claude"))
  }

  @Test func emitNotifyShellSkipsStdinCaptureWhenCallerOwnsIt() {
    let shell = AgentPresenceOSC.emitNotifyShell(readsStdin: false)
    #expect(!shell.contains("$(cat)"))
    #expect(shell.contains("start=claude"))
  }
}
