import ArgumentParser
import ClaudeMortise
import Foundation

public nonisolated enum SkillDocument {
  static let helpColumns = 100

  public static func make(for root: any ParsableCommand.Type, app: MortiseApp) -> String {
    let tool = app.toolName
    let header = """
      ---
      name: \(tool)
      description: Work with \(app.name) through its `\(tool)` command. Use when asked to do anything in \(app.name), \
      or before running `\(tool)`.
      ---

      # \(tool)

      `\(tool)` is on the PATH in every \(app.name) terminal. Every command below takes `--help`.
      Commands that print take `--json` for output a program can read. A command whose help lists `--dry-run` \
      shows its result without changing anything. A command whose help lists `--confirm` deletes something or \
      spends money: ask the user before adding it.
      """

    let sections = commandPaths(below: [root]).map { path in
      let help =
        path.count == 1
        ? root.helpMessage(columns: helpColumns)
        : root.helpMessage(for: path.last!, columns: helpColumns)
      let name = ([tool] + path.dropFirst().map { $0._commandName }).joined(separator: " ")
      return "## \(name)\n\n```text\n\(help.trimmingCharacters(in: .whitespacesAndNewlines))\n```"
    }

    return ([header] + sections).joined(separator: "\n\n") + "\n"
  }

  static func commandPaths(below path: [any ParsableCommand.Type]) -> [[any ParsableCommand.Type]] {
    let subcommands = path.last!.configuration.subcommands
    return [path] + subcommands.flatMap { commandPaths(below: path + [$0]) }
  }
}

nonisolated extension MortisePlugin {
  public init(
    app: MortiseApp,
    tool: any ParsableCommand.Type,
    extraHooks: [String: [String]] = [:],
    for sessions: SessionKind = .terminal
  ) throws {
    let hooksForTheUserView = UserViewCommand.hooks(for: app, tool: tool)

    try self.init(
      app: app,
      skill: SkillDocument.make(for: tool, app: app),
      extraHooks: extraHooks.merging(hooksForTheUserView) { extra, ours in extra + ours },
      for: sessions)
  }
}
