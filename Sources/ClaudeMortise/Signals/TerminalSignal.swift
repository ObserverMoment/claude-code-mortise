public nonisolated enum TerminalSignal: Equatable, Sendable {
  case title(String)
  case notification(title: String, body: String)
  case progress(TerminalProgressReport)
  case context(id: String, metadata: String)

  enum Code {
    static let iconAndTitle = 0
    static let title = 2
    static let notificationOrProgress = 9
    static let notify = 777
    static let context = 3008
  }

  static let codes: Set<Int> = [Code.iconAndTitle, Code.title, Code.notificationOrProgress, Code.notify, Code.context]
  static let maxContextIDLength = 64
  static let printableASCII: ClosedRange<UInt32> = 0x20...0x7e
  static let conEmuSubcommands = 1...12

  public static func isSignal(_ sequence: ZmxOSCSequence) -> Bool {
    codes.contains(sequence.code)
  }

  public init?(_ sequence: ZmxOSCSequence) {
    guard Self.isSignal(sequence), let payload = sequence.payloadString else { return nil }

    switch sequence.code {
    case Code.iconAndTitle, Code.title:
      self = .title(payload)

    case Code.notificationOrProgress:
      guard Self.isConEmuPayload(payload) else {
        self = .notification(title: "", body: payload)
        return
      }

      guard let report = TerminalProgressReport(osc9Payload: payload) else { return nil }

      self = .progress(report)

    case Code.notify:
      let fields = payload.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false)
      guard fields.count == 3, fields[0] == "notify" else { return nil }

      self = .notification(title: String(fields[1]), body: String(fields[2]))

    case Code.context:
      guard let fields = Self.contextFields(payload: payload) else { return nil }

      self = .context(id: fields.id, metadata: fields.metadata)

    default:
      return nil
    }
  }

  static func contextFields(payload: String) -> (id: String, metadata: String)? {
    let rest: Substring
    if payload.hasPrefix("start=") {
      rest = payload.dropFirst("start=".count)
    } else if payload.hasPrefix("end=") {
      rest = payload.dropFirst("end=".count)
    } else {
      return nil
    }

    guard !rest.isEmpty else { return nil }

    let idEnd = rest.firstIndex(of: ";") ?? rest.endIndex
    let id = rest[..<idEnd]
    guard (1...maxContextIDLength).contains(id.count),
      id.unicodeScalars.allSatisfy({ printableASCII.contains($0.value) })
    else { return nil }

    let metadata = idEnd < rest.endIndex ? rest[rest.index(after: idEnd)...] : ""
    return (String(id), String(metadata))
  }

  static func isConEmuPayload(_ payload: String) -> Bool {
    guard let subcommand = Int(payload.prefix { $0 != ";" }) else { return false }

    return conEmuSubcommands.contains(subcommand)
  }
}
