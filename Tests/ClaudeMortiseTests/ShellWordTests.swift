import Foundation
import Testing

@testable import ClaudeMortise

struct ShellWordTests {
  @Test(arguments: [
    "plain", "", "two words", "it's", "$(touch /tmp/x)", "`id`", "a;b", "a\nb", "\"quoted\"", "*", "~", "é", "-n",
    "x'\u{301}; echo run; '\u{301}", "x'\u{200D}; echo run; #", "x'\u{FE0F}; echo run; #",
  ])
  func aShellReadsAQuotedWordBackUnchanged(word: String) throws {
    let shell = Process()
    let output = Pipe()
    shell.executableURL = URL(filePath: "/bin/sh")
    shell.arguments = ["-c", "/usr/bin/printf %s \(ShellWord.quoted(word))"]
    shell.standardOutput = output
    try shell.run()
    let printed = try output.fileHandleForReading.readToEnd() ?? Data()
    shell.waitUntilExit()

    #expect(String(bytes: printed, encoding: .utf8) == word)
  }

  @Test func aWordWithNothingToQuoteStaysReadable() {
    #expect(ShellWord.quoted("review-runs") == "review-runs")
  }
}
