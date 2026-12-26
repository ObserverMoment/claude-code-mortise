import AppKit
import ClaudeMortise
import SwiftUI

public final class QuitPrompt {
  private let plan: @MainActor () async -> QuitPlan
  private let closeSessions: @MainActor () async -> Void
  private var isDeciding = false

  public init(
    plan: @escaping @MainActor () async -> QuitPlan, closeSessions: @escaping @MainActor () async -> Void
  ) {
    self.plan = plan
    self.closeSessions = closeSessions
  }

  public func reply(to application: NSApplication) -> NSApplication.TerminateReply {
    let quitEvent = NSAppleEventManager.shared().currentAppleEvent
    guard !QuitEvent.forbidsAsking(quitEvent) else { return .terminateNow }
    guard !isDeciding else { return .terminateCancel }

    isDeciding = true
    Task {
      let quits = await decide(for: application)
      isDeciding = false
      application.reply(toApplicationShouldTerminate: quits)
    }

    return .terminateLater
  }

  private func decide(for application: NSApplication) async -> Bool {
    switch await plan() {
    case .quit(let closingSessions):
      if closingSessions { await closeSessions() }
      return true

    case .ask(let question):
      application.activate()

      switch await QuitAlert.answer(to: question) {
      case .closeSessionsAndQuit:
        await closeSessions()
        return true
      case .keepRunningAndQuit:
        return true
      case .quit:
        if !question.canKeepSessionsRunning { await closeSessions() }
        return true
      case .cancel:
        return false
      }
    }
  }
}

private enum QuitAlert {
  static func answer(to question: QuitQuestion) async -> QuitQuestion.Answer {
    await withCheckedContinuation { continuation in
      // Run from a main-actor task, the modal alert would hold up every other one until it is answered.
      RunLoop.main.perform(inModes: [.common]) {
        MainActor.assumeIsolated { continuation.resume(returning: runModal(asking: question)) }
      }
    }
  }

  private static func runModal(asking question: QuitQuestion) -> QuitQuestion.Answer {
    let alert = NSAlert()
    alert.messageText = question.title
    alert.informativeText = question.warning ?? ""

    if !question.openSessions.isEmpty {
      let list = NSHostingView(rootView: OpenSessionList(question: question))
      list.frame.size = list.fittingSize
      alert.accessoryView = list
    }

    for answer in question.answers {
      alert.addButton(withTitle: answer.label)
    }

    let response = alert.runModal()
    let position = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    return question.answers.indices.contains(position) ? question.answers[position] : .cancel
  }
}

private struct OpenSessionList: View {
  private static let widthOfAnAlertsText: CGFloat = 228
  private static let columnGap: CGFloat = 12
  private static let rowGap: CGFloat = 2

  let question: QuitQuestion

  var body: some View {
    VStack(alignment: .leading, spacing: Self.rowGap) {
      ForEach(Array(question.namedSessions.enumerated()), id: \.offset) { _, session in
        HStack(spacing: Self.columnGap) {
          Text(verbatim: session.name)
            .lineLimit(1)
            .truncationMode(.tail)

          Spacer(minLength: 0)

          if let status = session.status {
            Text(verbatim: status.label)
              .fixedSize()
          }
        }
        .accessibilityElement(children: .combine)
      }

      if question.countOfUnnamedSessions > 0 {
        Text(verbatim: "\(question.countOfUnnamedSessions) more")
      }
    }
    .font(.body)
    .frame(width: Self.widthOfAnAlertsText)
  }
}

extension ClaudeStatus {
  fileprivate var label: String {
    switch self {
    case .busy: "Working"
    case .needsInput: "Needs input"
    case .idle: "Idle"
    }
  }
}
