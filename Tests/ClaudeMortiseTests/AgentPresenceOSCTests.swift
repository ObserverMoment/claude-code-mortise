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
      AgentPresenceOSC.parseMailChunk(id: "claude", metadata: "kind=mail;id=7;seq=1;total=999999999;body=QUJD")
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

  @Test func presenceEventThreadsLocalPid() {
    let metadata = AgentPresenceOSC.metadata(event: .busy, pidSuffix: ";pid=4242")
    let result = AgentSignal.presenceEvent(
      id: "claude", metadata: metadata, surfaceID: UUID(), surfaceExists: true)
    #expect((try? result.get())?.pid == 4242)
  }

  @Test func actionMapsSessionEndToEndElseStart() {
    #expect(AgentPresenceOSC.action(for: .sessionEnd) == "end")

    for event in [HookEvent.sessionStart, .busy, .awaitingInput, .idle] {
      #expect(AgentPresenceOSC.action(for: event) == "start")
    }
  }

  @Test func presenceEventAttributesToReceivingSurface() {
    let surfaceID = UUID()
    let metadata = AgentPresenceOSC.metadata(event: .busy)
    let result = AgentSignal.presenceEvent(
      id: "claude", metadata: metadata, surfaceID: surfaceID, surfaceExists: true)
    let event = try? result.get()
    #expect(event?.surfaceID == surfaceID)
    #expect(event?.agent == "claude")
    #expect(event?.event == "busy")
    #expect(event?.pid == nil)
  }

  @Test func presenceEventDropsUnknownSurface() {
    let metadata = AgentPresenceOSC.metadata(event: .busy)
    let result = AgentSignal.presenceEvent(
      id: "claude", metadata: metadata, surfaceID: UUID(), surfaceExists: false)
    #expect(result == .failure(.unknownSurface))
  }

  @Test func presenceEventDropsMalformedMetadata() {
    let result = AgentSignal.presenceEvent(
      id: "claude", metadata: "event=nope", surfaceID: UUID(), surfaceExists: true)
    #expect(result == .failure(.parseFailed))
  }

  @Test func synthesizedHookEventDefaultsToPidlessAndKeepsSurface() {
    let surfaceID = UUID()
    let event = AgentHookEvent(agent: "claude", event: "busy", surfaceID: surfaceID)
    #expect(event.pid == nil)
    #expect(event.surfaceID == surfaceID)
    #expect(event.agent == "claude")
    #expect(event.event == "busy")
    #expect(event.version == 1)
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

  @Test func presenceEventCarriesSessionFieldsAsData() throws {
    let result = AgentSignal.presenceEvent(
      id: "claude", metadata: "event=session_start;model=claude-fable-5-1;effort=high",
      surfaceID: UUID(), surfaceExists: true)
    let event = try result.get()
    #expect(event.presenceData == PresenceEventData(model: "claude-fable-5-1", effort: "high"))
  }

  @Test func presenceEventWithoutSessionFieldsCarriesNoData() throws {
    let result = AgentSignal.presenceEvent(
      id: "claude", metadata: "event=busy", surfaceID: UUID(), surfaceExists: true)
    #expect(try result.get().data == nil)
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

  @Test func presenceEventCarriesTheSessionPathsAsData() throws {
    let folder = Data("/Users/r/.claude-work".utf8).base64EncodedString()
    let result = AgentSignal.presenceEvent(
      id: "claude", metadata: "event=session_start;configDirectory=\(folder)", surfaceID: UUID(),
      surfaceExists: true)

    let data = try result.get().presenceData
    #expect(data?.configDirectory == "/Users/r/.claude-work")
    #expect(data?.transcriptPath == nil)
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

  @Test func notificationExtractsBody() {
    let resolved = AgentSignal.notification(
      id: "claude", metadata: Self.notifyMeta(body: "all done"), surfaceExists: true)
    guard case .success(let value) = resolved else {
      Issue.record("expected success, got \(resolved)")
      return
    }

    #expect(value.body == "all done")
  }

  @Test func anOversizedNotificationIsCutToItsScalarLimits() {
    let oversized = String(repeating: "x", count: 5_000)
    let resolved = AgentSignal.notification(
      id: "claude", metadata: Self.notifyMeta(title: oversized, body: oversized), surfaceExists: true)
    guard case .success(let value) = resolved else {
      Issue.record("expected success, got \(resolved)")
      return
    }

    #expect(value.title.unicodeScalars.count == AgentSignal.notificationTitleScalarLimit)
    #expect(value.body.unicodeScalars.count == AgentSignal.notificationBodyScalarLimit)
  }

  @Test func aContextSignalIDIsOneToSixtyFourPrintableASCIICharacters() {
    let longest = String(repeating: "a", count: 64)
    #expect(TerminalSignal.contextFields(payload: "start=\(longest);meta")?.id == longest)
    #expect(TerminalSignal.contextFields(payload: "end=\(longest)a;meta") == nil)
    #expect(TerminalSignal.contextFields(payload: "start=ab\u{7}c;meta") == nil)
    #expect(TerminalSignal.contextFields(payload: "start=caf\u{E9};meta") == nil)
  }

  @Test func notificationDropsUnknownSurface() {
    let result = AgentSignal.notification(
      id: "claude", metadata: Self.notifyMeta(body: "x"), surfaceExists: false)
    if case .failure(.unknownSurface) = result {} else { Issue.record("expected unknownSurface, got \(result)") }
  }

  @Test func notificationDropsClosedSurfaceWithoutWarning() {
    let result = AgentSignal.notification(
      id: "claude", metadata: Self.notifyMeta(body: "x"), surfaceExists: false)
    guard case .failure(let drop) = result else {
      Issue.record("expected failure, got \(result)")
      return
    }

    if case .unknownSurface = drop {
    } else {
      Issue.record("expected unknownSurface, got \(drop)")
    }

    if case .parseFailed = drop { Issue.record("unknown surface must not log as a malformed warning") }
  }

  @Test func notificationFallsBackToAgentTitleWhenAbsent() {
    let resolved = AgentSignal.notification(
      id: "claude", metadata: Self.notifyMeta(body: "body only"), surfaceExists: true)
    guard case .success(let value) = resolved else {
      Issue.record("expected success, got \(resolved)")
      return
    }

    #expect(value.title == "claude")
  }

  @Test func notificationShowsTitleOnlyToastWhenBodyAbsent() {
    let resolved = AgentSignal.notification(
      id: "claude", metadata: Self.notifyMeta(), surfaceExists: true)
    guard case .success(let value) = resolved else {
      Issue.record("expected success, got \(resolved)")
      return
    }

    #expect(value.title == "claude")
    #expect(value.body.isEmpty)
  }

  @Test func notificationDropsPayloadThatSanitizesEmpty() {
    let result = AgentSignal.notification(
      id: " ", metadata: Self.notifyMeta(body: "\n"), surfaceExists: true)
    if case .failure(.empty) = result {} else { Issue.record("expected empty, got \(result)") }
  }

  @Test func sanitizeStripsControlCharsAndCollapsesNewlines() {
    let dirty = "a\u{1B}[31mred\u{07}\nline"
    #expect(AgentSignal.sanitizeNotificationText(dirty, max: 1000) == "a[31mred line")
  }

  @Test func sanitizeCapsToMaxScalars() {
    let long = String(repeating: "x", count: 500)
    #expect(AgentSignal.sanitizeNotificationText(long, max: 100).count == 100)
  }

  @Test func notificationStripsEmbeddedOSCSequenceFromBody() {
    let body = "before\u{1B}]3008;start=evil;event=busy\u{1B}\\after"
    let resolved = AgentSignal.notification(
      id: "claude", metadata: Self.notifyMeta(body: body), surfaceExists: true)
    guard case .success(let value) = resolved else {
      Issue.record("expected success, got \(resolved)")
      return
    }

    #expect(!value.body.unicodeScalars.contains { $0.value == 0x1B })
    #expect(value.body == #"before]3008;start=evil;event=busy\after"#)

    let dirty = "before\u{1B}]3008;start=evil;event=busy\u{1B}\\after"
    #expect(
      AgentSignal.sanitizeNotificationText(dirty, max: 1000)
        == #"before]3008;start=evil;event=busy\after"#)
  }

  @Test func largeNotifyPayloadNearMetadataCapRoundTripsEndToEnd() {
    let bodyText = String(repeating: "y", count: 1400)
    let metadata = Self.notifyMeta(title: "Big", body: bodyText)
    #expect(metadata.utf8.count < 2048)

    let signal = AgentPresenceOSC.parseNotify(id: "claude", metadata: metadata)
    #expect(signal?.body == bodyText)

    let resolved = AgentSignal.notification(
      id: "claude", metadata: metadata, surfaceExists: true)
    guard case .success(let value) = resolved else {
      Issue.record("expected success, got \(resolved)")
      return
    }

    #expect(value.title == "Big")
    #expect(value.body.count == 1000)
    #expect(value.body.allSatisfy { $0 == "y" })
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
