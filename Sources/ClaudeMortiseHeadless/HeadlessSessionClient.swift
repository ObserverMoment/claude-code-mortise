import ClaudeMortise
import Dependencies
import Foundation

public nonisolated struct HeadlessSessionClient: Sendable {
  public var start: @Sendable (AgentSessionLaunch) -> AgentSession

  public init(start: @escaping @Sendable (AgentSessionLaunch) -> AgentSession) {
    self.start = start
  }
}

extension HeadlessSessionClient {
  public nonisolated static let live = HeadlessSessionClient { launch in
    .headless(launch, processes: .live, inheritedEnvironment: ProcessInfo.processInfo.environment)
  }

  public nonisolated static let noop = HeadlessSessionClient { _ in
    .ended(.exited(status: 0))
  }
}

nonisolated extension HeadlessSessionClient: DependencyKey {
  public nonisolated static let liveValue: HeadlessSessionClient = .live
  public nonisolated static let testValue: HeadlessSessionClient = .noop
}

extension DependencyValues {
  public nonisolated var headlessSessionClient: HeadlessSessionClient {
    get { self[HeadlessSessionClient.self] }
    set { self[HeadlessSessionClient.self] = newValue }
  }
}
