import Foundation
import Observation

@MainActor
public protocol TerminalSessionSurface: AnyObject {
  var onClose: (() -> Void)? { get set }

  func runCommandLine(_ commandLine: String)
  func close()
}

public struct TerminalSessionLaunch: Equatable {
  public var surfaceID: UUID
  public var workingDirectory: URL
  public var command: String?
  public var commandWrapper: [String]
  public var environment: [String: String]
}

@MainActor
@Observable
public final class TerminalSession {
  public struct Services {
    public var app: MortiseApp
    public var defaults: UserDefaults
    public var clock: any Clock<Duration>
    public var zmxExecutablePath: @MainActor () -> String?
    public var zmxSessionIsRunning: @MainActor (String) -> Bool
    public var endZmxSession: @MainActor (String) async -> Void
    public var toolSocketPath: @MainActor () -> String?
    public var makeSurface: @MainActor (TerminalSessionLaunch) -> any TerminalSessionSurface

    public init(
      app: MortiseApp = .host,
      defaults: UserDefaults = .standard,
      clock: any Clock<Duration> = ContinuousClock(),
      zmxExecutablePath: @escaping @MainActor () -> String? = { ZmxClient.live.executableURL()?.path(percentEncoded: false) },
      zmxSessionIsRunning: @escaping @MainActor (String) -> Bool = { session in
        FileManager.default.fileExists(atPath: "\(ZmxSocketBudget.socketDir())/\(session)")
      },
      endZmxSession: @escaping @MainActor (String) async -> Void = { await ZmxClient.live.killSession($0) },
      toolSocketPath: @escaping @MainActor () -> String? = { nil },
      makeSurface: @escaping @MainActor (TerminalSessionLaunch) -> any TerminalSessionSurface
    ) {
      self.app = app
      self.defaults = defaults
      self.clock = clock
      self.zmxExecutablePath = zmxExecutablePath
      self.zmxSessionIsRunning = zmxSessionIsRunning
      self.endZmxSession = endZmxSession
      self.toolSocketPath = toolSocketPath
      self.makeSurface = makeSurface
    }
  }

  public static let savedSurfaceIDKey = "terminalSurfaceID"
  public static let savedClaudeStatusKey = "terminalClaudeStatus"
  public static let variableThatStopsZmxDetaching = "ZMX_NO_DETACH_KEY"
  public static let commandLineThatStartsClaude = "claude"
  public static let nameOfAnUntitledTerminal = "Terminal"

  public private(set) var surface: (any TerminalSessionSurface)?
  public private(set) var title: String?
  public private(set) var claudeStatus: ClaudeStatus? {
    didSet { services.defaults.set(claudeStatus?.rawValue, forKey: Self.savedClaudeStatusKey) }
  }
  public private(set) var progress: TerminalProgressReport?
  public private(set) var hasEnded = false

  @ObservationIgnored private let services: Services
  @ObservationIgnored private let signalWatchers = ZmxSessionWatcherRegistry()
  @ObservationIgnored private let progressTracker: TerminalProgressTracker
  @ObservationIgnored private var surfaceID: UUID?

  public init(services: Services) {
    self.services = services
    progressTracker = TerminalProgressTracker(clock: services.clock)

    progressTracker.onChange = { [weak self] in
      self?.progress = self?.progressTracker.current
    }
    signalWatchers.onOSCSequence = { [weak self] surfaceID, sequence in
      self?.receive(sequence, from: surfaceID)
    }
  }

  public var canStartClaude: Bool { surface != nil && claudeStatus == nil }

  public var sessionsThatOutliveTheApp: [OpenSession] {
    guard let savedSurfaceID, services.zmxSessionIsRunning(ZmxSessionID.make(surfaceID: savedSurfaceID)) else {
      return []
    }

    let shownTitle = title.flatMap { $0.isEmpty ? nil : $0 }
    return [OpenSession(name: shownTitle ?? Self.nameOfAnUntitledTerminal, status: claudeStatus)]
  }

  public func open(in folder: URL?) {
    guard !hasEnded else { return }

    startSurface(in: folder)
  }

  public func restart(in folder: URL?) {
    guard hasEnded else { return }

    hasEnded = false
    startSurface(in: folder)
  }

  public func end() async {
    guard let savedSurfaceID else { return }

    sessionEnded()
    await services.endZmxSession(ZmxSessionID.make(surfaceID: savedSurfaceID))
  }

  public func startClaude() {
    guard canStartClaude else { return }

    surface?.runCommandLine(Self.commandLineThatStartsClaude)
  }

  public func receive(_ sequence: ZmxOSCSequence, from surfaceID: UUID) {
    guard surface != nil, surfaceID == self.surfaceID, let signal = TerminalSignal(sequence) else { return }

    switch signal {
    case .title(let title):
      self.title = title

    case .notification:
      break

    case .progress(let report):
      progressTracker.ingest(report)

    case .context(let id, let metadata):
      guard let event = HookEvent(claudeContextID: id, metadata: metadata) else { return }

      claudeStatus = ClaudeStatus.after(event, was: claudeStatus)
    }
  }

  public func stopWatchingSignals() {
    signalWatchers.stopAll()
    progressTracker.stop()
  }

  public func launch(surfaceID: UUID, in folder: URL?) -> TerminalSessionLaunch {
    let zmx = ZmxAttach.resolveLaunch(
      executablePath: services.zmxExecutablePath(), sessionID: ZmxSessionID.make(surfaceID: surfaceID), command: nil)

    var environment = services.app.tabEnvironment(socketPath: services.toolSocketPath())
    environment[Self.variableThatStopsZmxDetaching] = "1"

    return TerminalSessionLaunch(
      surfaceID: surfaceID,
      workingDirectory: folder ?? URL.homeDirectory,
      command: zmx.command,
      commandWrapper: zmx.commandWrapper,
      environment: environment)
  }

  private func startSurface(in folder: URL?) {
    guard surface == nil else { return }

    let surfaceID = savedSurfaceID ?? UUID()
    let surface = services.makeSurface(launch(surfaceID: surfaceID, in: folder))
    surface.onClose = { [weak self] in self?.sessionEnded() }

    self.surfaceID = surfaceID
    self.surface = surface
    claudeStatus = isAttachingToTheSavedZmxSession(of: surfaceID) ? savedClaudeStatus : nil
    services.defaults.set(surfaceID.uuidString, forKey: Self.savedSurfaceIDKey)

    signalWatchers.reconcile(surfaceIDs: [surfaceID])
    signalWatchers.restart(surfaceID: surfaceID)
  }

  private func sessionEnded() {
    surface?.close()
    surface = nil
    surfaceID = nil
    services.defaults.removeObject(forKey: Self.savedSurfaceIDKey)

    hasEnded = true
    title = nil
    claudeStatus = nil
    progressTracker.ingest(TerminalProgressReport(state: .remove))

    signalWatchers.reconcile(surfaceIDs: [])
  }

  private func isAttachingToTheSavedZmxSession(of surfaceID: UUID) -> Bool {
    savedSurfaceID == surfaceID && services.zmxSessionIsRunning(ZmxSessionID.make(surfaceID: surfaceID))
  }

  private var savedSurfaceID: UUID? {
    services.defaults.string(forKey: Self.savedSurfaceIDKey).flatMap(UUID.init(uuidString:))
  }

  private var savedClaudeStatus: ClaudeStatus? {
    services.defaults.string(forKey: Self.savedClaudeStatusKey).flatMap(ClaudeStatus.init(rawValue:))
  }
}
