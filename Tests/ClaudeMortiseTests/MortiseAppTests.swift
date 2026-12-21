import Darwin
import Foundation
import Testing

@testable import ClaudeMortise

struct MortiseAppTests {
  @Test func everyNameComesFromTheAppName() {
    let app = MortiseApp(name: "Notes Dev", toolName: "notes")

    #expect(app.slug == "notes-dev")
    #expect(app.zmxSessionPrefix == "notes-dev-")
    #expect(app.socketDirectory == "/tmp/notes-dev-\(getuid())")
    #expect(app.socketPathVariable == "NOTES_SOCKET_PATH")
    #expect(app.supportDirectory.path(percentEncoded: false).hasSuffix("/Application Support/notes-dev/"))
    #expect(app.pluginDirectory == app.supportDirectory.appending(path: "claude-plugin", directoryHint: .isDirectory))
  }

  @Test func slugsAreShortLowercaseAndNeverEmpty() {
    #expect(MortiseApp.slug(of: "Notes") == "notes")
    #expect(MortiseApp.slug(of: "Loupe – Code Review!") == "loupe-code-r")
    #expect(MortiseApp.slug(of: "見る") == "app")
    #expect(MortiseApp.slug(of: "") == "app")
  }

  @Test func sessionsOfOtherAppsAndOfTheDevBuildAreNeverOwned() {
    let surface = String(repeating: "a", count: ZmxSessionID.surfaceIDLength)

    #expect(ZmxSessionID.isOwned(ZmxSessionID.prefix + surface))
    #expect(!ZmxSessionID.isOwned("other-" + surface))
    #expect(!ZmxSessionID.isOwned(ZmxSessionID.prefix + "dev-" + surface))
  }

  @Test func tabsFindTheToolFirstAndLoadOnlyThisAppsPlugin() {
    let app = MortiseApp(
      name: "Notes", toolName: "notes",
      bundleURL: URL(filePath: "/Applications/Notes.app", directoryHint: .isDirectory))

    let environment = app.tabEnvironment(
      socketPath: "/tmp/notes-501/pid-1",
      inheriting: ["PATH": "/usr/bin", "CLAUDE_CODE_PLUGIN_DIRS": "/mine", "ZMX_DIR": "/tmp/zmx-test"])

    #expect(environment["PATH"] == "/Applications/Notes.app/Contents/Resources/bin:/usr/bin")
    #expect(environment["CLAUDE_CODE_PLUGIN_DIRS"] == app.pluginDirectory.path(percentEncoded: false))
    #expect(environment["NOTES_SOCKET_PATH"] == "/tmp/notes-501/pid-1")
    #expect(environment["ZMX_DIR"] == "/tmp/zmx-test")
  }

  @Test func aTabThatLoadsNoPluginStillFindsTheToolAndTheSocket() {
    let app = MortiseApp(
      name: "Notes", toolName: "notes",
      bundleURL: URL(filePath: "/Applications/Notes.app", directoryHint: .isDirectory))

    let environment = app.tabEnvironment(
      socketPath: "/tmp/notes-501/pid-1", loadsPlugin: false,
      inheriting: ["PATH": "/usr/bin", "ZMX_DIR": "/tmp/zmx-test"])

    #expect(
      environment == [
        "PATH": "/Applications/Notes.app/Contents/Resources/bin:/usr/bin",
        "NOTES_SOCKET_PATH": "/tmp/notes-501/pid-1",
        "ZMX_DIR": "/tmp/zmx-test",
      ]
    )
  }

  @Test func headlessSessionsLoadTheHeadlessPluginAndReachTheAppsSocket() {
    let app = MortiseApp(name: "Notes", toolName: "notes")

    #expect(
      app.headlessSessionEnvironment(socketPath: "/tmp/notes-501/pid-1") == [
        "CLAUDE_CODE_PLUGIN_DIRS": app.headlessPluginDirectory.path(percentEncoded: false),
        "NOTES_SOCKET_PATH": "/tmp/notes-501/pid-1",
      ]
    )
    #expect(app.headlessSessionEnvironment(socketPath: nil).keys.sorted() == ["CLAUDE_CODE_PLUGIN_DIRS"])
  }

  @Test func theBundledRuntimeShipsWithThePackage() throws {
    let zmx = try #require(MortiseResources.zmx)
    let ghostty = try #require(MortiseResources.ghostty)

    #expect(FileManager.default.isExecutableFile(atPath: zmx.path(percentEncoded: false)))
    let terminfo = ghostty.deletingLastPathComponent().appending(path: "terminfo")
    #expect(FileManager.default.fileExists(atPath: terminfo.path(percentEncoded: false)))
  }
}

