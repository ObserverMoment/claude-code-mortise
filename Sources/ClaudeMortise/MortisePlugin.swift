import Foundation

public nonisolated struct MortisePlugin: Equatable, Sendable {
  public enum SessionKind: Equatable, Sendable {
    case terminal
    case headless
  }

  let directory: URL
  let files: [String: Data]

  public init(
    app: MortiseApp, skill: String, extraHooks: [String: [String]] = [:], for sessions: SessionKind = .terminal
  ) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

    let manifest = Manifest(name: app.slug, description: "\(app.name)'s command and agent signals.")
    directory = Self.directory(of: app, for: sessions)
    files = [
      ".claude-plugin/plugin.json": try encoder.encode(manifest),
      "hooks/hooks.json": try encoder.encode(HooksFile(hooks: Self.hooks(adding: extraHooks, for: sessions))),
      Self.skillPath(app.toolName): Data(skill.utf8),
    ]
  }

  private static func directory(of app: MortiseApp, for sessions: SessionKind) -> URL {
    switch sessions {
    case .terminal: app.pluginDirectory
    case .headless: app.headlessPluginDirectory
    }
  }

  // The package's hooks report by writing to the session's terminal, and the headless engine reports for itself.
  private static func hooks(
    adding extraHooks: [String: [String]], for sessions: SessionKind
  ) -> [String: [ClaudeHooks.Group]] {
    switch sessions {
    case .terminal: ClaudeHooks.byEvent(adding: extraHooks)
    case .headless: ClaudeHooks.groups(running: extraHooks)
    }
  }

  public static func skillPath(_ name: String) -> String {
    "skills/\(name)/SKILL.md"
  }

  public func write() throws {
    try write(to: directory)
  }

  func write(to directory: URL) throws {
    let fileManager = FileManager.default
    let staging = directory.deletingLastPathComponent()
      .appending(path: ".\(directory.lastPathComponent)-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? fileManager.removeItem(at: staging) }

    for (path, contents) in files {
      let file = staging.appending(path: path, directoryHint: .notDirectory)
      try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try contents.write(to: file)
    }

    try? fileManager.removeItem(at: directory)
    try fileManager.moveItem(at: staging, to: directory)
  }

  private struct Manifest: Encodable {
    let name: String
    let description: String
  }

  private struct HooksFile: Encodable {
    let hooks: [String: [ClaudeHooks.Group]]
  }
}
