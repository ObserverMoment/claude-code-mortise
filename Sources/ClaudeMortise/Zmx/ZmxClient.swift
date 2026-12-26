import ConcurrencyExtras
import Dependencies
import Foundation

nonisolated private let zmxLogger = MortiseLogger("Zmx")

public nonisolated struct ZmxClient: Sendable {
  public var executableURL: @Sendable () -> URL?
  public var isBundled: @Sendable () -> Bool
  public var killSession: @Sendable (_ sessionID: String) async -> Void
  public var listSessionsWithClients: @Sendable () async -> [ZmxSessionListParser.Entry]?

  public init(
    executableURL: @escaping @Sendable () -> URL?,
    isBundled: @escaping @Sendable () -> Bool,
    killSession: @escaping @Sendable (_ sessionID: String) async -> Void,
    listSessionsWithClients: @escaping @Sendable () async -> [ZmxSessionListParser.Entry]?
  ) {
    self.executableURL = executableURL
    self.isBundled = isBundled
    self.killSession = killSession
    self.listSessionsWithClients = listSessionsWithClients
  }
}

nonisolated private enum ProbeOutcome: Equatable, Sendable {
  case allow
  case bypass
}

extension ZmxClient {
  nonisolated static let subprocessTimeout: Duration = .seconds(5)

  public nonisolated static let live: ZmxClient = {
    let probed = LockIsolated<ProbeOutcome?>(nil)

    let cachedBundledURL = MortiseResources.zmx

    @Sendable func resolveExecutable() -> URL? {
      guard let url = cachedBundledURL else { return nil }

      let outcome = probed.withValue { current -> ProbeOutcome in
        if let existing = current { return existing }

        let computed: ProbeOutcome
        if let reason = ZmxSocketBudget.probe() {
          zmxLogger.warning("Bypassing zmx wrapping: \(reason)")
          computed = .bypass
        } else {
          computed = .allow
        }

        current = computed
        return computed
      }
      return outcome == .allow ? url : nil
    }

    @Sendable func bundledExecutable() -> URL? {
      cachedBundledURL
    }

    @Sendable func runZmx(_ arguments: [String], captureStdout: Bool = false) async -> String? {
      guard let executable = bundledExecutable() else {
        zmxLogger.debug("zmx unbundled: skipping `zmx \(arguments.joined(separator: " "))`")
        return nil
      }

      var env = ProcessInfo.processInfo.environment
      env["ZMX_DIR"] = ZmxSocketBudget.socketDir(env: env)

      return await runBoundedProcess(
        invocation: (executableURL: executable, arguments: arguments),
        environment: env,
        timeout: subprocessTimeout,
        commandLabel: "zmx " + arguments.joined(separator: " "),
        captureStdout: captureStdout
      )
    }

    return ZmxClient(
      executableURL: resolveExecutable,
      isBundled: { bundledExecutable() != nil },
      killSession: { sessionID in
        _ = await runZmx(["kill", sessionID])
      },
      listSessionsWithClients: {
        ZmxSessionListParser.parse(listing: await runZmx(["ls"], captureStdout: true))
      }
    )
  }()

