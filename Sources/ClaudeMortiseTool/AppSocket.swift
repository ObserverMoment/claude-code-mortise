import ClaudeMortise
import Foundation

public nonisolated struct AppSocket: Sendable {
  static let replyTimeout: Duration = .seconds(10)
  static let launchTimeout: Duration = .seconds(10)
  static let launchPollInterval: Duration = .milliseconds(100)

  let app: MortiseApp

  public init(app: MortiseApp) {
    self.app = app
  }

  public func send(deeplink: String) throws {
    let path = try socketPath()
    let request = try JSONSerialization.data(withJSONObject: [AppSocketContract.deeplinkKey: deeplink])
    let reply = try SocketConnection.exchange(request, with: path, readTimeout: Self.replyTimeout)

    guard let json = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
      let succeeded = json[AppSocketContract.succeededKey] as? Bool
    else { throw ToolFailure("\(app.name) sent a reply this command cannot read.") }

    guard succeeded else {
      throw ToolFailure(json[AppSocketContract.errorKey] as? String ?? "\(app.name) refused the command.")
    }
  }

  private func socketPath() throws -> String {
    if let path = try socketFromTheTabThatRunsThisCommand() { return path }

    let directory = SocketDirectory(path: app.socketDirectory)
    try directory.closeToOtherAccounts()
    let sockets = try directory.liveSockets()
    guard sockets.count <= 1 else {
      throw ToolFailure(
        "\(sockets.count) copies of \(app.name) are running. Run this inside one of its terminals.\n"
          + sockets.joined(separator: "\n"))
    }

    if let socket = sockets.first { return socket }

    try launchApp()
    return try waitForSocket()
  }

  private func socketFromTheTabThatRunsThisCommand() throws -> String? {
    guard let path = ProcessInfo.processInfo.environment[app.socketPathVariable] else { return nil }

    let folder = URL(filePath: path).deletingLastPathComponent().standardizedFileURL
    let appFolder = URL(filePath: app.socketDirectory, directoryHint: .isDirectory).standardizedFileURL
    guard folder.path(percentEncoded: false) == appFolder.path(percentEncoded: false) else { return nil }

    switch SocketDirectory.status(ofSocket: path) {
    case .missing:
      return nil

    case .trusted:
      return SocketDirectory.isAlive(path) ? path : nil

    case .refused:
      throw ToolFailure("Refusing \(app.socketPathVariable) \(path): not a socket you own in a private folder.")
    }
  }

  private func launchApp() throws {
    guard let bundleURL = app.bundleURL, bundleURL.pathExtension == "app" else {
      throw ToolFailure("\(app.name) is not running.")
    }

    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/open")
    process.arguments = [bundleURL.path(percentEncoded: false)]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw ToolFailure("\(app.name) could not be opened.") }
  }

  private func waitForSocket() throws -> String {
    FileHandle.standardError.write(Data("Waiting for \(app.name) to start…\n".utf8))

    let deadline = ContinuousClock.now + Self.launchTimeout
    while ContinuousClock.now < deadline {
      if let socket = try SocketDirectory(path: app.socketDirectory).liveSockets().first { return socket }

      Thread.sleep(forTimeInterval: Self.launchPollInterval / .seconds(1))
    }

    throw ToolFailure("\(app.name) did not start in time.")
  }
}
