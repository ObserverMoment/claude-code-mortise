import ClaudeMortise
import ClaudeMortiseTool
import Foundation
import Observation

@MainActor
@Observable
final class TallyModel {
  private static let screenName = "Count"

  private(set) var count = TallyFile.read() {
    didSet { reportCount() }
  }
  let terminal: TerminalSession

  @ObservationIgnored private let server: AppSocketServer
  @ObservationIgnored private let userView = UserViewBindings()
  @ObservationIgnored private let logger = MortiseLogger("Tally")

  init() {
    let server = AppSocketServer(app: .host)
    self.server = server
    terminal = TerminalSession(workingDirectory: TallyFile.folder, socketPath: server.socketPath)

    makeAppFolder()
    writeClaudePlugin()
    userView.navigated(to: [Self.screenName])
    reportCount()
    server.userViewBindings = userView
    server.onDeeplink = { [weak self] url, reply in
      guard let self else { return reply.fail("Tally is closing.") }

      apply(url, reply: reply)
    }
  }

  func stop() {
    server.shutdown()
    terminal.stop()
  }

  private func reportCount() {
    userView.factChanged(label: "Count shown", value: String(count))
  }

  private func makeAppFolder() {
    do {
      try TallyFile.makeFolder()
    } catch {
      logger.error("Could not make Tally's folder: \(error)")
    }
  }

  private func writeClaudePlugin() {
    do {
      try MortisePlugin(app: .host, tool: TallyTool.self).write()
    } catch {
      logger.error("Could not write the Claude plugin: \(error)")
    }
  }

  private func apply(_ url: URL, reply: AppSocketReply) {
    guard let change = TallyChange(url: url) else { return reply.fail("Tally cannot open \(url.absoluteString).") }
    guard let newCount = change.applied(to: TallyFile.read()) else {
      return reply.fail("The count would be too large.")
    }

    do {
      try TallyFile.write(newCount)
      count = newCount
      reply.succeed()
    } catch {
      reply.fail("Tally could not save the count: \(error.localizedDescription)")
    }
  }
}
