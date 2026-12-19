import AppKit
import Carbon
import ClaudeMortise
import GhosttyKit
import UniformTypeIdentifiers

final class GhosttySurfaceView: NSView {
  private static let logger = MortiseLogger("Surface")
  private static let carriageReturnCodepoint: UInt32 = 0x0D

  struct KeyboardLayoutChangeKeyUpSuppression: Equatable {
    static let lifetime: TimeInterval = 1

    let keyCode: UInt16
    let expiresAt: TimeInterval

    init(keyCode: UInt16, timestamp: TimeInterval) {
      self.keyCode = keyCode
      expiresAt = timestamp + Self.lifetime
    }

    func suppresses(keyCode: UInt16, timestamp: TimeInterval) -> Bool {
      timestamp <= expiresAt && self.keyCode == keyCode
    }

    func isExpired(at timestamp: TimeInterval) -> Bool {
      timestamp > expiresAt
    }
  }

  enum ResizePolicy {
    static let minimumColumns = 5
    static let minimumRows = 2

    enum Decision: Equatable {
      case skipUnchanged
      case apply
      case rejectDegenerate
    }

    static func decision(
      backingSize: CGSize, lastAppliedBackingSize: CGSize, cellWidth: Int, cellHeight: Int
    )
      -> Decision
    {
      guard backingSize != lastAppliedBackingSize else { return .skipUnchanged }
      guard cellWidth > 0, cellHeight > 0 else { return .apply }

      let columns = max(1, Int(backingSize.width.rounded(.down))) / cellWidth
      let rows = max(1, Int(backingSize.height.rounded(.down))) / cellHeight
      guard columns >= minimumColumns, rows >= minimumRows else { return .rejectDegenerate }

      return .apply
    }
  }

  private static let mouseCursors: [ghostty_action_mouse_shape_e: NSCursor] = [
    GHOSTTY_MOUSE_SHAPE_DEFAULT: .arrow,
    GHOSTTY_MOUSE_SHAPE_TEXT: .iBeam,
    GHOSTTY_MOUSE_SHAPE_GRAB: .openHand,
    GHOSTTY_MOUSE_SHAPE_GRABBING: .closedHand,
    GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand,
    GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: .iBeamCursorForVerticalLayout,
    GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: .contextualMenu,
    GHOSTTY_MOUSE_SHAPE_CROSSHAIR: .crosshair,
    GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED: .operationNotAllowed,
    GHOSTTY_MOUSE_SHAPE_COL_RESIZE: .resizeLeftRight,
    GHOSTTY_MOUSE_SHAPE_W_RESIZE: .resizeLeftRight,
    GHOSTTY_MOUSE_SHAPE_E_RESIZE: .resizeLeftRight,
    GHOSTTY_MOUSE_SHAPE_EW_RESIZE: .resizeLeftRight,
    GHOSTTY_MOUSE_SHAPE_ROW_RESIZE: .resizeUpDown,
    GHOSTTY_MOUSE_SHAPE_N_RESIZE: .resizeUpDown,
    GHOSTTY_MOUSE_SHAPE_S_RESIZE: .resizeUpDown,
    GHOSTTY_MOUSE_SHAPE_NS_RESIZE: .resizeUpDown,
  ]

  private static let dropTypes: Set<NSPasteboard.PasteboardType> = [.string, .fileURL, .URL]

  private static let systemManagedMenuActions: Set<Selector> = [
    #selector(NSApplication.hide(_:)),
    #selector(NSApplication.hideOtherApplications(_:)),
    #selector(NSApplication.unhideAllApplications(_:)),
    #selector(NSWindow.performMiniaturize(_:)),
    #selector(NSWindow.performZoom(_:)),
    #selector(NSWindow.toggleFullScreen(_:)),
    #selector(NSApplication.arrangeInFront(_:)),
  ]

  let bridge = GhosttySurfaceBridge()
  private(set) var surface: ghostty_surface_t?
  private let runtime: GhosttyRuntime
  private let launch: TerminalLaunch
  var takesKeyboardFocusWhenShown = false
  private var takesKeyboardFocusOnceShown = false
  private var surfaceRef: GhosttyRuntime.SurfaceReference?
  private var trackingArea: NSTrackingArea?
  private var lastAppliedBackingSize: CGSize = .zero
  private var lastPerformKeyEvent: TimeInterval?
  private var currentCursor: NSCursor = .iBeam
  private var focused = false
  private var lastSurfaceFocus: Bool?
  private var leftMousePressed = false
  private var markedText = NSMutableAttributedString()
  private var keyTextAccumulator: [String]?
  private var keyboardLayoutChangeKeyUpSuppression: KeyboardLayoutChangeKeyUpSuppression?
  private(set) var cellSize: CGSize = .zero
  private var lastScrollbar: ghostty_action_scrollbar_s?
  private var eventMonitor: Any?
  private var windowObservers: [NSObjectProtocol] = []
  private var ownedScrollWrapper: GhosttySurfaceScrollView?

  weak var scrollWrapper: GhosttySurfaceScrollView? {
    didSet {
      guard let lastScrollbar else { return }

      scrollWrapper?.updateScrollbar(lastScrollbar)
    }
  }

