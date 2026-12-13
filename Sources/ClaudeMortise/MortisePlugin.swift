import Foundation

public nonisolated struct MortisePlugin: Equatable, Sendable {
  let directory: URL
  let files: [String: Data]

  public init(app: MortiseApp, skill: String, extraHooks: [String: [String]] = [:]) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

    let manifest = Manifest(name: app.slug, description: "\(app.name)'s command and agent signals.")
    directory = app.pluginDirectory
    files = [
      ".claude-plugin/plugin.json": try encoder.encode(manifest),
      "hooks/hooks.json": try encoder.encode(HooksFile(hooks: ClaudeHooks.byEvent(adding: extraHooks))),
      Self.skillPath(app.toolName): Data(skill.utf8),
    ]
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
