import Carbon
import ClaudeMortise
import Cocoa

final class SecureInput {
  static let shared = SecureInput()

  private static let logger = MortiseLogger("SecureInput")

  private var scoped: [ObjectIdentifier: Bool] = [:]
  private var enabled = false

  private var desired: Bool {
    scoped.values.contains(true)
  }

  private init() {
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(onDidResignActive), name: NSApplication.didResignActiveNotification,
      object: nil)
    center.addObserver(
      self, selector: #selector(onDidBecomeActive), name: NSApplication.didBecomeActiveNotification,
      object: nil)
  }

  func setScoped(_ object: ObjectIdentifier, focused: Bool) {
    scoped[object] = focused
    apply()
  }

  func removeScoped(_ object: ObjectIdentifier) {
    scoped[object] = nil
    apply()
  }

  private func apply() {
    guard NSApp.isActive, enabled != desired else { return }

    setEnabled(desired)
  }

  @objc private func onDidBecomeActive() {
    guard !enabled, desired else { return }

    setEnabled(true)
  }

  @objc private func onDidResignActive() {
    guard enabled else { return }

    setEnabled(false)
  }

  private func setEnabled(_ enable: Bool) {
    let status = enable ? EnableSecureEventInput() : DisableSecureEventInput()
    guard status == noErr else {
      Self.logger.warning("Secure keyboard entry did not change: \(status)")
      return
    }

    enabled = enable
  }
}