  var passwordInput = false {
    didSet {
      let id = ObjectIdentifier(self)
      if passwordInput {
        SecureInput.shared.setScoped(id, focused: focused)
      } else {
        SecureInput.shared.removeScoped(id)
      }
    }
  }

  override var acceptsFirstResponder: Bool { true }

  init(runtime: GhosttyRuntime = .shared, launch: TerminalLaunch) {
    self.runtime = runtime
    self.launch = launch
    super.init(frame: .zero)
    wantsLayer = true
    bridge.surfaceView = self
    createSurface()

    if let surface {
      surfaceRef = runtime.registerSurface(surface)
    }

    registerForDraggedTypes(Array(Self.dropTypes))
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [
      .keyUp, .leftMouseDown, .flagsChanged,
    ]) {
      [weak self] event in
      self?.localEventHandler(event)
    }
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  isolated deinit {
    if let eventMonitor {
      NSEvent.removeMonitor(eventMonitor)
    }

    SecureInput.shared.removeScoped(ObjectIdentifier(self))
    closeSurface()
  }

  func hostedView() -> GhosttySurfaceScrollView {
    if let ownedScrollWrapper { return ownedScrollWrapper }

    let wrapper = GhosttySurfaceScrollView(surfaceView: self)
    ownedScrollWrapper = wrapper
    return wrapper
  }

  func closeSurface() {
    removeWindowObservers()
    bridge.onClose = nil
    ownedScrollWrapper = nil
    guard let surface else { return }

    if let surfaceRef {
      runtime.unregisterSurface(surfaceRef)
      self.surfaceRef = nil
    }

    self.surface = nil
    bridge.surface = nil
    lastSurfaceFocus = nil
    isHidden = true

    // Ghostty may still be inside a callback for this surface, so it is freed on the next turn of the run loop.
    let retainedBridge = Unmanaged.passRetained(bridge)
    DispatchQueue.main.async {
      ghostty_surface_free(surface)
      retainedBridge.release()
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    if window == nil {
      focusDidChange(false)
    }

    if let window {
      runtime.setColorScheme(effectiveAppearance)
      claimKeyboardFocus(in: window)
    }

    observeWindow()
    updateOcclusion()
    updateContentScale()
    notifySizeChanged()
  }

  func takeKeyboardFocus() {
    guard let window else {
      takesKeyboardFocusOnceShown = true
      return
    }

    window.makeFirstResponder(self)
  }

  private func claimKeyboardFocus(in window: NSWindow) {
    let responder = window.firstResponder
    let isUnclaimed = responder == nil || responder === window || responder is GhosttySurfaceView
    let isAsked = takesKeyboardFocusWhenShown || takesKeyboardFocusOnceShown
    takesKeyboardFocusOnceShown = false

    if isAsked || isUnclaimed { window.makeFirstResponder(self) }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    runtime.setColorScheme(effectiveAppearance)
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()

    if let window {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer?.contentsScale = window.backingScaleFactor
      CATransaction.commit()
    }

    updateContentScale()
    notifySizeChanged()
  }

  override func layout() {
    super.layout()
    notifySizeChanged()
  }

  override func updateTrackingAreas() {
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }

    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: currentCursor)
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result {
      focusDidChange(true)
    }

