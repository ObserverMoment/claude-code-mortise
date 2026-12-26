import Foundation
import Testing

@testable import ClaudeMortise

@MainActor
struct ZmxSessionIDTests {
  @Test func makeProducesTheAppPrefixAndACompactLowercaseUUID() {
    let surface = UUID(uuidString: "DEADBEEF-DEAD-BEEF-DEAD-BEEFDEADBEEF")!
    #expect(ZmxSessionID.make(surfaceID: surface) == ZmxSessionID.prefix + "deadbeefdeadbeefdeadbeefdeadbeef")
  }

  @Test func ownsOnlyItsOwnFullLengthSessions() {
    #expect(ZmxSessionID.isOwned(ZmxSessionID.make(surfaceID: UUID())))
    #expect(!ZmxSessionID.isOwned(ZmxSessionID.prefix + "abc"))
    #expect(!ZmxSessionID.isOwned(ZmxSessionID.prefix + "deadbeef-dead-beef-dead-beefdeadbeef"))
    #expect(!ZmxSessionID.isOwned("dev"))
  }

  @Test func sessionNameLengthMatchesTheSocketBudget() {
    let name = ZmxSessionID.make(surfaceID: UUID())

    #expect(name.utf8.count == ZmxSocketBudget.sessionNameByteCount)
  }

  @Test func makeIsDeterministic() {
    let surface = UUID()
    let first = ZmxSessionID.make(surfaceID: surface)
    let second = ZmxSessionID.make(surfaceID: surface)
    #expect(first == second)
  }

  @Test func makeIsUniquePerSurface() {
    let first = ZmxSessionID.make(surfaceID: UUID())
    let second = ZmxSessionID.make(surfaceID: UUID())
    #expect(first != second)
  }
}

struct ZmxRunningSessionsTests {
  private static func client(
    listing: [ZmxSessionListParser.Entry]?, executable: URL? = URL(filePath: "/zmx")
  ) -> ZmxClient {
    ZmxClient(
      executableURL: { executable },
      isBundled: { true },
      killSession: { _ in },
      listSessionsWithClients: { listing })
  }

  @Test func sessionsZmxCouldReadAreRunningWithOrWithoutATerminalAttached() async {
    let client = Self.client(listing: [
      ZmxSessionListParser.Entry(name: "attached", clients: 1),
      ZmxSessionListParser.Entry(name: "detached", clients: 0),
      ZmxSessionListParser.Entry(name: "unreadable", clients: nil),
    ])

    #expect(await client.runningSessionIDs() == ["attached", "detached"])
  }

  @Test func aZmxThatDoesNotAnswerIsNotTakenForNoSessions() async {
    #expect(await Self.client(listing: nil).runningSessionIDs() == nil)
  }

  @Test func withoutZmxNoSessionOutlivesTheApp() async {
    #expect(await Self.client(listing: nil, executable: nil).runningSessionIDs() == [])
  }
}

@MainActor
struct ZmxAttachTests {
  @Test func buildCommandWithoutUserCommandUsesAttachOnly() {
    let cmd = ZmxAttach.buildCommand(
      executablePath: "/path/to/zmx",
      sessionID: "app-abc",
      userCommand: nil
    )
    #expect(cmd == "'/path/to/zmx' attach app-abc")
  }

  @Test func buildCommandIgnoresEmptyOrWhitespaceUserCommand() {
    let blank = ZmxAttach.buildCommand(
      executablePath: "/zmx",
      sessionID: "s",
      userCommand: "   \n"
    )
    #expect(blank == "'/zmx' attach s")
  }

  @Test func buildCommandWrapsUserCommandViaShellC() {
    let cmd = ZmxAttach.buildCommand(
      executablePath: "/zmx",
      sessionID: "s",
      userCommand: "echo hello && date"
    )
    #expect(cmd == "'/zmx' attach s /bin/sh -c 'echo hello && date'")
  }

  @Test func buildCommandQuotesPathsContainingSpaces() {
    let cmd = ZmxAttach.buildCommand(
      executablePath: "/Applications/Example.app/Contents/Resources/zmx/zmx",
      sessionID: "s",
      userCommand: nil
    )
    #expect(cmd.hasPrefix("'/Applications/Example.app/Contents/Resources/zmx/zmx'"))
  }

