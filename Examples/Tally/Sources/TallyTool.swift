import ArgumentParser
import ClaudeMortise
import ClaudeMortiseTool

struct TallyTool: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: MortiseApp.host.toolName,
    abstract: "Read and change the count that Tally shows.",
    subcommands: [Show.self, Add.self, Reset.self, UserViewCommand.self]
  )

  nonisolated static func send(_ change: TallyChange, dryRun: DryRunOption, output: JSONOutputOption) throws {
    guard let count = change.applied(to: TallyFile.read()) else {
      throw ToolFailure("The count would be too large.")
    }

    if !dryRun.isOn { try AppSocket(app: .host).send(deeplink: change.deeplink) }

    try output.print(CountOutput(count: count, isPreview: dryRun.isOn))
  }
}

extension TallyTool {
  struct Show: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print the count.")

    @OptionGroup var output: JSONOutputOption

    func run() throws {
      try output.print(CountOutput(count: TallyFile.read(), isPreview: false))
    }
  }

  struct Add: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Add to the count. Tally shows the new count at once.")

    @Argument(help: "How much to add, a whole number above zero.") var amount: Int
    @OptionGroup var dryRun: DryRunOption
    @OptionGroup var output: JSONOutputOption

    func validate() throws {
      guard amount > 0 else { throw ValidationError("The amount must be above zero.") }
    }

    func run() throws {
      try TallyTool.send(.add(amount), dryRun: dryRun, output: output)
    }
  }

  struct Reset: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Set the count back to zero.")

    @OptionGroup var dryRun: DryRunOption
    @OptionGroup var confirm: ConfirmOption
    @OptionGroup var output: JSONOutputOption

    func run() throws {
      if !dryRun.isOn { try confirm.require(for: "Resetting the count") }

      try TallyTool.send(.reset, dryRun: dryRun, output: output)
    }
  }
}

nonisolated struct CountOutput: ToolOutput {
  let count: Int
  let isPreview: Bool

  var text: String { isPreview ? "The count would be \(count)." : "The count is \(count)." }
}
