import Foundation

nonisolated private let scannerLogger = MortiseLogger("ZmxOSCScanner")

public nonisolated struct ZmxOSCSequence: Equatable, Sendable {
  public let code: Int
  public let payload: [UInt8]

  public init(code: Int, payload: [UInt8]) {
    self.code = code
    self.payload = payload
  }

  public var payloadString: String? { String(bytes: payload, encoding: .utf8) }
}

nonisolated struct ZmxOSCScanner {
  static let maxSequenceLength = 8192

  private enum State {
    case ground
    case escape
    case osc
    case oscEscape
  }

  private var state: State = .ground
  private var buffer: [UInt8] = []
  private var overflowed = false

  mutating func scan(_ bytes: [UInt8]) -> [ZmxOSCSequence] {
    var out: [ZmxOSCSequence] = []
    for byte in bytes {
      switch state {
      case .ground:
        if byte == 0x1B { state = .escape }

      case .escape:
        if byte == 0x5D {
          openSequence()
        } else if byte != 0x1B {
          state = .ground
        }

      case .osc:
        if byte == 0x07 {
          finish(into: &out)
        } else if byte == 0x1B {
          state = .oscEscape
        } else {
          append(byte)
        }

      case .oscEscape:
        if byte == 0x5C {
          finish(into: &out)
        } else if byte == 0x5D {
          openSequence()
        } else {
          reset()
          if byte == 0x1B { state = .escape }
        }
      }
    }

    return out
  }

  private mutating func openSequence() {
    state = .osc
    buffer.removeAll(keepingCapacity: true)
    overflowed = false
  }

  private mutating func append(_ byte: UInt8) {
    guard buffer.count < Self.maxSequenceLength else {
      overflowed = true
      return
    }

    buffer.append(byte)
  }

  private mutating func finish(into out: inout [ZmxOSCSequence]) {
    defer { reset() }

    guard !overflowed else {
      let code = Self.parse(buffer)?.code
      scannerLogger.debug(
        "Discarding overflowed OSC (code \(code.map(String.init) ?? "?"), capped at \(buffer.count) bytes)")
      return
    }

    guard let sequence = Self.parse(buffer) else { return }

    out.append(sequence)
  }

  private mutating func reset() {
    state = .ground
    buffer.removeAll(keepingCapacity: true)
    overflowed = false
  }

  private static func parse(_ bytes: [UInt8]) -> ZmxOSCSequence? {
    guard !bytes.isEmpty else { return nil }

    if let separator = bytes.firstIndex(of: 0x3B) {
      guard let code = parseCode(bytes[..<separator]) else { return nil }

      return ZmxOSCSequence(code: code, payload: Array(bytes[bytes.index(after: separator)...]))
    }

    guard let code = parseCode(bytes[...]) else { return nil }

    return ZmxOSCSequence(code: code, payload: [])
  }

  private static func parseCode(_ bytes: ArraySlice<UInt8>) -> Int? {
    guard !bytes.isEmpty, bytes.count <= 6 else { return nil }

    var value = 0
    for byte in bytes {
      guard byte >= 0x30, byte <= 0x39 else { return nil }

      value = value * 10 + Int(byte - 0x30)
    }

    return value
  }
}