  @Test func shellQuoteEscapesSingleQuotesInUserCommand() {
    let cmd = ZmxAttach.buildCommand(
      executablePath: "/zmx",
      sessionID: "s",
      userCommand: "echo 'hi'"
    )
    #expect(cmd == "'/zmx' attach s /bin/sh -c 'echo '\\''hi'\\'''")
  }

  @Test func buildWrapperArgvIsAttachWithSession() {
    let argv = ZmxAttach.buildWrapperArgv(executablePath: "/path/to/zmx", sessionID: "app-abc")
    #expect(argv == ["/path/to/zmx", "attach", "app-abc"])
  }

  @Test func buildWrapperArgvKeepsSpacedPathAsOneElement() {
    let argv = ZmxAttach.buildWrapperArgv(
      executablePath: "/Applications/Example Dev.app/Contents/Resources/zmx/zmx",
      sessionID: "app-1"
    )
    #expect(argv.count == 3)
    #expect(argv[0] == "/Applications/Example Dev.app/Contents/Resources/zmx/zmx")
    #expect(argv[1] == "attach")
    #expect(argv[2] == "app-1")
  }
}

@MainActor
struct ZmxSocketBudgetTests {
  @Test func probeAcceptsDefaultMacOSSocketDir() {
    #expect(
      ZmxSocketBudget.probe() == nil,
      "`/tmp/zmx-501` plus an app-prefixed 32-character session name is well under the 102-byte budget")
  }

  @Test func socketDirHonorsZmxDirEnv() {
    #expect(ZmxSocketBudget.socketDir(env: ["ZMX_DIR": "/custom/path"]) == "/custom/path")
  }

  @Test func socketDirFallsBackThroughXdgAndTmp() {
    let xdg = ZmxSocketBudget.socketDir(env: ["XDG_RUNTIME_DIR": "/xdg"])
    #expect(xdg == "/xdg/zmx")
    let tmp = ZmxSocketBudget.socketDir(env: ["TMPDIR": "/tmp/foo/"])
    let uid = getuid()
    #expect(tmp == "/tmp/foo/zmx-\(uid)")
  }

  @Test func socketDirInsertsSeparatorWhenTmpdirLacksTrailingSlash() {
    let uid = getuid()
    #expect(
      ZmxSocketBudget.socketDir(env: ["TMPDIR": "/tmp"]) == "/tmp/zmx-\(uid)",
      "zmx's own resolver inserts the slash, and a different socket dir would leak sessions")
    #expect(ZmxSocketBudget.socketDir(env: ["TMPDIR": "/var/folders/abc"]) == "/var/folders/abc/zmx-\(uid)")
    #expect(
      ZmxSocketBudget.socketDir(env: ["TMPDIR": "/tmp//"]) == "/tmp/zmx-\(uid)",
      "multiple trailing slashes also collapse")
  }

  @Test func socketDirHandlesXdgWithoutTrailingSlash() {
    #expect(
      ZmxSocketBudget.socketDir(env: ["XDG_RUNTIME_DIR": "/run/user/501/"]) == "/run/user/501/zmx",
      "symmetric regression for the XDG branch")
    #expect(ZmxSocketBudget.socketDir(env: ["XDG_RUNTIME_DIR": "/run/user/501"]) == "/run/user/501/zmx")
  }

  @Test func probeFlagsBudgetExceededForOverLongCustomDir() {
    let longDir = String(repeating: "a", count: 80)
    let reason = ZmxSocketBudget.probe(env: ["ZMX_DIR": longDir])
    #expect(reason?.contains("exceeds budget") == true)
  }

  @Test func probeAcceptsShortCustomDir() {
    #expect(ZmxSocketBudget.probe(env: ["ZMX_DIR": "/tmp"]) == nil)
  }
}

@MainActor
struct ZmxResolveLaunchTests {
  @Test func interactiveSurfaceGetsWrapperAndNilCommand() {
    let resolved = ZmxAttach.resolveLaunch(executablePath: "/zmx", sessionID: "app-abc", command: nil)
    #expect(resolved.command == nil)
    #expect(resolved.commandWrapper == ["/zmx", "attach", "app-abc"])
  }

  @Test func explicitCommandIsStringWrappedWithNoWrapper() {
    let resolved = ZmxAttach.resolveLaunch(executablePath: "/zmx", sessionID: "s", command: "echo hi")
    #expect(resolved.command == "'/zmx' attach s /bin/sh -c 'echo hi'")
    #expect(resolved.commandWrapper.isEmpty)
  }

