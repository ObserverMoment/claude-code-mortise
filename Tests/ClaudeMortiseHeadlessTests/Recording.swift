import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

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

  func eventsWhenTheEngineSends(
    _ script: [AgentSessionCommand],
    answering answer: (AgentSessionEvent) -> AgentSessionCommand? = { _ in nil }
  ) throws -> [AgentSessionEvent] {
    var translator = HeadlessTranslator()
    var linesWaitingToBeSent = translator.openingLines()
    var script = script[...]
    var events: [AgentSessionEvent] = []

    for row in rows {
      switch row {
      case .receivedFromClaude(let line):
        guard let message = ClaudeWireMessage.parse(line: line) else { continue }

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

        #expect(WireJSON.parse(line: line) == recorded)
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
      case .started, .modelChanged, .effortChanged: false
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
