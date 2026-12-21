import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct HeadlessLaunchTests {
  static let project = URL(filePath: "/tmp/project")
  static let sessionID = UUID(uuidString: "DEADBEEF-DEAD-4EEF-8EAD-BEEFDEADBEEF")!

  @Test func aNewConversationCarriesItsIDAndEveryChoice() {
    let launch = AgentSessionLaunch(
      workingDirectory: Self.project,
      conversation: .new(id: Self.sessionID),
      name: "Fix the widget",
      model: "claude-haiku-5-5",
      effort: "low",
      permissionMode: "plan"
    )

    #expect(
      HeadlessLaunch.claudeCommand(for: launch)
        == HeadlessLaunch.claudeThatSwapsJSONLines + [
          "--session-id", "deadbeef-dead-4eef-8ead-beefdeadbeef",
          "--name", "Fix the widget",
          "--model", "claude-haiku-5-5",
          "--effort", "low",
          "--permission-mode", "plan",
        ]
    )
  }

  @Test func aResumedConversationIsNamedAndAddsNothingElse() {
    let launch = AgentSessionLaunch(workingDirectory: Self.project, conversation: .resumed(idOrName: "Fix the widget"))

    #expect(
      HeadlessLaunch.claudeCommand(for: launch)
        == HeadlessLaunch.claudeThatSwapsJSONLines + ["--resume=Fix the widget"]
    )
  }

  @Test func aResumeNameThatLooksLikeAFlagStaysTheName() {
    let launch = AgentSessionLaunch(workingDirectory: Self.project, conversation: .resumed(idOrName: "--verbose"))

    #expect(HeadlessLaunch.claudeCommand(for: launch).last == "--resume=--verbose")
  }

  @Test func extraArgumentsFollowTheEnginesOwnInTheOrderGiven() {
    let launch = AgentSessionLaunch(
      workingDirectory: Self.project,
      permissionMode: "plan",
      extraArguments: ["--append-system-prompt", "Report when done.", "--worktree", "fix-login"]
    )

    #expect(
      HeadlessLaunch.claudeCommand(for: launch).suffix(6) == [
        "--permission-mode", "plan", "--append-system-prompt", "Report when done.", "--worktree", "fix-login",
      ]
    )
  }

  @Test func aSessionWithAFolderStartsThroughTheLauncherThatKeepsItRunning() {
    let folder = KeptSessionFolder(url: URL(filePath: "/tmp/sessions/one"))
    let launch = AgentSessionLaunch(
      workingDirectory: Self.project, conversation: .new(id: Self.sessionID), sessionFolder: folder.url
    )

    let process = HeadlessLaunch.process(for: launch, inheritedEnvironment: [:])

    let launcherThenClaude = folder.launcherArguments() + HeadlessLaunch.claudeCommand(for: launch)

    #expect(process.keptIn == folder)
    #expect(Array(process.arguments.suffix(launcherThenClaude.count)) == launcherThenClaude)
  }

  @Test func aSessionWithNoFolderEndsWithItsApp() {
    let launch = AgentSessionLaunch(workingDirectory: Self.project)

    #expect(HeadlessLaunch.process(for: launch, inheritedEnvironment: [:]).keptIn == nil)
  }

  @Test func theAccountFolderIsSetAfterTheShellStartsUpAndExtrasCannotChangeIt() {
    let launch = AgentSessionLaunch(
      workingDirectory: Self.project,
      configDirectory: URL(filePath: "/Users/dev/.claude-personal"),
      extraEnvironment: [
        "CLAUDE_CODE_ENTRYPOINT": "tally", "CLAUDE_CODE_ENABLE_TODO_TOOLS": "0", "CLAUDE_CONFIG_DIR": "/elsewhere",
      ]
    )

    #expect(
      HeadlessLaunch.variablesSetAfterTheShellStartsUp(for: launch) == [
        "/usr/bin/env",
        "CLAUDE_CONFIG_DIR=/Users/dev/.claude-personal",
        "CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=1",
        "CLAUDE_CODE_ENABLE_TODO_TOOLS=0",
        "CLAUDE_CODE_ENTRYPOINT=tally",
      ]
    )
  }

  @Test func theDefaultAccountClearsAnAccountFolderTheShellExports() {
    let launch = AgentSessionLaunch(workingDirectory: Self.project)

    #expect(
      HeadlessLaunch.variablesSetAfterTheShellStartsUp(for: launch) == [
        "/usr/bin/env",
        "-u", "CLAUDE_CONFIG_DIR",
        "CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=1",
        "CLAUDE_CODE_ENABLE_TODO_TOOLS=1",
      ]
    )
  }

  @Test(arguments: [
    ("/bin/zsh", "/bin/zsh", "~/.zshrc"),
    ("/opt/homebrew/bin/bash", "/opt/homebrew/bin/bash", "~/.bashrc"),
    ("/opt/homebrew/bin/fish", "/bin/zsh", "~/.zshrc"),
  ])
  func theShellLoadsItsStartupFileThenRunsTheCommand(userShell: String, executable: String, startupFile: String) {
    let shell = HeadlessLaunch.shellThatLoadsTheUsersPath(userShell: userShell)

    #expect(shell.executable == URL(filePath: executable))
    #expect(
      shell.arguments == [
        "-l", "-c",
        "[ -f \(startupFile) ] && . \(startupFile) >/dev/null 2>&1 </dev/null; \(HeadlessLaunch.runCommandInFolder)",
        "--",
      ]
    )
  }

  @Test func foldersWithSpacesAndAccentsReachTheShellUnchanged() {
    let launch = AgentSessionLaunch(
      workingDirectory: URL(filePath: "/Users/dev/My Files/café"),
      configDirectory: URL(filePath: "/Users/dev/My Files/.claude-café")
    )

    let arguments = HeadlessLaunch.process(for: launch, inheritedEnvironment: ["SHELL": "/bin/zsh"]).arguments

    #expect(arguments.contains("/Users/dev/My Files/café"))
    #expect(arguments.contains("CLAUDE_CONFIG_DIR=/Users/dev/My Files/.claude-café"))
  }

  @Test(
    .timeLimit(.minutes(1)),
    arguments: [
      (nil, "/startup/bin:/usr/bin:/bin"),
      (
        URL(filePath: "/Applications/My Tally.app/Contents/Resources/bin", directoryHint: .isDirectory),
        "/Applications/My Tally.app/Contents/Resources/bin:/startup/bin:/usr/bin:/bin"
      ),
    ]
  )
  func theLaunchWinsOverAStartupFileThatChangesFolderAccountAndPath(
    toolDirectory: URL?, searchPath: String
  ) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: "mortise-launch-\(UUID().uuidString)")
    let project = home.appending(path: "My Project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try """
    cd /
    cd() { builtin cd "$1"; }
    export CLAUDE_CONFIG_DIR=/elsewhere
    export PATH=/startup/bin:/usr/bin:/bin
    echo noise
    read swallowed

    """.write(to: home.appending(path: ".bashrc"), atomically: true, encoding: .utf8)

    let launch = AgentSessionLaunch(workingDirectory: project, toolDirectory: toolDirectory)
    let shell = HeadlessLaunch.shellThatLoadsTheUsersPath(userShell: "/bin/bash")
    let standIn = ["/bin/sh", "-c", #"pwd; echo "${CLAUDE_CONFIG_DIR:-unset}"; echo "$PATH"; cat"#]
    let process = try LineProcessClient.live.start(
      LineProcessLaunch(
        executable: shell.executable,
        arguments: shell.arguments
          + [project.path(percentEncoded: false), HeadlessLaunch.toolSearchPath(for: launch)]
          + HeadlessLaunch.variablesSetAfterTheShellStartsUp(for: launch)
          + standIn,
        environment: ["HOME": home.path(percentEncoded: false), "PATH": "/usr/bin:/bin"],
        workingDirectory: home
      )
    )
    var outputs = process.output.makeAsyncIterator()

    process.write("first line")
    process.closeInput()

    #expect(await outputs.next() == .line(project.path(percentEncoded: false)))
    #expect(await outputs.next() == .line("unset"))
    #expect(await outputs.next() == .line(searchPath))
    #expect(await outputs.next() == .line("first line"))
    #expect(await outputs.next() == .exited(status: 0))
  }

  @Test func noShellInTheEnvironmentFallsBackToZsh() {
    #expect(HeadlessLaunch.shellThatLoadsTheUsersPath(userShell: nil).executable == URL(filePath: "/bin/zsh"))
  }

  @Test func theProcessDropsVariablesLeftByAnotherClaudeSession() {
    let launch = AgentSessionLaunch(workingDirectory: Self.project, conversation: .new(id: Self.sessionID))
    let inherited = [
      "PATH": "/usr/bin", "SHELL": "/bin/zsh", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli",
      "CLAUDE_CONFIG_DIR": "/elsewhere",
    ]

    let process = HeadlessLaunch.process(for: launch, inheritedEnvironment: inherited)

    #expect(process.environment == ["PATH": "/usr/bin", "SHELL": "/bin/zsh"])
    #expect(process.executable == URL(filePath: "/bin/zsh"))
    #expect(process.workingDirectory == Self.project)
    #expect(
      process.arguments
        == HeadlessLaunch.shellThatLoadsTheUsersPath(userShell: "/bin/zsh").arguments
        + ["/tmp/project", ""]
        + HeadlessLaunch.variablesSetAfterTheShellStartsUp(for: launch)
        + HeadlessLaunch.claudeCommand(for: launch)
    )
  }
}