    return result
  }

  override func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    if result {
      focusDidChange(false)
    }

    return result
  }

  override func isAccessibilityElement() -> Bool {
    surface != nil
  }

  override func accessibilityRole() -> NSAccessibility.Role? {
    .textArea
  }

  override func accessibilityLabel() -> String? {
    "Claude Code"
  }

  func updateSurfaceSize(contentSize: CGSize? = nil) {
    guard let surface, window != nil else { return }

    let backingSize = convertToBacking(contentSize ?? bounds.size)
    let currentSize = ghostty_surface_size(surface)
    let decision = ResizePolicy.decision(
      backingSize: backingSize,
      lastAppliedBackingSize: lastAppliedBackingSize,
      cellWidth: Int(currentSize.cell_width_px),
      cellHeight: Int(currentSize.cell_height_px)
    )
    guard decision == .apply else { return }

    lastAppliedBackingSize = backingSize
    ghostty_surface_set_size(
      surface,
      UInt32(max(1, Int(backingSize.width.rounded(.down)))),
      UInt32(max(1, Int(backingSize.height.rounded(.down))))
    )
  }

  func updateCellSize(width: UInt32, height: UInt32) {
    cellSize = CGSize(width: CGFloat(width), height: CGFloat(height))
    scrollWrapper?.updateSurfaceSize()
  }

  func updateScrollbar(_ scrollbar: ghostty_action_scrollbar_s) {
    lastScrollbar = scrollbar
    scrollWrapper?.updateScrollbar(scrollbar)
  }

  func setMouseShape(_ shape: ghostty_action_mouse_shape_e) {
    guard let cursor = Self.mouseCursors[shape], cursor != currentCursor else { return }

    currentCursor = cursor
    window?.invalidateCursorRects(for: self)
  }

  func performBindingAction(_ action: String) {
    guard let surface else { return }

    GhosttyRuntime.performBindingAction(action, on: surface)
  }

  func requestConfirmation(
    title: String,
    message: String? = nil,
    detail: String,
    confirmTitle: String,
    completion: @escaping (Bool) -> Void
  ) {
    guard let window, window.attachedSheet == nil else {
      completion(false)
      return
    }

    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = [message, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(
      separator: "\n\n")
    alert.addButton(withTitle: confirmTitle)
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { response in
      completion(response == .alertFirstButtonReturn)
    }
  }

  private func createSurface() {
    guard let app = runtime.app else { return }

    var config = ghostty_surface_config_new()
    config.userdata = Unmanaged.passUnretained(bridge).toOpaque()
    config.platform_tag = GHOSTTY_PLATFORM_MACOS
    config.platform = ghostty_platform_u(
      macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque()))
    config.scale_factor = backingScaleFactor()
    config.context = GHOSTTY_SURFACE_CONTEXT_WINDOW

    let workingDirectory = strdup(launch.workingDirectory.path(percentEncoded: false))
    let command = launch.command.flatMap { strdup($0) }
    let wrapper: [UnsafePointer<CChar>?] = launch.commandWrapper.map { UnsafePointer(strdup($0)) }
    var variables = launch.environment.map { name, value in
      ghostty_env_var_s(key: UnsafePointer(strdup(name)), value: UnsafePointer(strdup(value)))
    }
    defer {
      free(workingDirectory)
      free(command)
      wrapper.forEach { free(UnsafeMutablePointer(mutating: $0)) }
      variables.forEach { variable in
        free(UnsafeMutablePointer(mutating: variable.key))
        free(UnsafeMutablePointer(mutating: variable.value))
      }
    }

    config.working_directory = UnsafePointer(workingDirectory)
    config.command = UnsafePointer(command)

    variables.withUnsafeMutableBufferPointer { variableBuffer in
      config.env_vars = variableBuffer.baseAddress
      config.env_var_count = variableBuffer.count

      wrapper.withUnsafeBufferPointer { wrapperBuffer in
        if !wrapperBuffer.isEmpty {
          config.command_wrapper = wrapperBuffer.baseAddress
          config.command_wrapper_count = wrapperBuffer.count
        }

        surface = ghostty_surface_new(app, &config)
      }
    }

    if surface == nil {
      Self.logger.error("Ghostty did not create the agent's terminal")
    }

    bridge.surface = surface
    setSurfaceFocus(false)
  }

  private func observeWindow() {
    removeWindowObservers()
    guard let window else { return }

    windowObservers = [
      NotificationCenter.default.addObserver(
        forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.windowDidChangeScreen() }
      },
      NotificationCenter.default.addObserver(
        forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.updateOcclusion() }
      },
    ]
  }

  private func removeWindowObservers() {
    windowObservers.forEach(NotificationCenter.default.removeObserver)
    windowObservers = []
  }

  private func updateOcclusion() {
    guard let surface else { return }

    let isVisible = window?.occlusionState.contains(.visible) ?? false
    ghostty_surface_set_occlusion(surface, isVisible)
  }

  private func windowDidChangeScreen() {
    guard let surface, let screen = window?.screen else { return }

    let displayID =
      screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 ?? 0
    ghostty_surface_set_display_id(surface, displayID)
    viewDidChangeBackingProperties()
  }

  private func notifySizeChanged() {
    if let scrollWrapper {
      scrollWrapper.updateSurfaceSize()
    } else {
      updateSurfaceSize()
    }
  }

  private func updateContentScale() {
    guard let surface, window != nil else { return }

    let scale = backingScaleFactor()
    ghostty_surface_set_content_scale(surface, scale, scale)
  }

  private func backingScaleFactor() -> Double {
    Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
  }

  private func focusDidChange(_ focused: Bool) {
    guard surface != nil, self.focused != focused else { return }

    self.focused = focused
    setSurfaceFocus(focused)

    if passwordInput {
      SecureInput.shared.setScoped(ObjectIdentifier(self), focused: focused)
    }
  }

  private func setSurfaceFocus(_ focused: Bool) {
    guard let surface, lastSurfaceFocus != focused else { return }

    lastSurfaceFocus = focused
    ghostty_surface_set_focus(surface, focused)
  }
}

extension GhosttySurfaceView {
  override func keyDown(with event: NSEvent) {
    guard let surface else {
      interpretKeyEvents([event])
      return
    }

    let (translationEvent, translationMods) = translationState(event, surface: surface)
    let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
    keyTextAccumulator = []
    defer { keyTextAccumulator = nil }

    let markedTextBefore = markedText.length > 0
    let keyboardIdBefore = markedTextBefore ? nil : keyboardLayoutId()
    lastPerformKeyEvent = nil
    interpretKeyEvents([translationEvent])

    if !markedTextBefore, keyboardIdBefore != keyboardLayoutId() {
      keyboardLayoutChangeKeyUpSuppression = KeyboardLayoutChangeKeyUpSuppression(
        keyCode: event.keyCode, timestamp: event.timestamp)
      return
    }

    syncPreedit(clearIfNeeded: markedTextBefore)

    guard let texts = keyTextAccumulator, !texts.isEmpty else {
      sendKey(
        action: action, event: event, translationEvent: translationEvent,
        translationMods: translationMods,
        text: ghosttyCharacters(translationEvent),
        composing: markedText.length > 0 || markedTextBefore)
      return
    }

    for text in texts {
      sendKey(
        action: action, event: event, translationEvent: translationEvent,
        translationMods: translationMods,
        text: text)
    }
  }