struct MortisePluginTests {
  @Test func writesOnlyTheManifestHooksAndSkill() throws {
    let directory = URL.temporaryDirectory.appending(path: "mortise-plugin-\(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }

    let plugin = try MortisePlugin(app: MortiseApp(name: "Notes Dev", toolName: "notes"), skill: "# notes\n")
    let leftover = directory.appending(path: "skills/renamed/SKILL.md")
    try FileManager.default.createDirectory(at: leftover.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("# old\n".utf8).write(to: leftover)

    try plugin.write(to: directory)
    try plugin.write(to: directory)

    #expect(!FileManager.default.fileExists(atPath: leftover.path(percentEncoded: false)))
    let manifest = try Self.json(at: directory.appending(path: ".claude-plugin/plugin.json"))
    #expect(manifest["name"] as? String == "notes-dev")

    let hooksFile = try Self.json(at: directory.appending(path: "hooks/hooks.json"))
    let hooks = try #require(hooksFile["hooks"] as? [String: Any])
    #expect(Set(hooks.keys) == Set(ClaudeHooks.byEvent.keys))

    let skill = try String(contentsOf: directory.appending(path: MortisePlugin.skillPath("notes")), encoding: .utf8)
    #expect(skill == "# notes\n")
  }

  @Test func extraHooksJoinTheirEventAsGroupsOfTheirOwnAfterThePackagesHooks() throws {
    let notice = "printf 'The context files are in %s' \"$NOTES_FILES\""
    let packageSessionStart = try #require(ClaudeHooks.byEvent["SessionStart"])

    let hooks = ClaudeHooks.byEvent(adding: ["SessionStart": [notice, "true"], "FileChanged": [notice]])

    let added = [ClaudeHooks.Group(command: notice), ClaudeHooks.Group(command: "true")]
    #expect(hooks["SessionStart"] == packageSessionStart + added)
    #expect(hooks["FileChanged"] == [ClaudeHooks.Group(command: notice)])
    #expect(hooks["Stop"] == ClaudeHooks.byEvent["Stop"])
    #expect(added.allSatisfy { $0.matcher == nil && $0.hooks.map(\.timeout) == [ClaudeHookCommand.timeoutSeconds] })
  }

  @Test func thePluginWritesItsExtraHooksIntoTheHooksFile() throws {
    let app = MortiseApp(name: "Notes", toolName: "notes")
    let extraHooks = ["SessionStart": ["printf 'hello'"]]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

    let plain = try MortisePlugin(app: app, skill: "")
    let extended = try MortisePlugin(app: app, skill: "", extraHooks: extraHooks)

    #expect(plain.files["hooks/hooks.json"] == (try encoder.encode(["hooks": ClaudeHooks.byEvent])))
    #expect(
      extended.files["hooks/hooks.json"] == (try encoder.encode(["hooks": ClaudeHooks.byEvent(adding: extraHooks)])))
    #expect(plain.files["hooks/hooks.json"] != extended.files["hooks/hooks.json"])
  }

  @Test func aPluginForHeadlessSessionsHoldsOnlyTheAppsOwnHooksInAFolderOfItsOwn() throws {
    let app = MortiseApp(name: "Notes", toolName: "notes")
    let extraHooks = ["SessionStart": ["printf 'hello'"]]

    let plugin = try MortisePlugin(app: app, skill: "# notes\n", extraHooks: extraHooks, for: .headless)
    let hooksFile = try #require(plugin.files["hooks/hooks.json"])
    let hooksByEvent = try #require(
      (try JSONSerialization.jsonObject(with: hooksFile) as? [String: Any])?["hooks"] as? [String: Any])

    #expect(plugin.directory == app.headlessPluginDirectory)
    #expect(plugin.directory != app.pluginDirectory)
    #expect(Array(hooksByEvent.keys) == ["SessionStart"])
    #expect(try #require(String(bytes: hooksFile, encoding: .utf8)).contains("printf 'hello'"))
    #expect(plugin.files[MortisePlugin.skillPath("notes")] == Data("# notes\n".utf8))
    #expect(
      plugin.files[".claude-plugin/plugin.json"]
        == (try MortisePlugin(app: app, skill: "")).files[".claude-plugin/plugin.json"])
  }

  @Test func writesIntoTheAppsOwnPluginFolder() throws {
    let plugin = try MortisePlugin(app: MortiseApp(name: "Notes", toolName: "notes"), skill: "")

    #expect(plugin.directory == MortiseApp(name: "Notes", toolName: "notes").pluginDirectory)
  }

  private static func json(at url: URL) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  }
}
