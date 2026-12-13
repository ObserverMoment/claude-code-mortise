import Darwin

public nonisolated enum AppSocketContract {
  public static let maxMessageSize = 262_144
  public static let deeplinkKey = "deeplink"
  public static let queryKey = "query"
  public static let succeededKey = "ok"
  public static let errorKey = "error"
  public static let dataKey = "data"
  public static let createdIDKey = "id"

  static let socketFilePrefix = "pid-"

  public enum DirectoryTrust: Equatable, Sendable {
    case trusted
    case needsTightening
    case untrusted
  }

  public static func socketFileName(pid: pid_t) -> String {
    socketFilePrefix + String(pid)
  }

  public static func pid(fromSocketFileName fileName: String) -> pid_t? {
    guard fileName.hasPrefix(socketFilePrefix),
      let pid = pid_t(fileName.dropFirst(socketFilePrefix.count)),
      pid > 0
    else { return nil }

    return pid
  }

  public static func directoryTrust(mode: mode_t, owner: uid_t, uid: uid_t) -> DirectoryTrust {
    guard mode & S_IFMT == S_IFDIR, owner == uid else { return .untrusted }

    return mode & 0o077 == 0 ? .trusted : .needsTightening
  }
}