  override func keyUp(with event: NSEvent) {
    if suppressKeyboardLayoutChangeKeyUp(event) { return }

    sendKey(action: GHOSTTY_ACTION_RELEASE, event: event)
  }

  override func flagsChanged(with event: NSEvent) {
    let mod: UInt32
    switch event.keyCode {
    case UInt16(kVK_CapsLock): mod = GHOSTTY_MODS_CAPS.rawValue
    case UInt16(kVK_Shift), UInt16(kVK_RightShift): mod = GHOSTTY_MODS_SHIFT.rawValue
    case UInt16(kVK_Control), UInt16(kVK_RightControl): mod = GHOSTTY_MODS_CTRL.rawValue
    case UInt16(kVK_Option), UInt16(kVK_RightOption): mod = GHOSTTY_MODS_ALT.rawValue
    case UInt16(kVK_Command), UInt16(kVK_RightCommand): mod = GHOSTTY_MODS_SUPER.rawValue
    default: return
    }

    if hasMarkedText() { return }

    let mods = ghosttyMods(event.modifierFlags)
    let isPressed = (mods.rawValue & mod) != 0 && isSidePressed(event)
    sendKey(action: isPressed ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE, event: event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, let surface, focused, window?.firstResponder === self else {
      return false
    }

    if !bridge.keySequenceActive, bridge.keyTableDepth == 0,
      Self.isImageOnlyPaste(event, pasteboardTypes: NSPasteboard.general.types),
      let controlV = Self.controlV(replacing: event)
    {
      keyDown(with: controlV)
      return true
    }

    if let flags = bindingFlags(for: event, surface: surface) {
      if shouldAttemptMenu(for: flags), let menu = NSApp.mainMenu,
        let item = Self.forwardableMenuItem(for: event, in: menu),
        Self.dispatchForwardableChord(item, for: event, in: menu)
      {
        return true
      }

      keyDown(with: event)
      return true
    }

    guard let equivalent = equivalentKey(for: event),
      let finalEvent = NSEvent.keyEvent(
        with: .keyDown,
        location: event.locationInWindow,
        modifierFlags: event.modifierFlags,
        timestamp: event.timestamp,
        windowNumber: event.windowNumber,
        context: nil,
        characters: equivalent,
        charactersIgnoringModifiers: equivalent,
        isARepeat: event.isARepeat,
        keyCode: event.keyCode
      )
    else { return false }

    keyDown(with: finalEvent)
    return true
  }

  override func doCommand(by selector: Selector) {
    if let lastPerformKeyEvent, let current = NSApp.currentEvent,
      lastPerformKeyEvent == current.timestamp
    {
      NSApp.sendEvent(current)
      return
    }

    switch selector {
    case #selector(moveToBeginningOfDocument(_:)): performBindingAction("scroll_to_top")
    case #selector(moveToEndOfDocument(_:)): performBindingAction("scroll_to_bottom")
    default: break
    }
  }

  @IBAction func copy(_ sender: Any?) {
    performBindingAction("copy_to_clipboard")
  }

  @IBAction func paste(_ sender: Any?) {
    performBindingAction("paste_from_clipboard")
  }

  @IBAction override func selectAll(_ sender: Any?) {
    performBindingAction("select_all")
  }

  // Claude Code reads a pasted image from the clipboard only on Ctrl+V, so Cmd+V with an image alone is sent as that.
  static func isImageOnlyPaste(_ event: NSEvent, pasteboardTypes: [NSPasteboard.PasteboardType]?)
    -> Bool
  {
    guard isExactCommandV(event), let types = pasteboardTypes else { return false }
    guard types.contains(where: isImageType) else { return false }

    return types.allSatisfy { !isTextOrFileType($0) }
  }

  static func forwardableMenuItem(for event: NSEvent, in menu: NSMenu) -> NSMenuItem? {
    for item in menu.items {
      if let submenu = item.submenu, let match = forwardableMenuItem(for: event, in: submenu) {
        return match
      }
      guard menuItem(item, matches: event), !isSystemManaged(item) else { continue }

      return item
    }

    return nil
  }

  static func menuItem(_ item: NSMenuItem, matches event: NSEvent) -> Bool {
    guard !item.keyEquivalent.isEmpty else { return false }
    guard let characters = event.charactersIgnoringModifiers?.lowercased(), !characters.isEmpty
    else { return false }

    let itemKey = item.keyEquivalent
    guard itemKey.lowercased() == characters else { return false }

    let shortcutMask: NSEvent.ModifierFlags = [.shift, .control, .option, .command]
    var itemMask = item.keyEquivalentModifierMask.intersection(shortcutMask)
    if itemKey != itemKey.lowercased() { itemMask.insert(.shift) }
    return itemMask == event.modifierFlags.intersection(shortcutMask)
  }

  private static func dispatchForwardableChord(
    _ item: NSMenuItem, for event: NSEvent, in menu: NSMenu
  ) -> Bool {
    guard hasSystemManagedConflict(for: event, in: menu) else {
      return menu.performKeyEquivalent(with: event)
    }
    guard item.isEnabled, let action = item.action else { return false }

    return NSApp.sendAction(action, to: item.target, from: item)
  }

  private static func hasSystemManagedConflict(for event: NSEvent, in menu: NSMenu) -> Bool {
    menu.items.contains { item in
      if let submenu = item.submenu, hasSystemManagedConflict(for: event, in: submenu) {
        return true
      }

      return isSystemManaged(item) && menuItem(item, matches: event)
    }
  }

  private static func isSystemManaged(_ item: NSMenuItem) -> Bool {
    guard let action = item.action else { return false }

    return systemManagedMenuActions.contains(action)
  }

  private static func isExactCommandV(_ event: NSEvent) -> Bool {
    let shortcutMask: NSEvent.ModifierFlags = [.shift, .control, .option, .command]
    return event.charactersIgnoringModifiers?.lowercased() == "v"
      && event.modifierFlags.intersection(shortcutMask) == [.command]
  }

  private static func isTextOrFileType(_ type: NSPasteboard.PasteboardType) -> Bool {
    if [.string, .fileURL, .URL].contains(type) { return true }
    guard let uniformType = UTType(type.rawValue) else { return false }

    return uniformType.conforms(to: .text) || uniformType.conforms(to: .url)
  }

  private static func isImageType(_ type: NSPasteboard.PasteboardType) -> Bool {
    UTType(type.rawValue)?.conforms(to: .image) ?? false
  }

  private static func controlV(replacing event: NSEvent) -> NSEvent? {
    NSEvent.keyEvent(
      with: .keyDown,
      location: event.locationInWindow,
      modifierFlags: .control,
      timestamp: event.timestamp,
      windowNumber: event.windowNumber,
      context: nil,
      characters: "v",
      charactersIgnoringModifiers: "v",
      isARepeat: event.isARepeat,
      keyCode: UInt16(kVK_ANSI_V)
    )
  }

  private func shouldAttemptMenu(for flags: ghostty_binding_flags_e) -> Bool {
    guard !bridge.keySequenceActive, bridge.keyTableDepth == 0 else { return false }

    let raw = flags.rawValue
    let isAll = (raw & GHOSTTY_BINDING_FLAGS_ALL.rawValue) != 0
    let isPerformable = (raw & GHOSTTY_BINDING_FLAGS_PERFORMABLE.rawValue) != 0
    let isConsumed = (raw & GHOSTTY_BINDING_FLAGS_CONSUMED.rawValue) != 0
    return !isAll && !isPerformable && isConsumed
  }

  private func bindingFlags(for event: NSEvent, surface: ghostty_surface_t)
    -> ghostty_binding_flags_e?
  {
    var key = ghosttyKeyEvent(
      event, action: GHOSTTY_ACTION_PRESS, originalMods: event.modifierFlags,
      translationMods: event.modifierFlags)
    var flags = ghostty_binding_flags_e(0)
    let isBinding = (event.characters ?? "").withCString { pointer in
      key.text = pointer
      return ghostty_surface_key_is_binding(surface, key, &flags)
    }

    return isBinding ? flags : nil
  }

  private func equivalentKey(for event: NSEvent) -> String? {
    switch event.charactersIgnoringModifiers {
    case "\r":
      return event.modifierFlags.contains(.control) ? "\r" : nil

    case "/":
      guard event.modifierFlags.contains(.control),
        event.modifierFlags.isDisjoint(with: [.shift, .command, .option])
      else { return nil }

      return "_"

    default:
      if event.timestamp == 0 { return nil }

      if !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.control) {
        lastPerformKeyEvent = nil
        return nil
      }

      if let lastPerformKeyEvent {
        self.lastPerformKeyEvent = nil
        if lastPerformKeyEvent == event.timestamp { return event.characters ?? "" }
      }

      lastPerformKeyEvent = event.timestamp
      return nil
    }
  }

