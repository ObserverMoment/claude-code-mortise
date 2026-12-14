import AppKit
import ClaudeMortise
import GhosttyKit

final class GhosttyRuntime {
  private static let logger = MortiseLogger("Ghostty")

  static let shared = GhosttyRuntime()

  private static var liveSurfaceBits: Set<UInt> = []
  private static var isProcessPrepared = false
  private static var configFile: URL?
  private static var fontSize: Double?
  private static var isAppCreated = false

  nonisolated final class SurfaceReference: Hashable {
    let surface: ghostty_surface_t

    init(_ surface: ghostty_surface_t) {
      self.surface = surface
    }

    static func == (lhs: SurfaceReference, rhs: SurfaceReference) -> Bool {
      lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(ObjectIdentifier(self))
    }
  }

  private var config: ghostty_config_t?
  private(set) var app: ghostty_app_t?
  private var observers: [NSObjectProtocol] = []
  private var surfaceRefs: Set<SurfaceReference> = []
  private var lastColorScheme: ghostty_color_scheme_e?

  private init() {
    Self.prepareProcess(configFile: nil)

    guard let config = Self.loadConfig() else {
      preconditionFailure("ghostty_config_new failed")
    }

    self.config = config

    var runtimeConfig = ghostty_runtime_config_s(
      userdata: Unmanaged.passUnretained(self).toOpaque(),
      supports_selection_clipboard: true,
      wakeup_cb: { @Sendable userdata in
        GhosttyRuntime.wakeupCallback(userdata)
      },
      action_cb: { @Sendable app, target, action in
        GhosttyRuntime.actionCallback(app, target, action)
      },
      read_clipboard_cb: { @Sendable userdata, location, state, mimes, mimeCount, listsAvailable in
        let requestedMimes = GhosttyRuntime.strings(mimes, count: mimeCount)
        return GhosttyRuntime.readClipboardCallback(
          userdata, location, state, requestedMimes, listsAvailable)
      },
      confirm_read_clipboard_cb: { @Sendable userdata, confirmation, state, request in
        GhosttyRuntime.confirmReadClipboardCallback(userdata, confirmation, state, request)
      },
      write_clipboard_cb: { @Sendable userdata, location, content, len, confirm in
        GhosttyRuntime.writeClipboardCallback(userdata, location, content, len, confirm)
      },
      close_surface_cb: { @Sendable userdata, _ in
        GhosttyRuntime.closeSurfaceCallback(userdata)
      }
    )

    guard let app = ghostty_app_new(&runtimeConfig, config) else {
      preconditionFailure("ghostty_app_new failed")
    }

    self.app = app
    Self.isAppCreated = true

    let center = NotificationCenter.default
    observers.append(
      center.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) {
        [weak self] _ in
        MainActor.assumeIsolated { self?.setAppFocus(true) }
      })
    observers.append(
      center.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
      ) {
        [weak self] _ in
        MainActor.assumeIsolated { self?.setAppFocus(false) }
      })
    observers.append(
      center.addObserver(
        forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let app = self?.app else { return }

          ghostty_app_keyboard_changed(app)
        }
      })

    setColorScheme(NSApp.effectiveAppearance)
  }

  // setenv and unsetenv are unsafe while other threads spawn processes, so the app runs this at launch.
  static func prepareProcess(configFile: URL?) {
    guard !isProcessPrepared else { return }

    self.configFile = configFile
    isProcessPrepared = true

    MortiseResources.exportGhosttyResourcesDirectory()

    let outerSession = OuterSession.variableNames(in: ProcessInfo.processInfo.environment)
    for name in outerSession {
      unsetenv(name)
    }

    let executable = CommandLine.arguments.first ?? MortiseApp.host.toolName
    var argv: [UnsafeMutablePointer<CChar>?] = [strdup(executable), nil]
    let initialised = argv.withUnsafeMutableBufferPointer { buffer in
      ghostty_init(1, buffer.baseAddress) == GHOSTTY_SUCCESS
    }
    guard initialised else { preconditionFailure("ghostty_init failed") }
  }

  static func setFontSize(points: Double) {
    guard points != fontSize else { return }

    fontSize = points
    guard isAppCreated else { return }

    shared.reloadConfig()
  }

  static func performBindingAction(_ action: String, on surface: ghostty_surface_t) {
    _ = action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
  }

  func setAppFocus(_ focused: Bool) {
    if let app {
      ghostty_app_set_focus(app, focused)
    }
  }

  func tick() {
    if let app {
      ghostty_app_tick(app)
    }
  }

  func setColorScheme(_ appearance: NSAppearance) {
    guard let app else { return }

    let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let scheme = isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
    guard scheme != lastColorScheme else { return }

    lastColorScheme = scheme
    ghostty_app_set_color_scheme(app, scheme)
    for ref in surfaceRefs {
      ghostty_surface_set_color_scheme(ref.surface, scheme)
    }
  }

  func registerSurface(_ surface: ghostty_surface_t) -> SurfaceReference {
    let ref = SurfaceReference(surface)
    surfaceRefs.insert(ref)
    Self.liveSurfaceBits.insert(UInt(bitPattern: surface))

    if let lastColorScheme {
      ghostty_surface_set_color_scheme(surface, lastColorScheme)
    }

    return ref
  }

  func unregisterSurface(_ ref: SurfaceReference) {
    surfaceRefs.remove(ref)
    Self.liveSurfaceBits.remove(UInt(bitPattern: ref.surface))
  }

  func scrollbarAppearanceName() -> NSAppearance.Name {
    lastColorScheme == GHOSTTY_COLOR_SCHEME_DARK ? .darkAqua : .aqua
  }

  private static func runtime(from userdata: UnsafeMutableRawPointer?) -> GhosttyRuntime? {
    guard let userdata else { return nil }

    return Unmanaged<GhosttyRuntime>.fromOpaque(userdata).takeUnretainedValue()
  }

  private static func runtime(fromApp app: ghostty_app_t) -> GhosttyRuntime? {
    guard let userdata = ghostty_app_userdata(app) else { return nil }

    return runtime(from: userdata)
  }

  private static func surfaceBridge(fromUserdata userdata: UnsafeMutableRawPointer?)
    -> GhosttySurfaceBridge?
  {
    guard let userdata else { return nil }

    return Unmanaged<GhosttySurfaceBridge>.fromOpaque(userdata).takeUnretainedValue()
  }

  private static func surfaceBridge(fromSurface surface: ghostty_surface_t?)
    -> GhosttySurfaceBridge?
  {
    guard let surface, let userdata = ghostty_surface_userdata(surface) else { return nil }

    return Unmanaged<GhosttySurfaceBridge>.fromOpaque(userdata).takeUnretainedValue()
  }

  private nonisolated static func wakeupCallback(_ userdata: UnsafeMutableRawPointer?) {
    let userdataBits = userdata.map { UInt(bitPattern: $0) }
    onMain { wakeup(userdataBits: userdataBits) }
  }

  private nonisolated static func actionCallback(
    _ app: ghostty_app_t?,
    _ target: ghostty_target_s,
    _ action: ghostty_action_s
  ) -> Bool {
    guard let app else { return false }

    let appBits = UInt(bitPattern: app)
    if Thread.isMainThread {
      return MainActor.assumeIsolated {
        handleAction(appBits: appBits, target: target, action: action)
      }
    }

    let surfaceBits =
      target.tag == GHOSTTY_TARGET_SURFACE
      ? target.target.surface.map { UInt(bitPattern: $0) }
      : nil

    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        if let surfaceBits, !liveSurfaceBits.contains(surfaceBits) { return }
        _ = handleAction(appBits: appBits, target: target, action: action)
      }
    }
    return false
  }

  private nonisolated static func readClipboardCallback(
    _ userdata: UnsafeMutableRawPointer?,
    _ location: ghostty_clipboard_e,
    _ state: UnsafeMutableRawPointer?,
    _ requestedMimes: [String],
    _ listsAvailable: Bool
  ) -> ghostty_clipboard_read_result_e {
    let userdataBits = userdata.map { UInt(bitPattern: $0) }
    let stateBits = state.map { UInt(bitPattern: $0) }
    let read = {
      MainActor.assumeIsolated {
        readClipboard(
          userdataBits: userdataBits,
          location: location,
          stateBits: stateBits,
          mimes: requestedMimes,
          listsAvailable: listsAvailable
        )
      }
    }

    return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
  }

  private nonisolated static func confirmReadClipboardCallback(
    _ userdata: UnsafeMutableRawPointer?,
    _ confirmation: UnsafePointer<ghostty_clipboard_confirm_s>?,
    _ state: UnsafeMutableRawPointer?,
    _ request: ghostty_clipboard_request_e
  ) {
    let userdataBits = userdata.map { UInt(bitPattern: $0) }
    let stateBits = state.map { UInt(bitPattern: $0) }
    let payload = confirmation.map(\.pointee).map { confirm in
      (
        items: clipboardItems(confirm.contents, count: confirm.contents_len),
        available: strings(confirm.available, count: confirm.available_len)
      )
    }

    onMain {
      confirmReadClipboard(
        userdataBits: userdataBits, payload: payload, stateBits: stateBits, request: request)
    }
  }

  private nonisolated static func writeClipboardCallback(
    _ userdata: UnsafeMutableRawPointer?,
    _ location: ghostty_clipboard_e,
    _ content: UnsafePointer<ghostty_clipboard_content_s>?,
    _ len: Int,
    _ confirm: Bool
  ) {
    let userdataBits = userdata.map { UInt(bitPattern: $0) }
    let items = clipboardItems(content, count: len)
    guard !items.isEmpty else { return }

    onMain {
      writeClipboard(userdataBits: userdataBits, location: location, items: items, confirm: confirm)
    }
  }

  private nonisolated static func closeSurfaceCallback(_ userdata: UnsafeMutableRawPointer?) {
    let userdataBits = userdata.map { UInt(bitPattern: $0) }
    onMain { closeSurface(userdataBits: userdataBits) }
  }

  private nonisolated static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { MainActor.assumeIsolated(work) }
      return
    }

    MainActor.assumeIsolated(work)
  }

  nonisolated static func strings(_ pointers: UnsafePointer<UnsafePointer<CChar>?>?, count: Int)
    -> [String]
  {
    guard let pointers else { return [] }

    return UnsafeBufferPointer(start: pointers, count: count).compactMap { pointer in
      pointer.map { String(cString: $0) }
    }
  }

  nonisolated static func clipboardItems(
    _ contents: UnsafePointer<ghostty_clipboard_content_s>?,
    count: Int
  ) -> [ClipboardItem] {
    guard let contents else { return [] }

    return UnsafeBufferPointer(start: contents, count: count).compactMap {
      content -> ClipboardItem? in
      guard let mime = content.mime else { return nil }

      let data = content.data.map { Data(bytes: $0, count: content.len) } ?? Data()
      return ClipboardItem(mime: String(cString: mime), data: data)
    }
  }

  private static func wakeup(userdataBits: UInt?) {
    let userdata = userdataBits.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }
    runtime(from: userdata)?.tick()
  }

  private static func handleAction(
    appBits: UInt, target: ghostty_target_s, action: ghostty_action_s
  ) -> Bool {
    guard let app = ghostty_app_t(bitPattern: appBits) else { return false }

    if action.tag == GHOSTTY_ACTION_CONFIG_CHANGE, target.tag == GHOSTTY_TARGET_APP,
      let runtime = runtime(fromApp: app),
      let clone = ghostty_config_clone(action.action.config_change.config)
    {
      runtime.setConfig(clone)
    }

    if action.tag == GHOSTTY_ACTION_RELOAD_CONFIG {
      runtime(fromApp: app)?.reapplyConfig(to: target, app: app)
      return true
    }

    guard target.tag == GHOSTTY_TARGET_SURFACE,
      let surface = target.target.surface,
      let bridge = surfaceBridge(fromSurface: surface)
    else { return false }

    return bridge.handleAction(action)
  }

  private static func readClipboard(
    userdataBits: UInt?,
    location: ghostty_clipboard_e,
    stateBits: UInt?,
    mimes: [String],
    listsAvailable: Bool
  ) -> ghostty_clipboard_read_result_e {
    let userdata = userdataBits.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }
    let state = stateBits.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }

    guard let surface = surfaceBridge(fromUserdata: userdata)?.surface,
      let pasteboard = NSPasteboard.ghostty(location)
    else {
      return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
    }

    let items = NSPasteboard.ghosttyUniqueMimes(mimes).compactMap { mime in
      pasteboard.ghosttyData(forMime: mime).map { ClipboardItem(mime: mime, data: $0) }
    }
    guard !items.isEmpty || listsAvailable else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }

    let available = listsAvailable ? pasteboard.ghosttyAvailableMimes() : []
    completeClipboardRequest(surface, items: items, available: available, state: state)
    return GHOSTTY_CLIPBOARD_READ_STARTED
  }

  private static func confirmReadClipboard(
    userdataBits: UInt?,
    payload: (items: [ClipboardItem], available: [String])?,
    stateBits: UInt?,
    request: ghostty_clipboard_request_e
  ) {
    let userdata = userdataBits.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }
    let state = stateBits.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }

    guard let bridge = surfaceBridge(fromUserdata: userdata), let requestingSurface = bridge.surface
    else {
      return
    }

    guard let payload, let confirmation = ClipboardConfirmation(request),
      let surfaceView = bridge.surfaceView
    else {
      ghostty_surface_deny_clipboard_request(requestingSurface, state)
      return
    }

    surfaceView.requestConfirmation(
      title: confirmation.title,
      message: confirmation.message,
      detail: confirmation.detail(for: payload.items),
      confirmTitle: confirmation.confirmTitle
    ) { [weak bridge] approved in
      guard let bridge, let surface = bridge.surface, surface == requestingSurface else { return }

      guard approved else {
        ghostty_surface_deny_clipboard_request(surface, state)
        return
      }

      completeClipboardRequest(
        surface, items: payload.items, available: payload.available, state: state, confirmed: true)
    }
  }

  private static func completeClipboardRequest(
    _ surface: ghostty_surface_t,
    items: [ClipboardItem],
    available: [String],
    state: UnsafeMutableRawPointer?,
    confirmed: Bool = false
  ) {
    var cStrings: [UnsafeMutablePointer<CChar>] = []
    var buffers: [UnsafeMutableRawPointer] = []
    defer {
      cStrings.forEach { free($0) }
      buffers.forEach { $0.deallocate() }
    }

    var contents: [ghostty_clipboard_content_s] = []
    for item in items {
      guard let mime = strdup(item.mime) else { continue }

      let buffer = UnsafeMutableRawPointer.allocate(
        byteCount: max(item.data.count, 1), alignment: 1)
      item.data.copyBytes(to: UnsafeMutableRawBufferPointer(start: buffer, count: item.data.count))

      cStrings.append(mime)
      buffers.append(buffer)
      contents.append(
        ghostty_clipboard_content_s(
          mime: mime, data: buffer.assumingMemoryBound(to: CChar.self), len: item.data.count)
      )
    }

    let availableMimes = available.compactMap { strdup($0) }
    cStrings += availableMimes
    let availablePointers: [UnsafePointer<CChar>?] = availableMimes.map { UnsafePointer($0) }

    contents.withUnsafeBufferPointer { contentsBuffer in
      availablePointers.withUnsafeBufferPointer { availableBuffer in
        var complete = ghostty_clipboard_complete_s(
          contents: contentsBuffer.baseAddress,
          contents_len: contentsBuffer.count,
          available: availableBuffer.baseAddress,
          available_len: availableBuffer.count,
          confirmed: confirmed,
          remember: false
        )
        ghostty_surface_complete_clipboard_request(surface, &complete, state)
      }
    }
  }

  private static func writeClipboard(
    userdataBits: UInt?,
    location: ghostty_clipboard_e,
    items: [ClipboardItem],
    confirm: Bool
  ) {
    guard confirm else {
      NSPasteboard.ghostty(location)?.ghosttySet(items)
      return
    }

    let userdata = userdataBits.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }
    guard let surfaceView = surfaceBridge(fromUserdata: userdata)?.surfaceView else { return }

    let confirmation = ClipboardConfirmation.programWrite
    surfaceView.requestConfirmation(
      title: confirmation.title,
      message: confirmation.message,
      detail: confirmation.detail(for: items),
      confirmTitle: confirmation.confirmTitle
    ) { approved in
      guard approved else { return }

      NSPasteboard.ghostty(location)?.ghosttySet(items)
    }
  }

  private static func closeSurface(userdataBits: UInt?) {
    let userdata = userdataBits.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }
    surfaceBridge(fromUserdata: userdata)?.closeSurface()
  }

  // Ghostty re-resolves a conditional theme only when the embedder applies the config again.
  private func reapplyConfig(to target: ghostty_target_s, app: ghostty_app_t) {
    guard let config, let clone = ghostty_config_clone(config) else { return }

    switch target.tag {
    case GHOSTTY_TARGET_APP:
      ghostty_app_update_config(app, clone)

    case GHOSTTY_TARGET_SURFACE:
      if let surface = target.target.surface { ghostty_surface_update_config(surface, clone) }

    default:
      break
    }

    ghostty_config_free(clone)
  }

  private func reloadConfig() {
    guard let app, let config = Self.loadConfig() else { return }

    let appTarget = ghostty_target_s(tag: GHOSTTY_TARGET_APP, target: ghostty_target_u())
    setConfig(config)
    reapplyConfig(to: appTarget, app: app)

    // A config change keeps a size set by hand, so each open terminal resets to the new one.
    for ref in surfaceRefs {
      Self.performBindingAction("reset_font_size", on: ref.surface)
    }
  }

  private func setConfig(_ config: ghostty_config_t) {
    if let existing = self.config {
      ghostty_config_free(existing)
    }

    self.config = config
  }

  nonisolated struct ClipboardItem: Equatable, Sendable {
    let mime: String
    let data: Data

    var isPlainText: Bool {
      mime.prefix { $0 != ";" }.lowercased() == "text/plain"
    }
  }

  enum ClipboardConfirmation: Equatable {
    case paste
    case programRead
    case programWrite

    static let previewLimit = 500
    static let otherItemLimit = 5

    init?(_ request: ghostty_clipboard_request_e) {
      switch request {
      case GHOSTTY_CLIPBOARD_REQUEST_PASTE:
        self = .paste
      case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ, GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ:
        self = .programRead
      case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE, GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE:
        self = .programWrite
      default:
        return nil
      }
    }

    var title: String {
      switch self {
      case .paste: "Paste text that may run commands?"
      case .programRead: "Allow a program to read your clipboard?"
      case .programWrite: "Allow a program to set your clipboard?"
      }
    }

    var message: String {
      switch self {
      case .paste:
        "This text contains line breaks or control sequences, so pasting it can run commands."
      case .programRead:
        "A program in this terminal asked for your clipboard contents."
      case .programWrite:
        "A program in this terminal asked to replace your clipboard contents."
      }
    }

    var confirmTitle: String {
      switch self {
      case .paste: "Paste"
      case .programRead, .programWrite: "Allow"
      }
    }

    var emptyDetail: String {
      switch self {
      case .paste: "Nothing to paste."
      case .programRead: "Only a list of the kinds of content on your clipboard."
      case .programWrite: "Nothing, so your clipboard will be emptied."
      }
    }

    func detail(for items: [ClipboardItem]) -> String {
      let shownItems = self == .programWrite ? NSPasteboard.ghosttyWrites(items).map(\.item) : items
      guard !shownItems.isEmpty else { return emptyDetail }

      let textItems = shownItems.filter(\.isPlainText)
      let otherItems = shownItems.filter { !$0.isPlainText }

      let listedItems = textItems + otherItems.prefix(Self.otherItemLimit)
      let hiddenCount = max(otherItems.count - Self.otherItemLimit, 0)
      let hiddenLine = hiddenCount > 0 ? ["and \(hiddenCount) more items"] : []
      return (listedItems.map(Self.preview(of:)) + hiddenLine).joined(separator: "\n\n")
    }

    static func preview(of item: ClipboardItem) -> String {
      let summary = "\(item.mime) (\(item.data.count) bytes)"
      guard item.isPlainText else { return summary }
      guard let text = String(bytes: item.data, encoding: .utf8) else {
        return "\(summary), not valid UTF-8 text"
      }

      return text.count > previewLimit ? String(text.prefix(previewLimit)) + "…" : text
    }
  }

  private static func loadConfig() -> ghostty_config_t? {
    guard let config = ghostty_config_new() else {
      logger.error("ghostty_config_new returned nil")
      return nil
    }

    if let configFile {
      load(configFile, into: config)
    }

    if let fontSize, let fontSizeFile = writeFontSizeFile(points: fontSize) {
      load(fontSizeFile, into: config)
    }

    ghostty_config_finalize(config)
    logDiagnostics(of: config)
    return config
  }

  private static func load(_ file: URL, into config: ghostty_config_t) {
    file.path(percentEncoded: false).withCString { ghostty_config_load_file(config, $0) }
  }

  // Ghostty's embedding API reads settings only from files.
  private static func writeFontSizeFile(points: Double) -> URL? {
    let processID = ProcessInfo.processInfo.processIdentifier
    let file = URL.temporaryDirectory.appending(path: "claude-mortise-\(processID)-font-size.conf")

    do {
      try "font-size = \(points)\n".write(to: file, atomically: true, encoding: .utf8)
      return file
    } catch {
      logger.error("Could not write the terminal font size: \(error)")
      return nil
    }
  }

  private static func logDiagnostics(of config: ghostty_config_t) {
    for index in 0..<ghostty_config_diagnostics_count(config) {
      guard let message = ghostty_config_get_diagnostic(config, index).message else { continue }

      logger.error("Ghostty config diagnostic: \(String(cString: message))")
    }
  }
}
