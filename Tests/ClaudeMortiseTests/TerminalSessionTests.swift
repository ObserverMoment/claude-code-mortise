import Clocks
import Foundation
import Testing

@testable import ClaudeMortise

@MainActor
struct TerminalSessionTests {
  final class FakeSurface: TerminalSessionSurface {
    let launch: TerminalSessionLaunch
    var onClose: (() -> Void)?
    var commandLinesRun: [String] = []
    var isClosed = false

    init(launch: TerminalSessionLaunch) {
      self.launch = launch
    }

    func runCommandLine(_ commandLine: String) {
      commandLinesRun.append(commandLine)
    }

    func close() {
      isClosed = true
    }
  }

  static let zmxPath = "/Applications/Tally Dev.app/Contents/Resources/zmx/zmx"
  static let app = MortiseApp(
    name: "Tally Dev", toolName: "tally",
    bundleURL: URL(filePath: "/Applications/Tally Dev.app", directoryHint: .isDirectory))

  let defaultsName = "terminal-session-tests-\(UUID().uuidString)"
  var defaults: UserDefaults { UserDefaults(suiteName: defaultsName)! }

  func session(
    zmxPath: String? = TerminalSessionTests.zmxPath, zmxSessionIsRunning: Bool = true,
    endZmxSession: @escaping @MainActor (String) -> Void = { _ in }
  ) -> TerminalSession {
    TerminalSession(
      services: TerminalSession.Services(
        app: Self.app,
        defaults: defaults,
        clock: TestClock(),
        zmxExecutablePath: { zmxPath },
        zmxSessionIsRunning: { _ in zmxSessionIsRunning },
        endZmxSession: { endZmxSession($0) },
        toolSocketPath: { "/tmp/tally-dev-501/pid-7" },
        makeSurface: { FakeSurface(launch: $0) }))
  }

  func surface(of session: TerminalSession) throws -> FakeSurface {
    try #require(session.surface as? FakeSurface)
  }

  static let codeOfAnAgentSignal = 3008

  static func signal(_ code: Int, _ payload: String) -> ZmxOSCSequence {
    ZmxOSCSequence(code: code, payload: Array(payload.utf8))
  }

  static func signal(for event: HookEvent) -> ZmxOSCSequence {
    signal(codeOfAnAgentSignal, "start=\(AgentPresenceOSC.agentID);event=\(event.rawValue)")
  }

  @Test func openingTheScreenAttachesOneTerminalToItsZmxSessionInTheOpenFolder() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let session = session()
    let folder = URL(filePath: "/Users/ana/code/shop", directoryHint: .isDirectory)

    session.open(in: folder)
    session.open(in: nil)

