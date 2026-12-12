import Testing

@testable import ClaudeMortise

struct TerminalSignalTests {
  private func signal(_ code: Int, _ payload: String) -> TerminalSignal? {
    TerminalSignal(ZmxOSCSequence(code: code, payload: Array(payload.utf8)))
  }

  @Test func titlesComeFromOSC0And2() {
    #expect(signal(0, "zsh") == .title("zsh"))
    #expect(signal(2, "✳ Claude Code") == .title("✳ Claude Code"))
    #expect(signal(1, "icon") == nil)
  }

  @Test func plainOSC9IsANotificationBody() {
    #expect(signal(9, "Build finished") == .notification(title: "", body: "Build finished"))
  }

  @Test func rxvtNotifyCarriesTitleAndBody() {
    #expect(
      signal(777, "notify;Claude Code;Needs your input; now")
        == .notification(title: "Claude Code", body: "Needs your input; now"))
    #expect(signal(777, "notify;Title only") == nil)
    #expect(signal(777, "preview;a;b") == nil)
  }

  @Test func conEmuProgressBecomesAProgressReport() {
    #expect(signal(9, "4;1;42") == .progress(.init(state: .set, value: 42)))
    #expect(signal(9, "4;3") == .progress(.init(state: .indeterminate)))
    #expect(signal(9, "4;0") == .progress(.init(state: .remove)))
  }

  @Test func otherConEmuCommandsAreDropped() {
    #expect(signal(9, "1;500") == nil)
    #expect(signal(9, "12") == nil)
  }

  @Test func contextSignalSplitsIDAndMetadata() {
    #expect(signal(3008, "start=claude;event=busy") == .context(id: "claude", metadata: "event=busy"))
    #expect(signal(3008, "bogus") == nil)
  }

  @Test func nonUTF8PayloadsAreDropped() {
    #expect(TerminalSignal(ZmxOSCSequence(code: 2, payload: [0xFF, 0xFE])) == nil)
  }
}

struct TerminalProgressReportTests {
  @Test func parsesEveryStateLikeGhostty() {
    #expect(TerminalProgressReport(osc9Payload: "4;0") == .init(state: .remove))
    #expect(TerminalProgressReport(osc9Payload: "4;1;50") == .init(state: .set, value: 50))
    #expect(TerminalProgressReport(osc9Payload: "4;1") == .init(state: .set, value: 0))
    #expect(TerminalProgressReport(osc9Payload: "4;2") == .init(state: .error))
    #expect(TerminalProgressReport(osc9Payload: "4;2;30") == .init(state: .error, value: 30))
    #expect(TerminalProgressReport(osc9Payload: "4;3;70") == .init(state: .indeterminate))
    #expect(TerminalProgressReport(osc9Payload: "4;4;10") == .init(state: .pause, value: 10))
  }

  @Test func clampsAndRejectsValuesLikeGhostty() {
    #expect(TerminalProgressReport(osc9Payload: "4;1;250") == .init(state: .set, value: 100))
    #expect(TerminalProgressReport(osc9Payload: "4;1;-5") == .init(state: .set, value: nil))
    #expect(TerminalProgressReport(osc9Payload: "4;1;abc") == .init(state: .set, value: nil))
  }

  @Test func rejectsOtherPayloads() {
    #expect(TerminalProgressReport(osc9Payload: "4;9") == nil)
    #expect(TerminalProgressReport(osc9Payload: "4;") == nil)
    #expect(TerminalProgressReport(osc9Payload: "3;title") == nil)
  }
}