  @discardableResult
  private func sendKey(
    action: ghostty_input_action_e,
    event: NSEvent,
    translationEvent: NSEvent? = nil,
    translationMods: NSEvent.ModifierFlags? = nil,
    text: String? = nil,
    composing: Bool = false
  ) -> Bool {
    guard let surface else { return false }

    let resolvedEvent: NSEvent
    let resolvedMods: NSEvent.ModifierFlags
    if let translationEvent, let translationMods {
      resolvedEvent = translationEvent
      resolvedMods = translationMods
    } else {
      (resolvedEvent, resolvedMods) = translationState(event, surface: surface)
    }

    var key = ghosttyKeyEvent(
      resolvedEvent, action: action, originalMods: event.modifierFlags,
      translationMods: resolvedMods,
      composing: composing)
    let finalText = text ?? ghosttyCharacters(resolvedEvent)
    guard let finalText, let codepoint = finalText.utf8.first, codepoint >= 0x20 else {
      key.text = nil
      return ghostty_surface_key(surface, key)
    }

    return finalText.withCString { pointer in
      key.text = pointer
      return ghostty_surface_key(surface, key)
    }
  }

  private func translationState(_ event: NSEvent, surface: ghostty_surface_t) -> (
    NSEvent, NSEvent.ModifierFlags
  ) {
    guard event.type == .keyDown || event.type == .keyUp else {
      return (event, event.modifierFlags)
    }

    let translatedMods = appKitMods(
      ghostty_surface_key_translation_mods(surface, ghosttyMods(event.modifierFlags)))
    var resolved = event.modifierFlags
    for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
      if translatedMods.contains(flag) {
        resolved.insert(flag)
      } else {
        resolved.remove(flag)
      }
    }

