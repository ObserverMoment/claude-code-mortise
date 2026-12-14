import AppKit
import GhosttyKit

final class GhosttySurfaceBridge {
  var surface: ghostty_surface_t?
  weak var surfaceView: GhosttySurfaceView?
  var onClose: (() -> Void)?
  private(set) var keySequenceActive = false
  private(set) var keyTableDepth = 0

  func handleAction(_ action: ghostty_action_s) -> Bool {
    switch action.tag {
    case GHOSTTY_ACTION_UNDO:
      return NSApp.sendAction(#selector(UndoManager.undo), to: nil, from: nil)

    case GHOSTTY_ACTION_REDO:
      return NSApp.sendAction(#selector(UndoManager.redo), to: nil, from: nil)

    case GHOSTTY_ACTION_MOUSE_SHAPE:
      surfaceView?.setMouseShape(action.action.mouse_shape)
      return true

    case GHOSTTY_ACTION_MOUSE_VISIBILITY:
      NSCursor.setHiddenUntilMouseMoves(action.action.mouse_visibility != GHOSTTY_MOUSE_VISIBLE)
      return true

    case GHOSTTY_ACTION_OPEN_URL:
      let openURL = action.action.open_url
      let url = Self.string(from: openURL.url, length: Int(openURL.len))
      guard let request = GhosttyOpenURLRequest(urlString: url) else { return false }

      open(request)
      return true

    case GHOSTTY_ACTION_SCROLLBAR:
      surfaceView?.updateScrollbar(action.action.scrollbar)
      return true

    case GHOSTTY_ACTION_CELL_SIZE:
      surfaceView?.updateCellSize(
        width: action.action.cell_size.width, height: action.action.cell_size.height)
      return true

    case GHOSTTY_ACTION_KEY_SEQUENCE:
      keySequenceActive = action.action.key_sequence.active
      return true

    case GHOSTTY_ACTION_KEY_TABLE:
      trackKeyTable(action.action.key_table.tag)
      return true

    case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
      onClose?()
      return true

    case GHOSTTY_ACTION_SECURE_INPUT:
      setSecureInput(action.action.secure_input)
      return true

    default:
      return false
    }
  }

  func closeSurface() {
    onClose?()
  }

  private func trackKeyTable(_ change: ghostty_action_key_table_tag_e) {
    switch change {
    case GHOSTTY_KEY_TABLE_ACTIVATE: keyTableDepth += 1
    case GHOSTTY_KEY_TABLE_DEACTIVATE: keyTableDepth = max(keyTableDepth - 1, 0)
    default: keyTableDepth = 0
    }
  }

  private func setSecureInput(_ change: ghostty_action_secure_input_e) {
    guard let surfaceView else { return }

    switch change {
    case GHOSTTY_SECURE_INPUT_ON: surfaceView.passwordInput = true
    case GHOSTTY_SECURE_INPUT_OFF: surfaceView.passwordInput = false
    case GHOSTTY_SECURE_INPUT_TOGGLE: surfaceView.passwordInput.toggle()
    default: break
    }
  }

  private func open(_ request: GhosttyOpenURLRequest) {
    let url = request.url
    guard GhosttyOpenURLRequest.requiresConfirmation(url: url, fileTraits: .read(url)) else {
      NSWorkspace.shared.open(url)
      return
    }

    surfaceView?.requestConfirmation(
      title: "Open this link?",
      message: "A program in this terminal asked to open:",
      detail: request.displayTarget,
      confirmTitle: "Open"
    ) { approved in
      guard approved else { return }

      NSWorkspace.shared.open(url)
    }
  }

  private static func string(from pointer: UnsafePointer<CChar>?, length: Int) -> String? {
    guard let pointer, length > 0 else { return nil }

    return String(data: Data(bytes: pointer, count: length), encoding: .utf8)
  }
}

nonisolated struct GhosttyOpenURLRequest: Equatable {
  static let directSchemes: Set<String> = ["http", "https", "mailto"]

  static let launchableExtensions: Set<String> = [
    "app", "applescript", "bash", "command", "dmg", "fileloc", "inetloc", "jar", "mobileconfig",
    "mpkg", "pkg", "prefpane", "scpt", "scptd", "sh", "terminal", "tool", "webloc", "workflow",
    "zsh",
  ]

  let url: URL

  var displayTarget: String {
    url.isFileURL ? url.path(percentEncoded: false) : url.absoluteString
  }

  init(url: URL) {
    self.url = url
  }

  init?(urlString: String?) {
    guard let trimmed = urlString?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else {
      return nil
    }

    if let candidate = URL(string: trimmed), candidate.scheme != nil {
      self.init(url: candidate)
    } else {
      let expanded = NSString(string: trimmed).expandingTildeInPath
      self.init(url: URL(filePath: expanded).standardizedFileURL)
    }
  }

  static func requiresConfirmation(url: URL, fileTraits: FileTraits) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return true }

    if directSchemes.contains(scheme) { return false }
    guard scheme == "file" else { return true }

    if fileTraits.isPackage || fileTraits.isExecutableFile || fileTraits.isAlias { return true }
    return [url.pathExtension, fileTraits.resolvedPathExtension ?? ""]
      .contains { launchableExtensions.contains($0.lowercased()) }
  }

  struct FileTraits: Equatable {
    var isPackage = false
    var isExecutableFile = false
    var isAlias = false
    var resolvedPathExtension: String?

    static let none = FileTraits()

    static func read(_ url: URL) -> FileTraits {
      guard url.isFileURL else { return .none }

      let resolved = url.resolvingSymlinksInPath()
      let target = try? resolved.resourceValues(forKeys: [
        .isPackageKey, .isRegularFileKey, .isExecutableKey,
      ])
      let link = try? url.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey])
      return FileTraits(
        isPackage: target?.isPackage ?? false,
        isExecutableFile: (target?.isRegularFile ?? false) && (target?.isExecutable ?? false),
        isAlias: (link?.isAliasFile ?? false) && !(link?.isSymbolicLink ?? false),
        resolvedPathExtension: resolved.pathExtension
      )
    }
  }
}
