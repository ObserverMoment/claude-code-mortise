import Foundation

public nonisolated struct TerminalLaunch: Equatable, Sendable {
  public var workingDirectory: URL
  public var command: String?
  public var commandWrapper: [String]
  public var environment: [String: String]

  public init(
    workingDirectory: URL, command: String?, commandWrapper: [String] = [], environment: [String: String]
  ) {
    self.workingDirectory = workingDirectory
    self.command = command
    self.commandWrapper = commandWrapper
    self.environment = environment
  }
}
