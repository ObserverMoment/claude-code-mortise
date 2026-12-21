import Foundation

nonisolated extension MortiseApp {
  static let pluginDirectoriesVariable = "CLAUDE_CODE_PLUGIN_DIRS"

  public func tabEnvironment(
    socketPath: String?,
    loadsPlugin: Bool = true,
    inheriting inherited: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    var environment = ["ZMX_DIR": ZmxSocketBudget.socketDir(env: inherited)]

    if let socketPath {
      environment[socketPathVariable] = socketPath
    }

    if let toolDirectory {
      environment["PATH"] = Self.prepending(toolDirectory, to: inherited["PATH"])
    }

    if loadsPlugin {
      environment[Self.pluginDirectoriesVariable] = pluginDirectory.path(percentEncoded: false)
    }

    return environment
  }

  public func headlessSessionEnvironment(socketPath: String?) -> [String: String] {
    var environment = [Self.pluginDirectoriesVariable: headlessPluginDirectory.path(percentEncoded: false)]

    if let socketPath {
      environment[socketPathVariable] = socketPath
    }

    return environment
  }

  private static func prepending(_ directory: URL, to searchPath: String?) -> String {
    var path = directory.path(percentEncoded: false)
    if path.hasSuffix("/") { path.removeLast() }

    guard let searchPath, !searchPath.isEmpty else { return path }

    return "\(path):\(searchPath)"
  }
}