  public nonisolated static func runBoundedProcess(
    invocation: (executableURL: URL, arguments: [String]),
    environment: [String: String]?,
    timeout: Duration,
    commandLabel: String,
    captureStdout: Bool
  ) async -> String? {
    let process = Process()
    process.executableURL = invocation.executableURL
    process.arguments = invocation.arguments

    if let environment {
      process.environment = environment
    }

    var stdoutCapture: PipeCapture?
    if captureStdout {
      let stdoutPipe = Pipe()
      process.standardOutput = stdoutPipe
      stdoutCapture = PipeCapture(stdoutPipe)
    } else {
      process.standardOutput = FileHandle.nullDevice
    }

    let stderrPipe = Pipe()
    process.standardError = stderrPipe
    let stderrCapture = PipeCapture(stderrPipe)

    let (exitStream, exitContinuation) = AsyncStream<Int32>.makeStream()
    let (reapStream, reapContinuation) = AsyncStream<Void>.makeStream()
    process.terminationHandler = { proc in
      exitContinuation.yield(proc.terminationStatus)
      exitContinuation.finish()
      reapContinuation.finish()
    }

    do {
      try process.run()
    } catch {
      zmxLogger.warning("\(commandLabel) failed: \(error)")
      return nil
    }

    let exitStatus = await withTaskGroup(of: Int32?.self) { group -> Int32? in
      group.addTask {
        for await status in exitStream { return status }
        return nil
      }

      group.addTask {
        try? await Task.sleep(for: timeout)
        return nil
      }

      defer { group.cancelAll() }
      return await group.next() ?? nil
    }

    guard let exitStatus else {
      if process.isRunning { process.terminate() }

      _ = await withTaskGroup(of: Void.self) { group in
        group.addTask {
          for await _ in reapStream {}
        }

        group.addTask {
          try? await Task.sleep(for: .seconds(1))
        }

        defer { group.cancelAll() }
        await group.next()
      }

      if Task.isCancelled {
        zmxLogger.info("\(commandLabel) cancelled; child terminated")
      } else if process.isRunning {
        zmxLogger.warning("\(commandLabel) timed out after \(timeout); child survived SIGTERM and was not reaped")
      } else {
        zmxLogger.warning("\(commandLabel) timed out after \(timeout)")
      }

      return nil
    }

    if exitStatus != 0 {
      let stderr = await stderrCapture.drainedText()
      zmxLogger.warning("\(commandLabel) exit=\(exitStatus) stderr=\(stderr)")
      return nil
    }

    return await stdoutCapture?.drainedText()
  }

  public nonisolated static let noop = ZmxClient(
    executableURL: { nil },
    isBundled: { false },
    killSession: { _ in },
    listSessionsWithClients: { [] }
  )
}

nonisolated extension ZmxClient {
  // A row zmx could not read has no client count, and its daemon may already be gone.
  public func runningSessionIDs() async -> Set<String>? {
    guard executableURL() != nil else { return [] }
    guard let listing = await listSessionsWithClients() else { return nil }

    return Set(listing.filter { $0.clients != nil }.map(\.name))
  }
}

nonisolated extension ZmxClient: DependencyKey {
  public nonisolated static let liveValue: ZmxClient = .live
  public nonisolated static let testValue: ZmxClient = .noop
}

extension DependencyValues {
  public nonisolated var zmxClient: ZmxClient {
    get { self[ZmxClient.self] }
    set { self[ZmxClient.self] = newValue }
  }
}

public nonisolated enum ZmxSessionListParser {
  public struct Entry: Equatable, Sendable {
    public var name: String
    public var clients: Int?

    public init(name: String, clients: Int?) {
      self.name = name
      self.clients = clients
    }
  }

  static func parse(listing stdout: String?) -> [Entry]? {
    stdout.map { parse($0) }
  }

  static func parse(_ stdout: String) -> [Entry] {
    stdout
      .split(whereSeparator: \.isNewline)
      .compactMap { line -> Entry? in
        var trimmed = Substring(line)
        if trimmed.hasPrefix("→ ") {
          trimmed = trimmed.dropFirst(2)
        }

        while trimmed.first?.isWhitespace == true {
          trimmed = trimmed.dropFirst()
        }

        let fields = trimmed.split(separator: "\t")
        var values: [Substring: Substring] = [:]
        for field in fields {
          guard let separator = field.firstIndex(of: "=") else { continue }

          let key = field[field.startIndex..<separator]
          let value = field[field.index(after: separator)...]
          values[key] = value
        }

        guard let name = values["name"], ZmxSessionID.isOwned(String(name)) else { return nil }

        let clients = values["clients"].flatMap { Int($0) }
        return Entry(name: String(name), clients: clients)
      }
  }
}

