import Foundation
import Testing

@testable import ClaudeMortiseHeadless

@Suite(.timeLimit(.minutes(1)))
struct KeptLineProcessTests {
  static let idle = #"{"type":"system","subtype":"session_state_changed","state":"idle"}"#
  static let running = #"{"type":"system","subtype":"session_state_changed","state":"running"}"#

  static func newFolder() -> KeptSessionFolder {
    KeptSessionFolder(url: URL(filePath: NSTemporaryDirectory()).appending(path: "kept-\(UUID().uuidString)"))
  }

  // `cat` stands in for Claude Code: every line written to its inbox comes back in its log.
  static func startOrJoin(in folder: KeptSessionFolder) throws -> LineProcess {
    let launcher = Self.signalsUnblocked + folder.launcherArguments(pauseBetweenChecks: "0.1")

    return try LineProcessClient.live.start(
      LineProcessLaunch(
        executable: URL(filePath: launcher[0]),
        arguments: Array(launcher.dropFirst()) + ["cat"],
        environment: [:],
        workingDirectory: URL(filePath: NSTemporaryDirectory()),
        keptIn: folder
      )
    )
  }

  #if os(Linux)
    // Foundation on Linux starts a process with the test runner's signals blocked, so SIGTERM would never arrive.
    static let signalsUnblocked = [
      "/usr/bin/python3", "-c",
      "import os, signal, sys; signal.pthread_sigmask(signal.SIG_SETMASK, []); os.execv(sys.argv[1], sys.argv[1:])",
    ]
  #else
    static let signalsUnblocked: [String] = []
  #endif

  static func processIDOfAnAppThatHasGone() throws -> pid_t {
    let app = Process()
    app.executableURL = URL(filePath: "/bin/sh")
    app.arguments = ["-c", "exit 0"]

    try app.run()
    app.waitUntilExit()

    return app.processIdentifier
  }

  @Test func linesGoInThroughTheInboxAndComeBackThroughTheLog() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    process.write("one")
    process.write(String(repeating: "a", count: 200_000))

    #expect(process.joinedARunningProcess == false)
    #expect(await outputs.next() == .line("one"))
    #expect(await outputs.next() == .line(String(repeating: "a", count: 200_000)))
    #expect(folder.holdsARunningSession)

    process.terminate()

    #expect(await outputs.next() == .exited(status: SIGTERM))
    #expect(folder.holdsARunningSession == false)
  }

  @Test func anAppThatJoinsIsToldWhichLinesWereReadBefore() async throws {
    let folder = Self.newFolder()
    let firstApp = try Self.startOrJoin(in: folder)
    var readByTheFirstApp = firstApp.output.makeAsyncIterator()

    firstApp.write("one")
    #expect(await readByTheFirstApp.next() == .line("one"))
    while folder.bookmarkedOffset < 4 { await Task.yield() }

    let secondApp = try Self.startOrJoin(in: folder)
    var readByTheSecondApp = secondApp.output.makeAsyncIterator()
    #expect(secondApp.joinedARunningProcess)
    #expect(await readByTheSecondApp.next() == .lineReadBefore("one"))
    #expect(await readByTheSecondApp.next() == .caughtUp)

    secondApp.write("two")
    #expect(await readByTheSecondApp.next() == .line("two"))

    secondApp.terminate()
    #expect(await readByTheSecondApp.next() == .exited(status: SIGTERM))
  }

  @Test func withNoAppLeftASessionEndsItselfOnlyOnceItIsIdle() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    process.write(Self.running)
    #expect(await outputs.next() == .line(Self.running))

    try Data("\(Self.processIDOfAnAppThatHasGone())".utf8).write(to: folder.appProcessID)
    process.write("still working")
    #expect(await outputs.next() == .line("still working"))

    process.write(Self.idle)
    #expect(await outputs.next() == .line(Self.idle))
    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test func anIdleSessionStaysWhileItsAppLives() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    process.write(Self.idle)
    #expect(await outputs.next() == .line(Self.idle))

    for step in 1...20 {
      process.write("step \(step)")
      #expect(await outputs.next() == .line("step \(step)"))
      process.write(Self.idle)
      #expect(await outputs.next() == .line(Self.idle))
    }

    process.terminate()
    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test func aWriteLeftUnfinishedMakesTheNextAppStartTheSessionAfresh() async throws {
    let folder = Self.newFolder()
    let firstApp = try Self.startOrJoin(in: folder)
    var readByTheFirstApp = firstApp.output.makeAsyncIterator()

    firstApp.write("one")
    #expect(await readByTheFirstApp.next() == .line("one"))
    try Data().write(to: folder.unfinishedWrite)

    let secondApp = try Self.startOrJoin(in: folder)
    var readByTheSecondApp = secondApp.output.makeAsyncIterator()
    secondApp.write("two")

    #expect(secondApp.joinedARunningProcess == false)
    #expect(await readByTheSecondApp.next() == .line("two"))

    secondApp.terminate()
    #expect(await readByTheSecondApp.next() == .exited(status: SIGTERM))
  }

  @Test func aSessionHeldByAnotherLiveAppIsRefused() throws {
    let folder = Self.newFolder()
    let otherApp = getppid()
    try folder.claim(for: otherApp)

    #expect(throws: KeptSessionFolder.Refusal.anotherAppHoldsTheSession(processID: otherApp)) {
      try Self.startOrJoin(in: folder)
    }
  }

  @Test func aSessionLeftByAnAppThatHasGoneCanBeClaimed() throws {
    let folder = Self.newFolder()
    try folder.claim(for: Self.processIDOfAnAppThatHasGone())

    try folder.claim(for: ProcessInfo.processInfo.processIdentifier)
  }

  @Test func answeredAsksAreKeptWithTheSession() throws {
    let folder = Self.newFolder()
    try folder.claim(for: ProcessInfo.processInfo.processIdentifier)
    try folder.emptyForANewSession()

    folder.noteAnsweredAsk("ask-1")
    folder.noteAnsweredAsk("ask-2")

    #expect(folder.answeredAskIDs == ["ask-1", "ask-2"])
  }

  @Test func anEmptyFolderHoldsNoRunningSession() {
    #expect(Self.newFolder().holdsARunningSession == false)
  }
}
