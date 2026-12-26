import Testing

@testable import ClaudeMortise

struct QuitQuestionTests {
  static func question(about countOfSessions: Int, canKeepSessionsRunning: Bool = true) -> QuitQuestion {
    let sessions = (0..<countOfSessions).map { OpenSession(name: "Agent \($0 + 1)", status: .idle) }
    return QuitQuestion(appName: "Tally", openSessions: sessions, canKeepSessionsRunning: canKeepSessionsRunning)
  }

  @Test(arguments: [(0, "Quit Tally?"), (1, "Close 1 active session?"), (2, "Close 2 active sessions?")])
  func theTitleCountsTheOpenSessions(count: Int, title: String) {
    #expect(Self.question(about: count).title == title)
  }

  @Test func openSessionsCanBeClosedOrKept() {
    #expect(Self.question(about: 1).answers == [.closeSessionsAndQuit, .keepRunningAndQuit, .cancel])
  }

  @Test func anAppSetToCloseItsSessionsDoesNotOfferToKeepThem() {
    #expect(Self.question(about: 1, canKeepSessionsRunning: false).answers == [.closeSessionsAndQuit, .cancel])
  }

  @Test func withNothingOpenTheOnlyQuestionIsWhetherToQuit() {
    #expect(Self.question(about: 0).answers == [.quit, .cancel])
  }

  @Test(arguments: [true, false])
  func onlyChoosingToCloseThemClosesTheSessions(canKeepSessionsRunning: Bool) {
    let question = Self.question(about: 2, canKeepSessionsRunning: canKeepSessionsRunning)

    #expect(question.closesSessions(after: .closeSessionsAndQuit))
    #expect(!question.closesSessions(after: .keepRunningAndQuit))
    #expect(!question.closesSessions(after: .cancel))
  }

  @Test func anAppSetToCloseItsSessionsAlsoClosesOneThatOpenedWhileItAsked() {
    #expect(Self.question(about: 0, canKeepSessionsRunning: false).closesSessions(after: .quit))
    #expect(!Self.question(about: 0).closesSessions(after: .quit))
  }

  @Test(arguments: [(8, 8, 0), (9, 7, 2), (20, 7, 13)])
  func aLongListNamesTheFirstSessionsAndCountsTheRest(open: Int, named: Int, unnamed: Int) {
    let question = Self.question(about: open)

    #expect(question.namedSessions.count == named)
    #expect(question.countOfUnnamedSessions == unnamed)
  }

  @Test func quittingAsksOnlyWhileASessionIsOpen() {
    let idle = OpenSession(name: "Claude", status: .idle)

    #expect(QuitPlan.askingIfAnyIsOpen([]) == .quit(closingSessions: false))
    #expect(QuitPlan.askingIfAnyIsOpen([idle]) == .ask(QuitQuestion(openSessions: [idle])))
  }
}
