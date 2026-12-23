import Foundation
import Testing

@testable import ClaudeMortiseHeadless

@Suite(.timeLimit(.minutes(1)))
struct KeptLineProcessTests {
  static let idle = #"{"type":"system","subtype":"session_state_changed","state":"idle"}"#
  static let running = #"{"type":"system","subtype":"session_state_changed","state":"running"}"#
  static let waitingForAnAnswer = #"{"type":"system","subtype":"session_state_changed","state":"requires_action"}"#
  static let aCommandRunsBesideAnAmbientTask =
    #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"m1","ambient":true},{"task_id":"b"}]}"#
  static let onlyAnAmbientTaskRuns =
    #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"m1","ambient":true}]}"#
  static let noTaskRuns = #"{"type":"system","subtype":"background_tasks_changed","tasks":[]}"#
  static let lineThatTellsOfNoStateOrTask = String(repeating: "a", count: 2_000)
  static let secondsBetweenChecksForTheApp = "0.1"
  static let timeThatOutlastsSeveralChecksForTheApp: Duration = .milliseconds(600)
  static let checksThatOutlastAnyStartUpHere = "50"
  static let secondsOfASlowShellStartUp = "0.3"
  static let timeThatOutlastsTheSlowShellStartUp: Duration = .milliseconds(600)

  static func newFolder() -> KeptSessionFolder {
    KeptSessionFolder(url: URL(filePath: NSTemporaryDirectory()).appending(path: "kept-\(UUID().uuidString)"))
  }

  static let sessionThatEchoesItsInbox = ["cat"]
  static let sessionThatLeavesItsInboxUnread = ["sleep", "60"]
  static let sessionThatTakesSeveralChecksToStart = ["/bin/sh", "-c", "sleep 0.6; exec cat"]

  static func sessionThatNotesItsStart(in notes: URL) -> [String] {
    ["/bin/sh", "-c", #"echo started >> "$1"; exec cat"#, "session", notes.path(percentEncoded: false)]
  }

  static func startOrJoin(
    in folder: KeptSessionFolder,
    session: [String] = sessionThatEchoesItsInbox,
    afterAShellStartUpOf secondsOfStartUp: String = "0",
    givenToStart checksGivenToStart: String = checksThatOutlastAnyStartUpHere
  ) throws -> LineProcess {
    let shellStartUp = ["/bin/sh", "-c", #"sleep "$1"; shift; exec "$@""#, "start-up", secondsOfStartUp]
    let launcher =
      Self.signalsUnblocked + shellStartUp
      + folder.launcherArguments(
        pauseBetweenChecks: secondsBetweenChecksForTheApp, checksGivenToStart: checksGivenToStart
      )

    return try LineProcessClient.live.start(
      LineProcessLaunch(
        executable: URL(filePath: launcher[0]),
        arguments: Array(launcher.dropFirst()) + session,
        environment: [:],
        workingDirectory: URL(filePath: NSTemporaryDirectory()),
        keptIn: folder
      )
    )
  }

  // `cat` waits inside its read, where macOS wakes it for each part of a write. Claude Code waits to be told of input.
  static func sizesOfReadsMadeWhenToldOfInput(in inbox: URL) -> AsyncStream<Int> {
    AsyncStream { continuation in
      let descriptor = open(inbox.path(percentEncoded: false), O_RDONLY | O_NONBLOCK)
      let source = DispatchSource.makeReadSource(fileDescriptor: descriptor)

      source.setEventHandler {
        let bytesReadAtOnce = 65_536
        var bytes = [UInt8](repeating: 0, count: bytesReadAtOnce)
        let count = read(descriptor, &bytes, bytesReadAtOnce)
        if count > 0 { continuation.yield(count) }
      }
      source.setCancelHandler { close(descriptor) }
      continuation.onTermination = { _ in source.cancel() }

      source.resume()
    }
  }

  static func exchange(
    _ line: String,
    with process: LineProcess,
    readingFrom outputs: inout AsyncStream<LineProcessOutput>.Iterator,
    for time: Duration
  ) async {
    let deadline = ContinuousClock.now + time

    while ContinuousClock.now < deadline {
      process.write(line)
      #expect(await outputs.next() == .line(line))
    }
  }

  static func untilTheBookmarkCovers(_ line: String, in folder: KeptSessionFolder) async {
    let bytesWithItsEnd = UInt64(line.utf8.count + 1)

    while folder.bookmarkedOffset < bytesWithItsEnd {
      await Task.yield()
    }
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

  static func leaveWithNoApp(_ folder: KeptSessionFolder) throws {
    try Data("\(processIDOfAnAppThatHasGone())\n".utf8).write(to: folder.appProcessIDFile)
  }

  @Test func linesGoInThroughTheInboxAndComeBackThroughTheLog() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    let lineLongerThanTheInboxHolds = (0..<40_000).map(String.init).joined(separator: " ")
    let anotherLongLine = String(lineLongerThanTheInboxHolds.reversed())
    process.write("one")
    process.write(lineLongerThanTheInboxHolds)
    process.write(anotherLongLine)

    #expect(process.joinedARunningSession == false)
    #expect(await outputs.next() == .line("one"))
    #expect(await outputs.next() == .line(lineLongerThanTheInboxHolds))
    #expect(await outputs.next() == .line(anotherLongLine))
    #expect(folder.holdsARunningSession)

    process.terminate()

    #expect(await outputs.next() == .exited(status: SIGTERM))
    #expect(folder.holdsARunningSession == false)
  }

  @Test func linesLongerThanTheInboxHoldsReachASessionThatWaitsToBeToldOfInput() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder, session: Self.sessionThatLeavesItsInboxUnread)
    defer { process.terminate() }
    var sizesOfReads = Self.sizesOfReadsMadeWhenToldOfInput(in: folder.inbox).makeAsyncIterator()

    process.write("one")
    #expect(await sizesOfReads.next() == "one\n".utf8.count)

    let longLine = String(repeating: "a", count: 200_000)
    let bytesWithItsEnd = longLine.utf8.count + 1
    process.write(longLine)
    process.write(longLine)

    var bytesRead = 0
    while bytesRead < 2 * bytesWithItsEnd, let size = await sizesOfReads.next() {
      bytesRead += size
    }
    #expect(bytesRead == 2 * bytesWithItsEnd)
  }

