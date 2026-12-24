import Foundation

nonisolated enum WireJSON: Equatable, Sendable {
  case null
  case bool(Bool)
  case integer(Int64)
  case number(Double)
  case string(String)
  case array([WireJSON])
  case object([String: WireJSON])
}

nonisolated extension WireJSON {
  static func parse(line: String) -> WireJSON? {
    try? JSONDecoder().decode(WireJSON.self, from: Data(line.utf8))
  }

  var encodedLine: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

    guard let encoded = try? encoder.encode(self) else { return "" }

    return String(bytes: encoded, encoding: .utf8) ?? ""
  }

  subscript(key: String) -> WireJSON? {
    guard case .object(let members) = self else { return nil }

    return members[key]
  }

  var string: String? {
    guard case .string(let value) = self else { return nil }

    return value
  }

  var number: Double? {
    switch self {
    case .integer(let value): Double(value)
    case .number(let value): value
    default: nil
    }
  }

  var bool: Bool? {
    guard case .bool(let value) = self else { return nil }

    return value
  }

  var array: [WireJSON]? {
    guard case .array(let elements) = self else { return nil }

    return elements
  }

  var members: [String: WireJSON]? {
    guard case .object(let members) = self else { return nil }

    return members
  }

  func setting(_ value: WireJSON?, forKey key: String) -> WireJSON {
    var members = self.members ?? [:]
    members[key] = value

    return .object(members)
  }
}

nonisolated extension WireJSON: Codable {
  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()

    if container.decodeNil() {
      self = .null
    } else if let bool = try? container.decode(Bool.self) {
      self = .bool(bool)
    } else if let integer = try? container.decode(Int64.self) {
      self = .integer(integer)
    } else if let number = try? container.decode(Double.self) {
      self = .number(number)
    } else if let string = try? container.decode(String.self) {
      self = .string(string)
    } else if let elements = try? container.decode([WireJSON].self) {
      self = .array(elements)
    } else {
      self = .object(try container.decode([String: WireJSON].self))
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()

    switch self {
    case .null: try container.encodeNil()
    case .bool(let bool): try container.encode(bool)
    case .integer(let integer): try container.encode(integer)
    case .number(let number): try container.encode(number)
    case .string(let string): try container.encode(string)
    case .array(let elements): try container.encode(elements)
    case .object(let members): try container.encode(members)
    }
  }
}

nonisolated extension WireJSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral,
  ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
  init(stringLiteral value: String) {
    self = .string(value)
  }

  init(booleanLiteral value: Bool) {
    self = .bool(value)
  }

  init(arrayLiteral elements: WireJSON...) {
    self = .array(elements)
  }

  init(dictionaryLiteral elements: (String, WireJSON)...) {
    self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
  }
}
