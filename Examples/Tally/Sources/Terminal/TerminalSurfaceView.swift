import AppKit
import GhosttyKit

@MainActor
final class TerminalSurfaceView: NSView {
  private var surface: ghostty_surface_t?

  init(session: TerminalSession) {
    super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    surface = Self.makeSurface(for: session, in: self)
    session.surfaceStarted()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  isolated deinit {
    if let surface { ghostty_surface_free(surface) }
  }

  override var acceptsFirstResponder: Bool { true }

  override func becomeFirstResponder() -> Bool {
    if let surface { ghostty_surface_set_focus(surface, true) }
    return true
  }

  override func resignFirstResponder() -> Bool {
    if let surface { ghostty_surface_set_focus(surface, false) }
    return true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    window?.makeFirstResponder(self)
    syncSize()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    syncSize()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    syncSize()
  }

  override func keyDown(with event: NSEvent) {
    send(event, action: event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS)
  }

  override func keyUp(with event: NSEvent) {
    send(event, action: GHOSTTY_ACTION_RELEASE)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard window?.firstResponder === self, event.type == .keyDown else { return false }

    if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "v" {
      paste()
      return true
    }

    // Ghostty binds Command-Q, W and N itself, so the app's menu must see them first.
    if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }

    return send(event, action: GHOSTTY_ACTION_PRESS)
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    sendMouse(event, state: GHOSTTY_MOUSE_PRESS)
  }

  override func mouseUp(with event: NSEvent) {
    sendMouse(event, state: GHOSTTY_MOUSE_RELEASE)
  }

  override func mouseDragged(with event: NSEvent) {
    sendMousePosition(event)
  }

  override func scrollWheel(with event: NSEvent) {
    guard let surface else { return }

    let precision: ghostty_input_scroll_mods_t = event.hasPreciseScrollingDeltas ? 1 : 0
    ghostty_surface_mouse_scroll(surface, event.scrollingDeltaX, event.scrollingDeltaY, precision)
  }

  private func syncSize() {
    guard let surface else { return }

    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    layer?.contentsScale = scale
    ghostty_surface_set_content_scale(surface, scale, scale)

    let pixels = convertToBacking(bounds.size)
    ghostty_surface_set_size(surface, UInt32(max(pixels.width, 1)), UInt32(max(pixels.height, 1)))
  }

  @discardableResult
  private func send(_ event: NSEvent, action: ghostty_input_action_e) -> Bool {
    guard let surface else { return false }

    var key = ghostty_input_key_s()
    key.action = action
    key.mods = Self.mods(event.modifierFlags)
    key.consumed_mods = Self.mods(event.modifierFlags.subtracting([.control, .command]))
    key.keycode = UInt32(event.keyCode)
    key.unshifted_codepoint = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0

    guard action != GHOSTTY_ACTION_RELEASE, let text = Self.typedText(event) else {
      return ghostty_surface_key(surface, key)
    }

    return text.withCString { pointer in
      key.text = pointer
      return ghostty_surface_key(surface, key)
    }
  }

  private func sendMouse(_ event: NSEvent, state: ghostty_input_mouse_state_e) {
    guard let surface else { return }

    sendMousePosition(event)
    _ = ghostty_surface_mouse_button(surface, state, GHOSTTY_MOUSE_LEFT, Self.mods(event.modifierFlags))
  }

  private func sendMousePosition(_ event: NSEvent) {
    guard let surface else { return }

    let point = convert(event.locationInWindow, from: nil)
    ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, Self.mods(event.modifierFlags))
  }

  private func paste() {
    guard let surface, let text = NSPasteboard.general.string(forType: .string) else { return }

    text.withCString { ghostty_surface_paste_text(surface, $0, UInt(text.utf8.count)) }
  }

  // Ghostty encodes control keys and the function keys (Apple's private-use characters) from the keycode instead.
  private static func typedText(_ event: NSEvent) -> String? {
    guard let characters = event.characters, let first = characters.unicodeScalars.first else { return nil }

    if first.value < 0x20 {
      return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
    }

    return (0xF700...0xF8FF).contains(first.value) ? nil : characters
  }

  private static func mods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    var mods = GHOSTTY_MODS_NONE.rawValue
    if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
    if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
    if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
    if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
    if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }
    return ghostty_input_mods_e(mods)
  }

  private static func makeSurface(for session: TerminalSession, in view: NSView) -> ghostty_surface_t? {
    var config = ghostty_surface_config_new()
    config.platform_tag = GHOSTTY_PLATFORM_MACOS
    config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(view).toOpaque()))
    config.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
    config.context = GHOSTTY_SURFACE_CONTEXT_WINDOW

    let strings = CStrings()
    defer { strings.free() }

    config.working_directory = strings.make(session.workingDirectory)
    config.command = strings.makeOptional(session.command)
    config.initial_input = strings.makeOptional(session.takeInitialInput())

    var environment = session.environment.map { ghostty_env_var_s(key: strings.make($0.key), value: strings.make($0.value)) }
    let wrapper: [UnsafePointer<CChar>?] = session.commandWrapper.map { strings.make($0) }

    return environment.withUnsafeMutableBufferPointer { environment in
      config.env_vars = environment.baseAddress
      config.env_var_count = environment.count

      return wrapper.withUnsafeBufferPointer { wrapper in
        config.command_wrapper = wrapper.isEmpty ? nil : wrapper.baseAddress
        config.command_wrapper_count = wrapper.count
        return ghostty_surface_new(GhosttyApp.shared.app, &config)
      }
    }
  }
}

private final class CStrings {
  private var made: [UnsafeMutablePointer<CChar>] = []

  func make(_ string: String) -> UnsafePointer<CChar> {
    guard let copy = strdup(string) else { preconditionFailure("Out of memory copying a terminal setting.") }

    made.append(copy)
    return UnsafePointer(copy)
  }

  func makeOptional(_ string: String?) -> UnsafePointer<CChar>? {
    string.map { make($0) }
  }

  func free() {
    made.forEach { Darwin.free($0) }
  }
}