    guard resolved != event.modifierFlags else { return (event, resolved) }

    let translatedEvent =
      NSEvent.keyEvent(
        with: event.type,
        location: event.locationInWindow,
        modifierFlags: resolved,
        timestamp: event.timestamp,
        windowNumber: event.windowNumber,
        context: nil,
        characters: event.characters(byApplyingModifiers: resolved) ?? "",
        charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
        isARepeat: event.isARepeat,
        keyCode: event.keyCode
      ) ?? event
    return (translatedEvent, resolved)
  }

  private func ghosttyKeyEvent(
    _ event: NSEvent,
    action: ghostty_input_action_e,
    originalMods: NSEvent.ModifierFlags,
    translationMods: NSEvent.ModifierFlags,
    composing: Bool = false
  ) -> ghostty_input_key_s {
    var key = ghostty_input_key_s()
    key.action = action
    key.keycode = UInt32(event.keyCode)
    key.text = nil
    key.composing = composing
    key.mods = ghosttyMods(originalMods)
    key.consumed_mods = ghosttyMods(translationMods.subtracting([.control, .command]))
    key.unshifted_codepoint = 0

    if event.type == .keyDown || event.type == .keyUp,
      let codepoint = event.characters(byApplyingModifiers: [])?.unicodeScalars.first
    {
      key.unshifted_codepoint = codepoint.value
    }

    return key
  }

  private func suppressKeyboardLayoutChangeKeyUp(_ event: NSEvent) -> Bool {
    guard let suppression = keyboardLayoutChangeKeyUpSuppression else { return false }

    if suppression.isExpired(at: event.timestamp) {
      keyboardLayoutChangeKeyUpSuppression = nil
      return false
    }

    guard suppression.suppresses(keyCode: event.keyCode, timestamp: event.timestamp) else {
      return false
    }

    keyboardLayoutChangeKeyUpSuppression = nil
    return true
  }

  private func ghosttyCharacters(_ event: NSEvent) -> String? {
    guard event.type == .keyDown || event.type == .keyUp, let characters = event.characters else {
      return nil
    }
    guard characters.count == 1, let scalar = characters.unicodeScalars.first else {
      return characters
    }

    if scalar.value < 0x20 {
      return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
    }

    return (0xF700...0xF8FF).contains(scalar.value) ? nil : characters
  }

  private func syncPreedit(clearIfNeeded: Bool = true) {
    guard let surface else { return }

    if markedText.length > 0 {
      let text = markedText.string
      text.withCString { ghostty_surface_preedit(surface, $0, UInt(text.utf8.count)) }
    } else if clearIfNeeded {
      ghostty_surface_preedit(surface, nil, 0)
    }
  }

  private func keyboardLayoutId() -> String? {
    let copySources: [() -> Unmanaged<TISInputSource>?] = [
      TISCopyCurrentKeyboardInputSource,
      TISCopyCurrentKeyboardLayoutInputSource,
      TISCopyCurrentASCIICapableKeyboardLayoutInputSource,
    ]

    for copySource in copySources {
      guard let source = copySource()?.takeRetainedValue() else { continue }

      let id: String? = withExtendedLifetime(source) {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
          return nil
        }

        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
      }
      if let id { return id }
    }

    return nil
  }

  private func isSidePressed(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.rawValue
    switch event.keyCode {
    case UInt16(kVK_RightShift): return flags & UInt(NX_DEVICERSHIFTKEYMASK) != 0
    case UInt16(kVK_RightControl): return flags & UInt(NX_DEVICERCTLKEYMASK) != 0
    case UInt16(kVK_RightOption): return flags & UInt(NX_DEVICERALTKEYMASK) != 0
    case UInt16(kVK_RightCommand): return flags & UInt(NX_DEVICERCMDKEYMASK) != 0
    default: return true
    }
  }

  private func localEventHandler(_ event: NSEvent) -> NSEvent? {
    switch event.type {
    case .keyUp:
      guard event.modifierFlags.contains(.command), focused else { return event }

      keyUp(with: event)
      return nil

    case .leftMouseDown:
      return claimFocus(on: event)

    case .flagsChanged:
      guard window != nil, window?.firstResponder !== self else { return event }

      flagsChanged(with: event)
      return event

    default:
      return event
    }
  }

  private func claimFocus(on event: NSEvent) -> NSEvent? {
    leftMousePressed = false
    guard let window, event.window === window else { return event }
    guard window.contentView?.hitTest(event.locationInWindow) == self,
      window.firstResponder !== self
    else {
      return event
    }

    guard NSApp.isActive, window.isKeyWindow else {
      window.makeFirstResponder(self)
      return event
    }

    return window.makeFirstResponder(self) ? nil : event
  }

  private func ghosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    var mods = GHOSTTY_MODS_NONE.rawValue
    if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
    if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
    if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
    if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
    if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }

    let rawFlags = flags.rawValue
    if rawFlags & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
    if rawFlags & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
    if rawFlags & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
    if rawFlags & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
    return ghostty_input_mods_e(mods)
  }

  private func appKitMods(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []
    if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
    if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
    if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
    if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }
    if mods.rawValue & GHOSTTY_MODS_CAPS.rawValue != 0 { flags.insert(.capsLock) }
    return flags
  }
}

