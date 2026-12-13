import ClaudeMortise
import Foundation

nonisolated enum TallyFile {
  static var folder: URL {
    URL.applicationSupportDirectory.appending(path: MortiseApp.host.slug, directoryHint: .isDirectory)
  }

  static var url: URL {
    folder.appending(path: "count", directoryHint: .notDirectory)
  }

  static func makeFolder() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  static func read() -> Int {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }

    return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
  }

  static func write(_ count: Int) throws {
    try makeFolder()
    try String(count).write(to: url, atomically: true, encoding: .utf8)
  }
}
