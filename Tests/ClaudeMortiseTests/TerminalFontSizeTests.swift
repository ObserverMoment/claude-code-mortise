import Testing

@testable import ClaudeMortise

struct TerminalFontSizeTests {
  @Test func terminalTextIsOnePointSmallerThanTheAppsText() {
    #expect(TerminalFontSize.points(matchingAppText: 13) == 12)
    #expect(TerminalFontSize.points(matchingAppText: 20) == 19)
  }
}