extension GhosttySurfaceView {
  override func mouseMoved(with event: NSEvent) {
    sendMousePosition(event)
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    sendMousePosition(event)
  }

  override func mouseExited(with event: NSEvent) {
    guard NSEvent.pressedMouseButtons == 0, let surface else { return }

    ghostty_surface_mouse_pos(surface, -1, -1, ghosttyMods(event.modifierFlags))
  }

  override func mouseDown(with event: NSEvent) {
    leftMousePressed = true
    sendMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
  }

  override func mouseUp(with event: NSEvent) {
    let didSendPress = leftMousePressed
    leftMousePressed = false

    if didSendPress {
      sendMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
    }

    if let surface {
      ghostty_surface_mouse_pressure(surface, 0, 0)
    }
  }

  override func rightMouseDown(with event: NSEvent) {
    guard let surface,
      ghostty_surface_mouse_button(
        surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, ghosttyMods(event.modifierFlags))
    else {
      super.rightMouseDown(with: event)
      return
    }
  }

  override func rightMouseUp(with event: NSEvent) {
    guard let surface,
      ghostty_surface_mouse_button(
        surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, ghosttyMods(event.modifierFlags))
    else {
      super.rightMouseUp(with: event)
      return
    }
  }

  override func otherMouseDown(with event: NSEvent) {
    sendMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: Self.mouseButton(event.buttonNumber))
  }

  override func otherMouseUp(with event: NSEvent) {
    sendMouseButton(
      event, state: GHOSTTY_MOUSE_RELEASE, button: Self.mouseButton(event.buttonNumber))
  }

  override func mouseDragged(with event: NSEvent) {
    sendMousePosition(event)
  }

  override func rightMouseDragged(with event: NSEvent) {
    sendMousePosition(event)
  }

  override func otherMouseDragged(with event: NSEvent) {
    sendMousePosition(event)
  }

  override func scrollWheel(with event: NSEvent) {
    guard let surface else { return }

    let precision: CGFloat = event.hasPreciseScrollingDeltas ? 2 : 1
    ghostty_surface_mouse_scroll(
      surface, event.scrollingDeltaX * precision, event.scrollingDeltaY * precision,
      scrollMods(for: event))
  }

  override func pressureChange(with event: NSEvent) {
    guard let surface else { return }

    ghostty_surface_mouse_pressure(surface, UInt32(event.stage), Double(event.pressure))
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let surface, !ghostty_surface_mouse_captured(surface) else { return nil }

    switch event.type {
    case .rightMouseDown:
      break

    case .leftMouseDown where event.modifierFlags.contains(.control):
      _ = ghostty_surface_mouse_button(
        surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, ghosttyMods(event.modifierFlags))

    default:
      return nil
    }

    let menu = NSMenu()
    if ghostty_surface_has_selection(surface) {
      menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
    }

    menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
    return menu
  }

  private static func mouseButton(_ buttonNumber: Int) -> ghostty_input_mouse_button_e {
    switch buttonNumber {
    case 0: GHOSTTY_MOUSE_LEFT
    case 1: GHOSTTY_MOUSE_RIGHT
    case 2: GHOSTTY_MOUSE_MIDDLE
    case 3: GHOSTTY_MOUSE_EIGHT
    case 4: GHOSTTY_MOUSE_NINE
    case 5: GHOSTTY_MOUSE_SIX
    case 6: GHOSTTY_MOUSE_SEVEN
    case 7: GHOSTTY_MOUSE_FOUR
    case 8: GHOSTTY_MOUSE_FIVE
    case 9: GHOSTTY_MOUSE_TEN
    case 10: GHOSTTY_MOUSE_ELEVEN
    default: GHOSTTY_MOUSE_UNKNOWN
    }
  }

  private func sendMousePosition(_ event: NSEvent) {
    guard let surface else { return }

    let point = convert(event.locationInWindow, from: nil)
    ghostty_surface_mouse_pos(
      surface, point.x, bounds.height - point.y, ghosttyMods(event.modifierFlags))
  }

  private func sendMouseButton(
    _ event: NSEvent, state: ghostty_input_mouse_state_e, button: ghostty_input_mouse_button_e
  ) {
    guard let surface else { return }

    ghostty_surface_mouse_button(surface, state, button, ghosttyMods(event.modifierFlags))
  }

  private func scrollMods(for event: NSEvent) -> ghostty_input_scroll_mods_t {
    let precise: Int32 = event.hasPreciseScrollingDeltas ? 1 : 0
    let momentum: ghostty_input_mouse_momentum_e =
      switch event.momentumPhase {
      case .began: GHOSTTY_MOUSE_MOMENTUM_BEGAN
      case .stationary: GHOSTTY_MOUSE_MOMENTUM_STATIONARY
      case .changed: GHOSTTY_MOUSE_MOMENTUM_CHANGED
      case .ended: GHOSTTY_MOUSE_MOMENTUM_ENDED
      case .cancelled: GHOSTTY_MOUSE_MOMENTUM_CANCELLED
      case .mayBegin: GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
      default: GHOSTTY_MOUSE_MOMENTUM_NONE
      }

    return ghostty_input_scroll_mods_t(precise | (Int32(momentum.rawValue) << 1))
  }
}

