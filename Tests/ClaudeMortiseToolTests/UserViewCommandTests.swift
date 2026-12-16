import ArgumentParser
import Foundation
import Testing

@testable import ClaudeMortise
@testable import ClaudeMortiseTool

struct UserViewCommandTests {
  private static let app = MortiseApp(
    name: "Notes", toolName: "notes",
    bundleURL: URL(filePath: "/Applications/Rich's Notes.app", directoryHint: .isDirectory))

  private static func promptHooks(of tool: any ParsableCommand.Type, app: MortiseApp = app) -> [String] {
    UserViewCommand.hooks(for: app, tool: tool)["UserPromptSubmit"] ?? []
  }

  @Test func aToolWithTheCommandGetsAHookThatRunsTheAppsOwnCopy() {
    let file = #"'/Applications/Rich'\''s Notes.app/Contents/Resources/bin/notes'"#

    #expect(Self.promptHooks(of: Notes.self) == ["cat >/dev/null; \(file) user-view --for-hook 2>/dev/null || true"])
  }

  @Test func theHookFollowsACommandAddedBelowAnother() {
    #expect(Self.promptHooks(of: NotesWithANestedView.self).first?.contains(" app user-view --for-hook") == true)
  }

  @Test func aToolWithoutTheCommandOrABundleGetsNoHook() {
    #expect(Self.promptHooks(of: NotesWithoutAView.self).isEmpty)
    #expect(Self.promptHooks(of: Notes.self, app: MortiseApp(name: "Notes", toolName: "notes")).isEmpty)
  }

  @Test func thePluginKeepsItsOwnPromptHookAndTheAppsHooksBesideTheNote() throws {
    let appsOwnHook = "printf 'hello'"
    let plugin = try MortisePlugin(app: Self.app, tool: Notes.self, extraHooks: ["UserPromptSubmit": [appsOwnHook]])
    let plain = try MortisePlugin(app: Self.app, tool: NotesWithoutAView.self)

    let packageHooks = try Self.promptCommands(in: plain)
    #expect(try Self.promptCommands(in: plugin) == packageHooks + [appsOwnHook] + Self.promptHooks(of: Notes.self))
  }

  @Test(arguments: ["exit 2", "echo broken >&2; exit 64", "kill -9 $$"])
  func aFailingToolNeverBlocksThePrompt(toolScript: String) throws {
    let app = try Self.appWhoseToolRuns(toolScript)
    defer { Self.remove(app) }

    let result = try Self.runPromptHook(of: app)

    #expect(result == HookResult(exitCode: 0, output: ""))
  }

  @Test func aMissingToolNeverBlocksThePrompt() throws {
    let app = try Self.appWhoseToolRuns("exit 0")
    Self.remove(app)

    #expect(try Self.runPromptHook(of: app) == HookResult(exitCode: 0, output: ""))
  }

  @Test func theHookPrintsWhatTheToolPrints() throws {
    let app = try Self.appWhoseToolRuns(#"printf '%s ' "$@""#)
    defer { Self.remove(app) }

    #expect(try Self.runPromptHook(of: app).output == "user-view --for-hook ")
  }

  @Test func inAHookTheCommandStaysQuietWhenTheAppIsNotRunning() throws {
    let command = try #require(try UserViewCommand.parseAsRoot(["--for-hook"]) as? UserViewCommand)

    #expect(throws: Never.self) { try command.run() }
  }

  @Test func aHookWaitsForLessTimeThanClaudeCodeGivesIt() throws {
    let inAHook = try #require(try UserViewCommand.parseAsRoot(["--for-hook"]) as? UserViewCommand)
    let typed = try #require(try UserViewCommand.parseAsRoot([]) as? UserViewCommand)

    #expect(inAHook.replyTimeout <= .seconds(1))
    #expect(inAHook.replyTimeout < .seconds(ClaudeHookCommand.timeoutSeconds))
    #expect(typed.replyTimeout == AppSocket.replyTimeout)
  }

  @Test func theHelpHidesTheHookFlag() {
    #expect(!UserViewCommand.helpMessage().contains(UserViewCommand.hookFlag))
  }

  @Test func jsonOutputWritesTimesAsText() throws {
    let snapshot = UserViewSnapshot(
      appName: "Notes", takenAt: Date(timeIntervalSince1970: 0), screenPath: ["Inbox"], openItem: nil,
      selectedItems: [], facts: [], readMoreCommands: [], previousScreens: [])

    let json = try JSONOutputOption.json(UserViewOutput(snapshot: snapshot))

    #expect(json.contains(#""takenAt" : "1970-01-01T00:00:00Z""#))
  }

  @Test(arguments: [[], ["note"], ["--list", "note"], ["--list", "note", "n-1"]])
  func showNeedsAnItemOrTheList(arguments: [String]) {
    #expect(throws: (any Error).self) { try ShowItemCommand.parse(arguments) }
  }

  @Test func showTakesAnItemOrTheList() throws {
    #expect(try ShowItemCommand.parse(["note", "n-1"]).id == "n-1")
    #expect(try ShowItemCommand.parse(["--list"]).listsKinds)
  }

  private struct HookResult: Equatable {
    let exitCode: Int32
    let output: String?
  }

  private static func runPromptHook(of app: MortiseApp) throws -> HookResult {
    let hook = try #require(promptHooks(of: Notes.self, app: app).first)
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", hook]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let outputData = try output.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()

    return HookResult(
      exitCode: process.terminationStatus,
      output: String(bytes: outputData, encoding: .utf8))
  }

  private static func appWhoseToolRuns(_ script: String) throws -> MortiseApp {
    let bundleURL = URL.temporaryDirectory.appending(path: "It's \(UUID()).app", directoryHint: .isDirectory)
    let app = MortiseApp(name: "Notes", toolName: "notes", bundleURL: bundleURL)
    let toolDirectory = try #require(app.toolDirectory)
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    let tool = toolDirectory.appending(path: "notes")
    try Data("#!/bin/sh\n\(script)\n".utf8).write(to: tool)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: tool.path(percentEncoded: false))

    return app
  }

  private static func remove(_ app: MortiseApp) {
    guard let bundleURL = app.bundleURL else { return }

    try? FileManager.default.removeItem(at: bundleURL)
  }

  private static func promptCommands(in plugin: MortisePlugin) throws -> [String] {
    struct HooksFile: Decodable {
      struct Group: Decodable { let hooks: [Command] }
      struct Command: Decodable { let command: String }
      let hooks: [String: [Group]]
    }

    let contents = try #require(plugin.files["hooks/hooks.json"])
    let groups = try JSONDecoder().decode(HooksFile.self, from: contents).hooks["UserPromptSubmit"] ?? []
    return groups.flatMap(\.hooks).map(\.command)
  }

  private struct Notes: ParsableCommand {
    static let configuration = CommandConfiguration(subcommands: [UserViewCommand.self, ShowItemCommand.self])
  }

  private struct NotesWithoutAView: ParsableCommand {
    static let configuration = CommandConfiguration(subcommands: [ShowItemCommand.self])
  }

  private struct NotesWithANestedView: ParsableCommand {
    static let configuration = CommandConfiguration(subcommands: [AppCommands.self])
  }

  private struct AppCommands: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "app", subcommands: [UserViewCommand.self])
  }
}
