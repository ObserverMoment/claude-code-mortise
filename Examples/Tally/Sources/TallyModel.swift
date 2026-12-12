import ClaudeMortise
import ClaudeMortiseTool
import Foundation
import Observation

@MainActor
@Observable
final class TallyModel {
  private(set) var count = TallyFile.read()
  let terminal: TerminalSession

  @ObservationIgnored private let server: AppSocketServer
  @ObservationIgnored private let logger = MortiseLogger("Tally")

  init() {
    let server = AppSocketServer(app: .host)
    self.server = server
    terminal = TerminalSession(socketPath: server.socketPath)

    writeClaudePlugin()
    server.onDeeplink = { [weak self] url, reply in self?.apply(url, reply: reply) }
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

    do {
      let newCount = change.applied(to: count)
      try TallyFile.write(newCount)
      count = newCount
      reply.succeed()
    } catch {
      reply.fail("Tally could not save the count: \(error.localizedDescription)")
    }
  }
}
