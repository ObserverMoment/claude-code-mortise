import Testing

@testable import ClaudeMortise

struct TerminalFontSizeTests {
  @Test func terminalTextIsOnePointSmallerThanTheAppsText() {
    #expect(TerminalFontSize.points(matchingAppText: 13) == 12)
    #expect(TerminalFontSize.points(matchingAppText: 20) == 19)
  }

  @Test func terminalTextNeverShrinksBelowOnePoint() {
    #expect(TerminalFontSize.points(matchingAppText: 1) == 1)
    #expect(TerminalFontSize.points(matchingAppText: -4) == 1)
  }
}
