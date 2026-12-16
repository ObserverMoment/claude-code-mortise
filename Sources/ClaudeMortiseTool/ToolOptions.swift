import ArgumentParser
import Foundation

public nonisolated struct JSONOutputOption: ParsableArguments {
  static let replacementForControlCharacters: Unicode.Scalar = "\u{FFFD}"

  @Flag(name: .customLong("json"), help: "Print JSON instead of text.")
  public var isOn = false

  public init() {}

  public func print(_ output: some ToolOutput) throws {
    guard isOn else { return Swift.print(Self.withoutTerminalControls(output.text)) }

    Swift.print(try Self.json(output))
  }

  static func json(_ output: some ToolOutput) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601

    return String(bytes: try encoder.encode(output), encoding: .utf8) ?? ""
  }

  // Text from a run's results can carry escape sequences that would drive the terminal, such as a clipboard write.
  static func withoutTerminalControls(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      let isLayout = scalar == "\n" || scalar == "\t"
      let isControl = scalar.properties.generalCategory == .control && !isLayout
      scalars.append(isControl ? replacementForControlCharacters : scalar)
    }

    return String(scalars)
  }
}

public nonisolated struct DryRunOption: ParsableArguments {
  @Flag(name: .customLong("dry-run"), help: "Show the result without changing anything.")
  public var isOn = false

  public init() {}
}

public nonisolated struct ConfirmOption: ParsableArguments {
  @Flag(name: .customLong("confirm"), help: "Confirm a change that deletes something or spends money.")
  public var isOn = false

  public init() {}

  public func require(for action: String) throws {
    guard !isOn else { return }

    throw ToolFailure("\(action) needs --confirm. Ask the user first.")
  }
}