extension GhosttySurfaceView {
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let types = Set(sender.draggingPasteboard.types ?? [])
    return types.isDisjoint(with: Self.dropTypes) ? [] : .copy
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let pasteboard = sender.draggingPasteboard
    let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
    let content = Self.droppedContent(
      urlString: pasteboard.string(forType: .URL), fileURLs: urls,
      string: pasteboard.string(forType: .string))
    guard let content else { return false }

    guard Self.couldRunWhenDropped(content) else {
      sendText(content)
      return true
    }

    requestConfirmation(
      title: "Insert text that may run commands?",
      detail: content,
      confirmTitle: "Insert"
    ) { [weak self] approved in
      if approved { self?.sendText(content) }
    }
    return true
  }

  static func couldRunWhenDropped(_ text: String) -> Bool {
    text.unicodeScalars.contains { Self.scalarsThatCanRunDroppedText.contains($0) }
  }

  private static let scalarsThatCanRunDroppedText: Set<Unicode.Scalar> = ["\n", "\r", "\u{1B}"]

  static func droppedContent(urlString: String?, fileURLs: [URL], string: String?) -> String? {
    if let urlString { return NSPasteboard.ghosttyEscape(urlString) }
    if !fileURLs.isEmpty { return NSPasteboard.ghosttyEscapedPaths(fileURLs) }

    return string
  }

  func runCommandLine(_ commandLine: String) {
    sendText(commandLine)
    sendReturnKey()
  }

  private func sendReturnKey() {
    guard let surface else { return }

    for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
      var key = ghostty_input_key_s()
      key.action = action
      key.keycode = UInt32(kVK_Return)
      key.unshifted_codepoint = Self.carriageReturnCodepoint
      _ = ghostty_surface_key(surface, key)
    }
  }

  private func sendText(_ text: String) {
    guard let surface, !text.isEmpty else { return }

    text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
  }
}

extension GhosttySurfaceView: NSTextInputClient {
  func hasMarkedText() -> Bool {
    markedText.length > 0
  }

  func markedRange() -> NSRange {
    markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange()
  }

  func selectedRange() -> NSRange {
    guard let surface else { return NSRange() }

    var text = ghostty_text_s()
    guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }

    defer { ghostty_surface_free_text(surface, &text) }
    return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
  }

  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    switch string {
    case let attributed as NSAttributedString:
      markedText = NSMutableAttributedString(attributedString: attributed)
    case let plain as String: markedText = NSMutableAttributedString(string: plain)
    default: return
    }

    if keyTextAccumulator == nil {
      syncPreedit()
    }
  }

  func unmarkText() {
    guard markedText.length > 0 else { return }

    markedText.mutableString.setString("")
    syncPreedit()
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    []
  }

  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
    -> NSAttributedString?
  {
    guard let surface, range.length > 0 else { return nil }

    var text = ghostty_text_s()
    guard ghostty_surface_read_selection(surface, &text) else { return nil }

    defer { ghostty_surface_free_text(surface, &text) }
    return NSAttributedString(string: String(cString: text.text))
  }

  func characterIndex(for point: NSPoint) -> Int {
    0
  }

  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let surface else { return NSRect(origin: frame.origin, size: .zero) }

    var caretX: Double = 0
    var caretY: Double = 0
    var width = Double(cellSize.width)
    var height = Double(cellSize.height)
    ghostty_surface_ime_point(surface, &caretX, &caretY, &width, &height)

    if range.length == 0, width > 0 {
      width = 0
      caretX += cellSize.width * Double(range.location + range.length)
    }

    let viewRect = NSRect(
      x: caretX, y: frame.size.height - caretY, width: width, height: max(height, cellSize.height))
    let windowRect = convert(viewRect, to: nil)
    return window?.convertToScreen(windowRect) ?? windowRect
  }

  func insertText(_ string: Any, replacementRange: NSRange) {
    guard NSApp.currentEvent != nil, surface != nil else { return }

    let characters: String
    switch string {
    case let attributed as NSAttributedString: characters = attributed.string
    case let plain as String: characters = plain
    default: return
    }

    unmarkText()

    if keyTextAccumulator != nil {
      keyTextAccumulator?.append(characters)
      return
    }

    sendText(characters)
  }
}