public nonisolated enum ZmxSessionID {
  static let surfaceIDLength = 32

  public static let prefix = MortiseApp.host.zmxSessionPrefix

  public static func make(surfaceID: UUID) -> String {
    prefix + surfaceID.uuidString.lowercased().replacing("-", with: "")
  }

  public static func isOwned(_ sessionName: String) -> Bool {
    guard sessionName.hasPrefix(prefix) else { return false }

    let id = sessionName.dropFirst(prefix.count)
    return id.count == surfaceIDLength && id.allSatisfy(\.isHexDigit)
  }
}

public nonisolated enum ZmxSocketBudget {
  static let sunPathLimit = 104
  static let safetyMargin = 2

  static let sessionNameByteCount = ZmxSessionID.prefix.utf8.count + ZmxSessionID.surfaceIDLength

  public static func socketDir(env: [String: String] = ProcessInfo.processInfo.environment) -> String {
    if let custom = env["ZMX_DIR"], !custom.isEmpty {
      return custom
    }

    let uid = getuid()

    if let xdg = env["XDG_RUNTIME_DIR"], !xdg.isEmpty {
      return "\(trimTrailingSlash(xdg))/zmx"
    }

    if let tmp = env["TMPDIR"], !tmp.isEmpty {
      return "\(trimTrailingSlash(tmp))/zmx-\(uid)"
    }

    return "/tmp/zmx-\(uid)"
  }

  private static func trimTrailingSlash(_ value: String) -> String {
    var trimmed = Substring(value)
    while trimmed.hasSuffix("/") {
      trimmed = trimmed.dropLast()
    }

    return String(trimmed)
  }

  static func probe(env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
    let dir = socketDir(env: env)
    let totalLen = dir.utf8.count + 1 + sessionNameByteCount
    let budget = sunPathLimit - safetyMargin
    if totalLen > budget {
      return "socket path \(totalLen)B exceeds budget \(budget)B (dir=\(dir))"
    }

    return nil
  }
}

public nonisolated enum ZmxAttach {
  public static func buildCommand(executablePath: String, sessionID: String, userCommand: String?) -> String {
    let quotedExe = shellQuote(executablePath)
    let attach = "\(quotedExe) attach \(sessionID)"
    guard let command = userCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty else {
      return attach
    }

    return "\(attach) /bin/sh -c \(shellQuote(command))"
  }

  static func buildWrapperArgv(executablePath: String, sessionID: String) -> [String] {
    [executablePath, "attach", sessionID]
  }

  public static func resolveLaunch(
    executablePath: String?,
    sessionID: String,
    command: String?
  ) -> (command: String?, commandWrapper: [String]) {
    let command = command.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    guard let executablePath else { return (command, []) }

    if command == nil {
      return (nil, buildWrapperArgv(executablePath: executablePath, sessionID: sessionID))
    }

    return (buildCommand(executablePath: executablePath, sessionID: sessionID, userCommand: command), [])
  }

  public static func shellQuote(_ value: String) -> String {
    ShellWord.alwaysQuoted(value)
  }
}

private struct PipeCapture: Sendable {
  private static let drainTimeout: Duration = .seconds(1)

  private let buffer = LockIsolated(Data())
  private let drained: AsyncStream<Void>

  init(_ pipe: Pipe) {
    let (drained, drainedContinuation) = AsyncStream<Void>.makeStream()
    self.drained = drained

    let buffer = buffer
    pipe.fileHandleForReading.readabilityHandler = { handle in
      let chunk = handle.availableData
      if chunk.isEmpty {
        handle.readabilityHandler = nil
        drainedContinuation.finish()
        return
      }

      buffer.withValue { $0.append(chunk) }
    }
  }

  // The exit status can arrive before the last chunk, so wait for end of file before reading.
  func drainedText() async -> String {
    let drained = drained
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        for await _ in drained {}
      }

      group.addTask {
        try? await Task.sleep(for: Self.drainTimeout)
      }

      defer { group.cancelAll() }
      await group.next()
    }

    return buffer.withValue { String(decoding: $0, as: UTF8.self) }
  }
}
