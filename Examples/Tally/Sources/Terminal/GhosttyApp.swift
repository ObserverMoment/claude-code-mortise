import AppKit
import ClaudeMortise
import GhosttyKit

@MainActor
final class GhosttyApp {
  static let shared = GhosttyApp()

  let app: ghostty_app_t

  private init() {
    MortiseResources.exportGhosttyResourcesDirectory()

    // Ghostty reads its own command-line actions from argv, so it gets only the executable, never the app's arguments.
    var argv: [UnsafeMutablePointer<CChar>?] = [strdup(CommandLine.arguments.first ?? "tally"), nil]
    guard ghostty_init(1, &argv) == GHOSTTY_SUCCESS, let config = ghostty_config_new() else {
      preconditionFailure("Ghostty could not start.")
    }

    ghostty_config_finalize(config)

    var runtime = ghostty_runtime_config_s(
      userdata: nil,
      supports_selection_clipboard: false,
      wakeup_cb: { _ in GhosttyApp.onMainActor { GhosttyApp.shared.tick() } },
      action_cb: { _, _, _ in false },
      read_clipboard_cb: { _, _, _, _, _, _ in GHOSTTY_CLIPBOARD_READ_UNSUPPORTED },
      confirm_read_clipboard_cb: { _, _, _, _ in },
      write_clipboard_cb: { _, _, contents, count, _ in
        let text = GhosttyApp.plainText(in: contents, count: count)
        GhosttyApp.onMainActor { GhosttyApp.copy(text) }
      },
      close_surface_cb: { _, _ in }
    )
    guard let app = ghostty_app_new(&runtime, config) else { preconditionFailure("Ghostty could not start.") }

    self.app = app
  }

  private func tick() {
    ghostty_app_tick(app)
  }

  private nonisolated static func onMainActor(_ work: @escaping @MainActor @Sendable () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(work) }
  }

  private nonisolated static func plainText(
    in contents: UnsafePointer<ghostty_clipboard_content_s>?,
    count: Int
  ) -> String? {
    guard let contents else { return nil }

    let items = UnsafeBufferPointer(start: contents, count: count)
    let plain = items.first { $0.mime.map { String(cString: $0) } == "text/plain" } ?? items.first
    guard let plain, let data = plain.data else { return nil }

    return String(decoding: UnsafeRawBufferPointer(start: data, count: plain.len), as: UTF8.self)
  }

  private static func copy(_ text: String?) {
    guard let text else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}
