import ClaudeMortise
import Foundation

nonisolated enum HeadlessLaunch {
  static let claudeThatSwapsJSONLines = [
    "claude", "-p",
    "--input-format", "stream-json",
    "--output-format", "stream-json",
    "--verbose",
    "--include-partial-messages",
    "--permission-prompt-tool=stdio",
  ]

  static let settingsTheEngineNeeds = [
    "CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS": "1",
    "CLAUDE_CODE_ENABLE_TODO_TOOLS": "1",
  ]

  static let configDirectoryVariable = "CLAUDE_CONFIG_DIR"
  static let prefixOfVariablesLeftByAClaudeSession = "CLAUDE"
  static let startupFilesByShell = ["zsh": "~/.zshrc", "bash": "~/.bashrc"]
  static let fallbackShell = (path: "/bin/zsh", startupFile: "~/.zshrc")

  static func process(
    for launch: AgentSessionLaunch, inheritedEnvironment: [String: String]
  ) -> LineProcessLaunch {
    let shell = shellThatLoadsTheUsersPath(userShell: inheritedEnvironment["SHELL"])
    let folder = launch.sessionFolder.map(KeptSessionFolder.init)

    return LineProcessLaunch(
      executable: shell.executable,
      arguments: shell.arguments
        + [launch.workingDirectory.path(percentEncoded: false), toolSearchPath(for: launch)]
        + variablesSetAfterTheShellStartsUp(for: launch)
        + (folder?.launcherArguments() ?? [])
        + claudeCommand(for: launch),
      environment: inheritedEnvironment.filter { !$0.key.hasPrefix(prefixOfVariablesLeftByAClaudeSession) },
      workingDirectory: launch.workingDirectory,
      keptIn: folder
    )
  }

  static func shellThatLoadsTheUsersPath(userShell: String?) -> (executable: URL, arguments: [String]) {
    let knownShell = userShell.flatMap { shell in
      startupFilesByShell[URL(filePath: shell).lastPathComponent].map { (path: shell, startupFile: $0) }
    }
    let shell = knownShell ?? fallbackShell
    let loadStartupFile = "[ -f \(shell.startupFile) ] && . \(shell.startupFile) >/dev/null 2>&1 </dev/null"

    return (URL(filePath: shell.path), ["-l", "-c", "\(loadStartupFile); \(runCommandInFolder)", "--"])
  }

  // A startup file may change folder and PATH, so the folder ($1) and the app's tools ($2) are set after it.
  static let runCommandInFolder = #"builtin cd -- "$1" >/dev/null && PATH="${2:+$2:}$PATH" && shift 2 && exec "$@""#

  static func toolSearchPath(for launch: AgentSessionLaunch) -> String {
    guard let toolDirectory = launch.toolDirectory else { return "" }

    let path = toolDirectory.path(percentEncoded: false)

    return path.hasSuffix("/") ? String(path.dropLast()) : path
  }

  // A startup file may export its own account folder, so the launch's variables are set after it has run.
  static func variablesSetAfterTheShellStartsUp(for launch: AgentSessionLaunch) -> [String] {
    let account =
      launch.configDirectory.map { ["\(configDirectoryVariable)=\($0.path(percentEncoded: false))"] }
      ?? ["-u", configDirectoryVariable]
    let variables = settingsTheEngineNeeds.merging(launch.extraEnvironment) { _, extra in extra }
      .filter { $0.key != configDirectoryVariable }

    return ["/usr/bin/env"] + account + variables.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
  }

  static func claudeCommand(for launch: AgentSessionLaunch) -> [String] {
    var command = claudeThatSwapsJSONLines

    command += conversationArguments(launch.conversation)
    command += argument("--name", launch.name)
    command += argument("--model", launch.model)
    command += argument("--effort", launch.effort)
    command += argument("--permission-mode", launch.permissionMode)
    command += launch.extraArguments

    return command
  }

  private static func conversationArguments(_ conversation: AgentSessionLaunch.Conversation) -> [String] {
    switch conversation {
    case .new(let id): ["--session-id", id.uuidString.lowercased()]
    case .resumed(let idOrName): ["--resume=\(idOrName)"]
    }
  }

  private static func argument(_ flag: String, _ value: String?) -> [String] {
    value.map { [flag, $0] } ?? []
  }
}
