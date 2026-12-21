import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct HeadlessTranslatorTests {
  static let permissionAsk = ClaudeWireMessage.ask(
    ClaudeWireMessage.Ask(
      requestID: "ask-1", toolName: "Bash", toolCallID: "toolu_1", input: ["command": "ls"], suggestions: []
    )
  )

  @Test func startUpNamesTheSignedInAccount() {
    var translator = HeadlessTranslator()
    let reply: WireJSON = [
      "commands": [],
      "models": [],
      "current_permission_mode": "plan",
      "account": ["email": "dev@example.com", "organization": "Example", "subscriptionType": "team"],
    ]

    #expect(
      translator.events(for: .reply(reply)) == [
        .started(
          AgentSessionStart(
            permissionMode: "plan",
            account: AgentAccount(email: "dev@example.com", organization: "Example", plan: "team"),
            models: [],
            commands: []
          )
        )
      ]
    )
  }

  @Test func requestsAreNumberedInTheOrderTheyAreSent() throws {
    var translator = HeadlessTranslator()

    let sent = (translator.openingLines() + translator.lines(for: .stop)).compactMap(WireJSON.parse)

    #expect(sent.map { $0["request_id"]?.string } == ["mortise-1", "mortise-2", "mortise-3"])
    #expect(sent.map { $0["request"]?["subtype"]?.string } == ["initialize", "get_settings", "interrupt"])
  }

  @Test func anAskIsAnsweredOnce() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: Self.permissionAsk)

    let firstAnswer = translator.lines(for: .answerPermission(requestID: "ask-1", .allowOnce))
    let secondAnswer = translator.lines(for: .answerPermission(requestID: "ask-1", .allowOnce))

    #expect(firstAnswer.count == 1)
    #expect(secondAnswer.isEmpty)
  }

  @Test func anAnswerToAWithdrawnOrUnknownAskSendsNothing() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: Self.permissionAsk)
    _ = translator.events(for: .askWithdrawn(requestID: "ask-1"))

    #expect(translator.lines(for: .answerPermission(requestID: "ask-1", .allowOnce)).isEmpty)
    #expect(translator.lines(for: .answerPlan(requestID: "never-asked", .approved)).isEmpty)
  }

  @Test func aSettingsReadThatRacesAModelChangeDoesNotBringTheOldModelBack() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .reply(["applied": ["model": "claude-opus-5-5", "effort": "medium"]]))

    let changed = translator.events(for: .reply(["model": "claude-haiku-5-5"]))
    let staleRead = translator.events(for: .reply(["applied": ["model": "claude-opus-5-5", "effort": "low"]]))

    #expect(changed == [.modelChanged("claude-haiku-5-5")])
    #expect(staleRead == [.effortChanged("low")])
  }

  @Test func aTurnOnAnotherModelReportsTheChange() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .turnOpened(model: "claude-opus-5-5"))

    #expect(translator.events(for: .turnOpened(model: "claude-opus-5-5")).isEmpty)
    #expect(translator.events(for: .turnOpened(model: "claude-opus-5")) == [.modelChanged("claude-opus-5")])
  }

  @Test func eachUsageLimitIsPassedOn() {
    var translator = HeadlessTranslator()
    let limits = [
      AgentUsageLimit(window: "five_hour", percentUsed: 23.4), AgentUsageLimit(window: "seven_day", percentUsed: 41),
    ]

    #expect(translator.events(for: .usageLimits(limits)) == limits.map(AgentSessionEvent.usageChanged))
  }

  @Test func textThatNeverStreamedStillGetsItsOwnID() {
    var translator = HeadlessTranslator()
    let unstreamed = ClaudeWireMessage.assistant(
      ClaudeWireMessage.Assistant(
        messageID: "msg_1", blocks: [.text("One"), .text("Two")], subagentID: nil, isAPIError: false
      )
    )

    #expect(
      translator.events(for: unstreamed) == [
        .replyText(AgentReplyText(id: "msg_1/unstreamed-1", text: "One", isComplete: true)),
        .replyText(AgentReplyText(id: "msg_1/unstreamed-2", text: "Two", isComplete: true)),
      ]
    )
  }

  @Test func endingTheSessionSendsNoLine() {
    var translator = HeadlessTranslator()

    #expect(translator.lines(for: .end).isEmpty)
  }
}
