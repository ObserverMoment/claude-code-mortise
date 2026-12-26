import ClaudeMortise
import Foundation
import Synchronization
import Testing

@testable import ClaudeMortiseHeadless

final class MessageIDs: Sendable {
  private let unused: Mutex<ArraySlice<String>>

  init(_ ids: [String]) {
    unused = Mutex(ids[...])
  }

  @Sendable func next() -> String {
    unused.withLock { $0.popFirst() } ?? ""
  }
}

struct Recording {
  enum Row {
    case sentToClaude(WireJSON)
    case receivedFromClaude(String)
  }

  var rows: [Row]

  init(named name: String) throws {
    let file = try #require(Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Fixtures"))

    rows = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { line in
      let row = try #require(WireJSON.parse(line: String(line)))
      let message = try #require(row["msg"])

      return row["dir"]?.string == "in" ? .sentToClaude(message) : .receivedFromClaude(message.encodedLine)
    }
  }

  private var messageIDs: [String] {
    rows.compactMap { row in
      guard case .sentToClaude(let message) = row, message["type"]?.string == "user" else { return nil }

      return message["uuid"]?.string
    }
  }

  // The first recordings were made before the engine gave its messages ids.
  private static func line(_ line: String, asRecordedIn recorded: WireJSON) -> WireJSON? {
    guard let sent = WireJSON.parse(line: line), case .object(var members) = sent else { return nil }

    if recorded["type"]?.string == "user", recorded["uuid"] == nil {
      members["uuid"] = nil
    }

    return .object(members)
  }

  func eventsWhenTheEngineSends(
    _ script: [AgentSessionCommand],
    answering answer: (AgentSessionEvent) -> AgentSessionCommand? = { _ in nil }
  ) throws -> [AgentSessionEvent] {
    var translator = HeadlessTranslator(makeMessageID: MessageIDs(messageIDs).next)
    var linesWaitingToBeSent = translator.openingLines()
    var script = script[...]
    var events: [AgentSessionEvent] = []

    for row in rows {
      switch row {
      case .receivedFromClaude(let line):
        guard let message = ClaudeWireMessage.parse(line: line) else { continue }

        linesWaitingToBeSent += translator.linesAnswering(message)

        for event in translator.events(for: message) {
          events.append(event)
          linesWaitingToBeSent += answer(event).map { translator.lines(for: $0) } ?? []
        }
      case .sentToClaude(let recorded):
        if linesWaitingToBeSent.isEmpty, let next = script.popFirst() {
          linesWaitingToBeSent = translator.lines(for: next)
        }

        let line = try #require(linesWaitingToBeSent.first)
        linesWaitingToBeSent.removeFirst()

        #expect(Self.line(line, asRecordedIn: recorded) == recorded)
      }
    }

    #expect(linesWaitingToBeSent.isEmpty)
    #expect(script.isEmpty)

    return events
  }
}

extension [AgentSessionEvent] {
  var afterStartUp: [AgentSessionEvent] {
    filter { event in
      switch event {
      case .started, .modelChanged, .effortChanged, .remoteControlChanged(.off): false
      default: true
      }
    }
  }

  var withoutTextStillStreaming: [AgentSessionEvent] {
    filter { event in
      guard case .replyText(let reply) = event else { return true }

      return reply.isComplete
    }
  }
}