  @Test func anAppThatJoinsIsToldWhichLinesWereReadBefore() async throws {
    let folder = Self.newFolder()
    let firstApp = try Self.startOrJoin(in: folder)
    var readByTheFirstApp = firstApp.output.makeAsyncIterator()

    firstApp.write("one")
    #expect(await readByTheFirstApp.next() == .line("one"))
    await Self.untilTheBookmarkCovers("one", in: folder)

    let secondApp = try Self.startOrJoin(in: folder)
    var readByTheSecondApp = secondApp.output.makeAsyncIterator()
    #expect(secondApp.joinedARunningSession)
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

    try Self.leaveWithNoApp(folder)
    await Self.exchange(
      Self.running, with: process, readingFrom: &outputs, for: Self.timeThatOutlastsSeveralChecksForTheApp
    )

    process.write(Self.idle)
    #expect(await outputs.next() == .line(Self.idle))
    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test func withNoAppLeftAWorkingSessionStaysHoweverMuchItHasWrittenSinceItSaidSo() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    process.write(Self.running)
    #expect(await outputs.next() == .line(Self.running))

    try Self.leaveWithNoApp(folder)
    await Self.exchange(
      Self.lineThatTellsOfNoStateOrTask, with: process, readingFrom: &outputs,
      for: Self.timeThatOutlastsSeveralChecksForTheApp
    )

    process.write(Self.idle)
    #expect(await outputs.next() == .line(Self.idle))
    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test(arguments: [noTaskRuns, onlyAnAmbientTaskRuns])
  func withNoAppLeftAnIdleSessionStaysUntilItsBackgroundCommandEnds(tasksOnceItHasEnded: String) async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    process.write(Self.aCommandRunsBesideAnAmbientTask)
    process.write(Self.idle)
    #expect(await outputs.next() == .line(Self.aCommandRunsBesideAnAmbientTask))
    #expect(await outputs.next() == .line(Self.idle))

    try Self.leaveWithNoApp(folder)
    await Self.exchange(
      Self.lineThatTellsOfNoStateOrTask, with: process, readingFrom: &outputs,
      for: Self.timeThatOutlastsSeveralChecksForTheApp
    )

    process.write(tasksOnceItHasEnded)
    #expect(await outputs.next() == .line(tasksOnceItHasEnded))
    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test func anIdleSessionStaysWhileItsAppLives() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    await Self.exchange(
      Self.idle, with: process, readingFrom: &outputs, for: Self.timeThatOutlastsSeveralChecksForTheApp
    )

    process.terminate()
    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test func aWriteLeftUnfinishedMakesTheNextAppStartTheSessionAfresh() async throws {
    let folder = Self.newFolder()
    let firstApp = try Self.startOrJoin(in: folder, session: Self.sessionThatLeavesItsInboxUnread)

    firstApp.write(String(repeating: "a", count: 200_000))
    while !folder.mayHoldHalfALine {
      await Task.yield()
    }

    let secondApp = try Self.startOrJoin(in: folder)
    var readByTheSecondApp = secondApp.output.makeAsyncIterator()
    secondApp.write("two")

    #expect(secondApp.joinedARunningSession == false)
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

  @Test func aStrangerNowUsingTheProcessNumberOfAnAppThatHasGoneDoesNotHoldTheSession() throws {
    let folder = Self.newFolder()
    let stranger = getppid()
    try folder.claim(for: stranger)
    try Data("\(stranger)\nstarted at another time\n".utf8).write(to: folder.appProcessIDFile)

    try folder.claim(for: ProcessInfo.processInfo.processIdentifier)
  }

  @Test func withNoAppLeftASessionThatNeverRanATurnEndsItself() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    process.write("a line that tells of no state")
    #expect(await outputs.next() == .line("a line that tells of no state"))
    try Self.leaveWithNoApp(folder)

    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test func withNoAppLeftASessionStillStartingReadsTheMessageThatWaitsForIt() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder, session: Self.sessionThatTakesSeveralChecksToStart)
    var outputs = process.output.makeAsyncIterator()

    try Self.leaveWithNoApp(folder)
    process.write(Self.running)

    #expect(await outputs.next() == .line(Self.running))

    process.terminate()
    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test func withNoAppLeftASessionThatWritesNothingEndsItselfOnceItsTimeToStartIsUp() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder, givenToStart: "3")
    var outputs = process.output.makeAsyncIterator()

