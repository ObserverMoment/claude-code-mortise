import Darwin
import Foundation

public nonisolated struct MortiseApp: Sendable, Equatable {
  // Keeps a `<slug>-<32 hex>` zmx socket inside macOS's 104-byte socket path under the default TMPDIR.
  static let maxSlugLength = 12
  public static let host = MortiseApp(bundle: hostBundle)

  public let name: String
  public let toolName: String
  public let bundleURL: URL?

  public init(name: String, toolName: String, bundleURL: URL? = nil) {
    self.name = name
    self.toolName = toolName
    self.bundleURL = bundleURL
  }

  public init(bundle: Bundle) {
    self.init(
      name: bundle.infoDictionary?["CFBundleName"] as? String ?? "",
      toolName: (bundle.infoDictionary?["CFBundleExecutable"] as? String ?? "").lowercased(),
      bundleURL: bundle.bundleURL
    )
  }

  public var slug: String { Self.slug(of: name) }

  public var zmxSessionPrefix: String { slug + "-" }

  public var socketDirectory: String { "/tmp/\(slug)-\(getuid())" }

  public var socketPathVariable: String { toolName.uppercased().replacing("-", with: "_") + "_SOCKET_PATH" }

  public var toolDirectory: URL? {
    bundleURL?.appending(path: "Contents/Resources/bin", directoryHint: .isDirectory)
  }

  public var supportDirectory: URL {
    URL.applicationSupportDirectory.appending(path: slug, directoryHint: .isDirectory)
  }

  public var pluginDirectory: URL {
    supportDirectory.appending(path: "claude-plugin", directoryHint: .isDirectory)
  }

  public var headlessPluginDirectory: URL {
    supportDirectory.appending(path: "claude-plugin-headless", directoryHint: .isDirectory)
  }

  static func slug(of name: String) -> String {
    let words = name.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
    let capped = String(words.joined(separator: "-").prefix(maxSlugLength))
    let slug = capped.hasSuffix("-") ? String(capped.dropLast()) : capped
    return slug.isEmpty ? "app" : slug
  }

  public static var isRunningAsTool: Bool {
    guard let executableURL else { return false }

    var info = stat()
    return lstat(executableURL.path(percentEncoded: false), &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
  }

  // Run through a link, Bundle.main may not be the app, and in the sandbox reading its bundleURL crashes.
  static var hostBundle: Bundle {
    let isMainBundleTheApp = Bundle.main.bundleIdentifier != nil
    guard !isMainBundleTheApp, let executable = executableURL?.resolvingSymlinksInPath() else { return .main }

    let macOSFolder = executable.deletingLastPathComponent()
    let contentsFolder = macOSFolder.deletingLastPathComponent()
    let appURL = contentsFolder.deletingLastPathComponent()
    guard appURL.pathExtension == "app", let bundle = Bundle(url: appURL) else { return .main }

    return bundle
  }

  private static var executableURL: URL? {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }

    let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    return URL(filePath: path)
  }
}