    let launch = try surface(of: session).launch
    #expect(launch.workingDirectory == folder)
    #expect(launch.command == nil)
    #expect(launch.commandWrapper == [Self.zmxPath, "attach", ZmxSessionID.make(surfaceID: launch.surfaceID)])
    #expect(launch.environment["TALLY_SOCKET_PATH"] == "/tmp/tally-dev-501/pid-7")
    #expect(launch.environment["ZMX_NO_DETACH_KEY"] == "1")
    #expect(launch.environment["CLAUDE_CODE_PLUGIN_DIRS"] == Self.app.pluginDirectory.path(percentEncoded: false))
    #expect(launch.environment["PATH"]?.hasPrefix("/Applications/Tally Dev.app/Contents/Resources/bin") == true)
  }

  @Test func withNoRepositoryOpenTheTerminalStartsInTheHomeFolder() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let session = session()

    session.open(in: nil)

    #expect(try surface(of: session).launch.workingDirectory == URL.homeDirectory)
  }

  @Test func whenZmxCannotRunAPlainShellStarts() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let session = session(zmxPath: nil)

    session.open(in: nil)

    let launch = try surface(of: session).launch
    #expect(launch.command == nil)
    #expect(launch.commandWrapper.isEmpty)
  }

  @Test func aRelaunchedAppAttachesToTheSameZmxSession() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let beforeQuitting = session()
    beforeQuitting.open(in: nil)
    beforeQuitting.stopWatchingSignals()

    let afterRelaunch = session()
    afterRelaunch.open(in: nil)

    #expect(try surface(of: afterRelaunch).launch.surfaceID == surface(of: beforeQuitting).launch.surfaceID)
  }

  @Test func aRelaunchedAppRemembersThatClaudeIsRunningSoStartClaudeStaysOff() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let beforeQuitting = session()
    beforeQuitting.open(in: nil)
    let surfaceID = try surface(of: beforeQuitting).launch.surfaceID
    beforeQuitting.receive(Self.signal(for: .sessionStart), from: surfaceID)
    beforeQuitting.stopWatchingSignals()

    let afterRelaunch = session()
    afterRelaunch.open(in: nil)

    #expect(afterRelaunch.claudeStatus == .idle)
    #expect(!afterRelaunch.canStartClaude)
  }

  @Test func theHeaderFollowsTheTitleAndWhatClaudeIsDoing() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let session = session()
    session.open(in: nil)
    let surfaceID = try surface(of: session).launch.surfaceID

    session.receive(Self.signal(2, "~/code/shop"), from: surfaceID)
    #expect(session.title == "~/code/shop")
    #expect(session.claudeStatus == nil)

    let statusAfterEachSignal: [(HookEvent, ClaudeStatus?)] = [
      (.sessionStart, .idle), (.promptSubmitted, .busy), (.busy, .busy), (.awaitingInput, .needsInput),
      (.status, .needsInput), (.compacting, .busy), (.background, .idle), (.error, .idle), (.idle, .idle),
      (.sessionEnd, nil), (.idle, nil), (.background, nil), (.status, nil),
    ]
    for (event, status) in statusAfterEachSignal {
      session.receive(Self.signal(for: event), from: surfaceID)

      #expect(session.claudeStatus == status, "after \(event)")
    }
  }

  @Test func signalsOfAnotherTerminalOrAnotherAgentAreIgnored() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let session = session()
    session.open(in: nil)
    let surfaceID = try surface(of: session).launch.surfaceID

    session.receive(Self.signal(for: .busy), from: UUID())
    session.receive(Self.signal(Self.codeOfAnAgentSignal, "start=codex;event=busy"), from: surfaceID)
    session.receive(Self.signal(Self.codeOfAnAgentSignal, "start=claude;event=dancing"), from: surfaceID)

    #expect(session.claudeStatus == nil)
  }

  @Test func aProgressReportShowsAtOnce() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let session = session()
    session.open(in: nil)
    let surfaceID = try surface(of: session).launch.surfaceID

    session.receive(Self.signal(9, "4;1;40"), from: surfaceID)
    #expect(session.progress == TerminalProgressReport(state: .set, value: 40))

    session.receive(Self.signal(9, "4;0"), from: surfaceID)
    #expect(session.progress == nil)
    session.stopWatchingSignals()
  }

  @Test func startClaudeTypesTheCommandUnlessClaudeAlreadyRuns() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let session = session()
    #expect(!session.canStartClaude)

    session.open(in: nil)
    let surface = try surface(of: session)
    session.startClaude()
    #expect(surface.commandLinesRun == [TerminalSession.commandLineThatStartsClaude])

    session.receive(Self.signal(for: .sessionStart), from: surface.launch.surfaceID)
    session.startClaude()
    #expect(!session.canStartClaude)
    #expect(surface.commandLinesRun.count == 1)
  }

  @Test func whenTheShellExitsTheSessionEndsAndOnlyRestartStartsANewOne() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let session = session()
    session.open(in: nil)
    let ended = try surface(of: session)
    session.receive(Self.signal(2, "zsh"), from: ended.launch.surfaceID)
    session.receive(Self.signal(for: .busy), from: ended.launch.surfaceID)

    ended.onClose?()

    #expect(ended.isClosed)
    #expect(session.hasEnded)
    #expect(session.surface == nil)
    #expect(session.title == nil)
    #expect(session.claudeStatus == nil)
    #expect(defaults.string(forKey: TerminalSession.savedSurfaceIDKey) == nil)

    session.receive(Self.signal(2, "late"), from: ended.launch.surfaceID)
    session.receive(Self.signal(for: .busy), from: ended.launch.surfaceID)
    #expect(session.title == nil)
    #expect(session.claudeStatus == nil)

    session.open(in: nil)
    #expect(session.surface == nil)

    session.restart(in: nil)
    #expect(!session.hasEnded)
    #expect(try surface(of: session).launch.surfaceID != ended.launch.surfaceID)

    session.receive(Self.signal(for: .busy), from: ended.launch.surfaceID)
    #expect(session.claudeStatus == nil)
  }

  @Test(arguments: [("not-a-uuid", "dancing"), ("", "busy")])
  func savedValuesThatAreNotOursAreReplacedByAFreshTerminal(savedSurfaceID: String, savedStatus: String) throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    defaults.set(savedSurfaceID, forKey: TerminalSession.savedSurfaceIDKey)
    defaults.set(savedStatus, forKey: TerminalSession.savedClaudeStatusKey)
    let session = session()

    session.open(in: nil)

    let surfaceID = try surface(of: session).launch.surfaceID
    #expect(defaults.string(forKey: TerminalSession.savedSurfaceIDKey) == surfaceID.uuidString)
    #expect(session.claudeStatus == nil)
    #expect(session.canStartClaude)
  }

  @Test func whenTheZmxSessionDidNotOutliveTheAppClaudesStateIsNotRemembered() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let beforeQuitting = session()
    beforeQuitting.open(in: nil)
    beforeQuitting.receive(Self.signal(for: .busy), from: try surface(of: beforeQuitting).launch.surfaceID)
    beforeQuitting.stopWatchingSignals()

    let afterRelaunch = session(zmxSessionIsRunning: false)
    afterRelaunch.open(in: nil)

    #expect(afterRelaunch.claudeStatus == nil)
    #expect(afterRelaunch.canStartClaude)
  }

  @Test func aTerminalNeverOpenedLeavesNothingRunning() {
    defer { defaults.removePersistentDomain(forName: defaultsName) }

    #expect(session().sessionsThatOutliveTheApp.isEmpty)
  }

  @Test func anOpenTerminalOutlivesTheAppUnderItsTitleAndClaudesStatus() throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let session = session()
    session.open(in: nil)
    #expect(session.sessionsThatOutliveTheApp == [OpenSession(name: "Terminal", status: nil)])

    let surfaceID = try surface(of: session).launch.surfaceID
    session.receive(Self.signal(2, "Fix the login page"), from: surfaceID)
    session.receive(Self.signal(for: .busy), from: surfaceID)
    #expect(session.sessionsThatOutliveTheApp == [OpenSession(name: "Fix the login page", status: .busy)])
  }

  @Test func aTerminalKeptFromAnEarlierLaunchStillCountsBeforeItIsShown() {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    session().open(in: nil)

    #expect(session().sessionsThatOutliveTheApp == [OpenSession(name: "Terminal", status: nil)])
    #expect(session(zmxSessionIsRunning: false).sessionsThatOutliveTheApp.isEmpty)
  }

  @Test func endingClosesTheTerminalAndItsZmxSessionSoTheNextLaunchStartsAfresh() async throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    var ended: [String] = []
    let session = session(endZmxSession: { ended.append($0) })
    session.open(in: nil)
    let surface = try surface(of: session)

    await session.end()

    #expect(ended == [ZmxSessionID.make(surfaceID: surface.launch.surfaceID)])
    #expect(surface.isClosed)
    #expect(session.hasEnded)
    #expect(session.sessionsThatOutliveTheApp.isEmpty)
    #expect(defaults.string(forKey: TerminalSession.savedSurfaceIDKey) == nil)
  }

  @Test func endingATerminalNotShownThisLaunchStillEndsItsZmxSession() async throws {
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    session().open(in: nil)
    let saved = try #require(defaults.string(forKey: TerminalSession.savedSurfaceIDKey))
    let savedID = try #require(UUID(uuidString: saved))
    var ended: [String] = []

    await session(endZmxSession: { ended.append($0) }).end()

    #expect(ended == [ZmxSessionID.make(surfaceID: savedID)])
  }
}