    try Self.leaveWithNoApp(folder)

    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test func aSessionWhoseFolderALaterStartTookEndsItself() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    process.write("one")
    #expect(await outputs.next() == .line("one"))

    try Data("a later launch\n".utf8).write(to: folder.newestLaunchFile, options: .atomic)

    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test func aSessionWaitingForAnAnswerStaysWithNoAppLeft() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    process.write(Self.waitingForAnAnswer)
    #expect(await outputs.next() == .line(Self.waitingForAnAnswer))

    try Self.leaveWithNoApp(folder)
    await Self.exchange(
      Self.waitingForAnAnswer, with: process, readingFrom: &outputs,
      for: Self.timeThatOutlastsSeveralChecksForTheApp
    )

    process.terminate()
    #expect(await outputs.next() == .exited(status: SIGTERM))
  }

  @Test func aSessionStoppedWhileItsShellStartsUpNeverStarts() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder, afterAShellStartUpOf: Self.secondsOfASlowShellStartUp)
    var outputs = process.output.makeAsyncIterator()

    process.terminate()

    #expect(await outputs.next() == .exited(status: KeptSessionFolder.statusOfASessionThatLeftNone))
    #expect(folder.holdsARunningSession == false)
    #expect(FileManager.default.fileExists(atPath: folder.sessionProcessIDFile.path(percentEncoded: false)) == false)
  }

  @Test func aSecondStartWhileTheFirstStartsUpLeavesOneSessionThatReadsOnlyItsOwnLines() async throws {
    let folder = Self.newFolder()
    let startsNoted = URL(filePath: NSTemporaryDirectory()).appending(path: "starts-\(UUID().uuidString)")
    let session = Self.sessionThatNotesItsStart(in: startsNoted)

    let firstStart = try Self.startOrJoin(
      in: folder, session: session, afterAShellStartUpOf: Self.secondsOfASlowShellStartUp
    )
    var readByTheFirstStart = firstStart.output.makeAsyncIterator()
    firstStart.write("for the first start")

    let secondStart = try Self.startOrJoin(in: folder, session: session)
    var readByTheSecondStart = secondStart.output.makeAsyncIterator()
    secondStart.write("one")

    #expect(await readByTheFirstStart.next() == .exited(status: KeptSessionFolder.statusOfASessionThatLeftNone))
    #expect(await readByTheSecondStart.next() == .line("one"))

    firstStart.terminate()
    await Self.exchange(
      "two", with: secondStart, readingFrom: &readByTheSecondStart, for: Self.timeThatOutlastsTheSlowShellStartUp
    )
    #expect(try String(contentsOf: startsNoted, encoding: .utf8) == "started\n")

    secondStart.terminate()
    #expect(await readByTheSecondStart.next() == .exited(status: SIGTERM))
  }

  @Test func aSessionWhoseFolderGoesIsReportedAsEnded() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    process.write("one")
    #expect(await outputs.next() == .line("one"))

    process.terminate()
    try FileManager.default.removeItem(at: folder.url)

    let ending = await outputs.next()
    let statusesOfASessionThatWasStopped = [SIGTERM, KeptSessionFolder.statusOfASessionThatLeftNone]
    #expect(statusesOfASessionThatWasStopped.map(LineProcessOutput.exited).contains { $0 == ending })
  }

  @Test func aFolderAFinishedSessionLeftStartsTheNextSessionWithNothingOfTheLast() async throws {
    let folder = Self.newFolder()
    let firstSession = try Self.startOrJoin(in: folder)
    var readFromTheFirst = firstSession.output.makeAsyncIterator()

    firstSession.write("one")
    #expect(await readFromTheFirst.next() == .line("one"))
    await Self.untilTheBookmarkCovers("one", in: folder)
    folder.noteAnsweredAsk("ask-1")
    firstSession.terminate()
    #expect(await readFromTheFirst.next() == .exited(status: SIGTERM))

    let secondSession = try Self.startOrJoin(in: folder)
    var readFromTheSecond = secondSession.output.makeAsyncIterator()
    secondSession.write("two")

    #expect(secondSession.joinedARunningSession == false)
    #expect(await readFromTheSecond.next() == .line("two"))
    #expect(folder.answeredAskIDs.isEmpty)

    secondSession.terminate()
    #expect(await readFromTheSecond.next() == .exited(status: SIGTERM))
  }

  @Test func aSessionThatEndsByItselfReportsItsOwnStatusAndItsLastLineWithNoEnd() async throws {
    let folder = Self.newFolder()
    let process = try Self.startOrJoin(in: folder, session: ["/bin/sh", "-c", "printf last; exit 3"])
    var outputs = process.output.makeAsyncIterator()

    #expect(await outputs.next() == .line("last"))
    #expect(await outputs.next() == .exited(status: 3))
  }

  static func folderHoldingARunningSessionThatWrote(_ log: String) throws -> (KeptSessionFolder, readingEnd: Int32) {
    let folder = newFolder()
    try folder.claim(for: ProcessInfo.processInfo.processIdentifier)
    try folder.emptyForANewSession(startedBy: "a launch")
    try Data(log.utf8).write(to: folder.log)

    return (folder, open(folder.inbox.path(percentEncoded: false), O_RDONLY | O_NONBLOCK))
  }

  @Test func anAppThatJoinsReadsAsNewWhatTheSessionWroteWhileNoAppRead() async throws {
    let (folder, readingAsASessionWould) = try Self.folderHoldingARunningSessionThatWrote("one\ntwo\n")
    defer { close(readingAsASessionWould) }
    folder.moveBookmark(to: UInt64("one\n".utf8.count))

    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    #expect(process.joinedARunningSession)
    #expect(await outputs.next() == .lineReadBefore("one"))
    #expect(await outputs.next() == .caughtUp)
    #expect(await outputs.next() == .line("two"))
  }

  @Test func anAppThatJoinsWithNoBookmarkToGoByReadsEveryLineAsNew() async throws {
    let (folder, readingAsASessionWould) = try Self.folderHoldingARunningSessionThatWrote("one\ntwo\n")
    defer { close(readingAsASessionWould) }
    try Data("not a number".utf8).write(to: folder.bookmarkFile)

    let process = try Self.startOrJoin(in: folder)
    var outputs = process.output.makeAsyncIterator()

    #expect(await outputs.next() == .caughtUp)
    #expect(await outputs.next() == .line("one"))
    #expect(await outputs.next() == .line("two"))
  }

  @Test func aSessionToldToStopIsNotOneToJoin() throws {
    let folder = Self.newFolder()
    try folder.claim(for: ProcessInfo.processInfo.processIdentifier)
    try folder.emptyForANewSession(startedBy: "a launch")
    let readingAsASessionWould = open(folder.inbox.path(percentEncoded: false), O_RDONLY | O_NONBLOCK)
    defer { close(readingAsASessionWould) }
    #expect(folder.holdsARunningSession)

    folder.stopTheSessionItHolds()

    #expect(folder.holdsARunningSession == false)
  }

  @Test func answeredAsksAreKeptWithTheSession() throws {
    let folder = Self.newFolder()
    try folder.claim(for: ProcessInfo.processInfo.processIdentifier)
    try folder.emptyForANewSession(startedBy: "a launch")

    folder.noteAnsweredAsk("ask-1")
    folder.noteAnsweredAsk("ask-2")

    #expect(folder.answeredAskIDs == ["ask-1", "ask-2"])
  }

  @Test func anEmptyFolderHoldsNoRunningSession() {
    #expect(Self.newFolder().holdsARunningSession == false)
  }
}
