import ClaudeMortise
import Foundation

nonisolated enum TallyFile {
  static var folder: URL {
    URL.applicationSupportDirectory.appending(path: MortiseApp.host.slug, directoryHint: .isDirectory)
  }

  static var url: URL {
    folder.appending(path: "count", directoryHint: .notDirectory)
  }

  static func read() -> Int {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }

    return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
  }

  static func write(_ count: Int) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try String(count).write(to: url, atomically: true, encoding: .utf8)
  }
}

nonisolated enum TallyChange: Equatable {
  case add(Int)
  case reset

  init?(url: URL) {
    guard url.scheme == MortiseApp.host.toolName else { return nil }

    switch url.host() {
    case "add":
      let amount = URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first { $0.name == "amount" }?.value
        .flatMap(Int.init)
      guard let amount else { return nil }

      self = .add(amount)

    case "reset":
      self = .reset

    default:
      return nil
    }
  }

  var deeplink: String {
    let scheme = MortiseApp.host.toolName
    switch self {
    case .add(let amount): return "\(scheme)://add?amount=\(amount)"
    case .reset: return "\(scheme)://reset"
    }
  }

  func applied(to count: Int) -> Int {
    switch self {
    case .add(let amount): count + amount
    case .reset: 0
    }
  }
}