  @Test func blankCommandIsTreatedAsInteractive() {
    let resolved = ZmxAttach.resolveLaunch(executablePath: "/zmx", sessionID: "s", command: "   \n")
    #expect(resolved.command == nil)
    #expect(resolved.commandWrapper == ["/zmx", "attach", "s"])
  }

  @Test func nilExecutableFallsThroughToRawCommand() {
    let interactive = ZmxAttach.resolveLaunch(executablePath: nil, sessionID: "s", command: nil)
    #expect(interactive.command == nil)
    #expect(interactive.commandWrapper.isEmpty)

    let script = ZmxAttach.resolveLaunch(executablePath: nil, sessionID: "s", command: "echo hi")
    #expect(script.command == "echo hi")
    #expect(script.commandWrapper.isEmpty)
  }
}

@MainActor
struct ZmxSessionListParserTests {
  private let owned = ZmxSessionID.make(surfaceID: UUID())
  private let kept = ZmxSessionID.make(surfaceID: UUID())

  @Test func aListingThatFailedIsUnknownNotEmpty() {
    #expect(ZmxSessionListParser.parse(listing: nil) == nil)
    #expect(ZmxSessionListParser.parse(listing: "") == [])
  }

  @Test func parsesClientsZero() {
    let entries = ZmxSessionListParser.parse("name=\(owned)\tpid=123\tclients=0\tcreated=0\n")
    #expect(entries == [.init(name: "\(owned)", clients: 0)])
  }

  @Test func parsesClientsPositive() {
    let entries = ZmxSessionListParser.parse("name=\(owned)\tpid=123\tclients=2\tcreated=0\n")
    #expect(entries == [.init(name: "\(owned)", clients: 2)])
  }

  @Test func errOrStatusLineYieldsNilClients() {
    let entries = ZmxSessionListParser.parse(
      "name=\(owned)\terr=ConnectionRefused\tstatus=cleaning up\n"
    )
    #expect(entries == [.init(name: "\(owned)", clients: nil)])
  }

  @Test func stripsCurrentSessionArrowPrefix() {
    let entries = ZmxSessionListParser.parse("→ name=\(owned)\tpid=1\tclients=1\tcreated=0\n")
    #expect(entries == [.init(name: "\(owned)", clients: 1)])
  }

  @Test func stripsLeadingIndentOnNonCurrentSessions() {
    let entries = ZmxSessionListParser.parse("  name=\(owned)\tclients=0\tpid=1\tcreated=0\n")
    #expect(entries == [.init(name: "\(owned)", clients: 0)])
  }

  @Test func filtersOtherAppsSessions() {
    let entries = ZmxSessionListParser.parse(
      """
      name=dev\tpid=1\tclients=2\tcreated=0
      name=kelp-deadbeef-dead-beef-dead-beefdeadbeef\tpid=3\tclients=0\tcreated=0
      name=\(owned)\tpid=2\tclients=0\tcreated=0
      """
    )
    #expect(entries == [.init(name: "\(owned)", clients: 0)])
  }

  @Test func dropsBlankAndMalformedLines() {
    let entries = ZmxSessionListParser.parse(
      """

      garbage with no equals
      name=\(kept)\tpid=9\tclients=3\tcreated=0

      """
    )
    #expect(entries == [.init(name: "\(kept)", clients: 3)])
  }
}

@MainActor
struct ZmxClientNoopTests {
  @Test func noopExecutableURLReturnsNil() {
    #expect(ZmxClient.noop.executableURL() == nil)
  }
}

struct ZmxBoundedProcessTests {
  private static func run(_ script: String) async -> String? {
    await ZmxClient.runBoundedProcess(
      invocation: (executableURL: URL(filePath: "/bin/sh"), arguments: ["-c", script]),
      environment: nil,
      timeout: .seconds(30),
      commandLabel: "sh",
      captureStdout: true
    )
  }

  @Test func aChildThatPrintsMoreThanAPipeHoldsRunsToItsEnd() async {
    let moreThanAPipeHolds = 256 * 1024
    #expect(await Self.run("head -c \(moreThanAPipeHolds) /dev/zero | tr '\\0' a") != nil)
  }

  @Test func aChildThatFailsAnswersNothingEvenWhenItPrinted() async {
    #expect(await Self.run("echo printed; exit 3") == nil)
  }
}
