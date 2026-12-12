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
    #expect(app.pluginDirectory.path(percentEncoded: false).hasSuffix("/notes-dev/claude-plugin/"))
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

  @Test func tabsFindTheToolFirstAndLoadOnlyThisAppsPlugin() throws {
    let app = MortiseApp(
      name: "Notes", toolName: "notes",
      bundleURL: URL(filePath: "/Applications/Notes.app", directoryHint: .isDirectory))

    let environment = app.tabEnvironment(
      socketPath: "/tmp/notes-501/pid-1",
      inheriting: ["PATH": "/usr/bin", "CLAUDE_CODE_PLUGIN_DIRS": "/mine", "ZMX_DIR": "/tmp/zmx-test"])

    let toolDirectory = try #require(app.toolDirectory?.path(percentEncoded: false))
    #expect(toolDirectory.hasPrefix("/Applications/Notes.app/Contents/Resources/bin"))
    #expect(environment["PATH"] == "\(toolDirectory):/usr/bin")
    #expect(environment["CLAUDE_CODE_PLUGIN_DIRS"] == app.pluginDirectory.path(percentEncoded: false))
    #expect(environment["NOTES_SOCKET_PATH"] == "/tmp/notes-501/pid-1")
    #expect(environment["ZMX_DIR"] == "/tmp/zmx-test")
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

    let hooks = try #require(try Self.json(at: directory.appending(path: "hooks/hooks.json"))["hooks"] as? [String: Any])
    #expect(Set(hooks.keys) == Set(ClaudeHooks.byEvent.keys))

    let skill = try String(contentsOf: directory.appending(path: MortisePlugin.skillPath("notes")), encoding: .utf8)
    #expect(skill == "# notes\n")
  }

  @Test func writesIntoTheAppsOwnPluginFolder() throws {
    let plugin = try MortisePlugin(app: MortiseApp(name: "Notes", toolName: "notes"), skill: "")

    #expect(plugin.directory == MortiseApp(name: "Notes", toolName: "notes").pluginDirectory)
  }

  private static func json(at url: URL) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  }
}
