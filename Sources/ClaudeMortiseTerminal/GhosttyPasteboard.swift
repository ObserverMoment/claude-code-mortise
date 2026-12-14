import AppKit
import GhosttyKit
import UniformTypeIdentifiers

extension NSPasteboard {
  private static let ghosttyEscapeCharacters = "\\ ()[]{}<>\"'`!#$&;|*?\t"

  static let ghosttySelection = NSPasteboard(name: .init("com.mitchellh.ghostty.selection"))

  static func ghostty(_ clipboard: ghostty_clipboard_e) -> NSPasteboard? {
    switch clipboard {
    case GHOSTTY_CLIPBOARD_STANDARD: general
    case GHOSTTY_CLIPBOARD_SELECTION: ghosttySelection
    default: nil
    }
  }

  static func ghosttyEscape(_ text: String) -> String {
    ghosttyEscapeCharacters.reduce(text) { escaped, character in
      escaped.replacing(String(character), with: "\\\(character)")
    }
  }

  static func ghosttyEscapedPaths(_ urls: [URL]) -> String {
    urls.map { ghosttyEscape($0.path) }.joined(separator: " ")
  }

  static func ghosttyUniqueMimes(_ mimes: [String]) -> [String] {
    var seen: Set<String> = []
    return mimes.filter { seen.insert($0).inserted }
  }

  static func ghosttyWrites(
    _ items: [GhosttyRuntime.ClipboardItem]
  ) -> [(type: PasteboardType, item: GhosttyRuntime.ClipboardItem)] {
    var writes: [(type: PasteboardType, item: GhosttyRuntime.ClipboardItem)] = []
    for item in items {
      guard let type = PasteboardType(mimeType: item.mime) else { continue }

      if let index = writes.firstIndex(where: { $0.type == type }) {
        writes[index].item = item
      } else {
        writes.append((type, item))
      }
    }

    return writes
  }

  func getOpinionatedStringContents() -> String? {
    if let urls = readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
      return urls.map { $0.isFileURL ? Self.ghosttyEscape($0.path) : $0.absoluteString }.joined(
        separator: " ")
    }

    return string(forType: .string)
  }

  func ghosttyData(forMime mime: String) -> Data? {
    switch mime {
    case "text/plain":
      return getOpinionatedStringContents().map { Data($0.utf8) }

    case "text/uri-list":
      let fileURLs =
        readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
      guard let fileURLs, !fileURLs.isEmpty else { return nil }

      return Data(fileURLs.map { $0.absoluteString + "\r\n" }.joined().utf8)

    default:
      return PasteboardType(mimeType: mime).flatMap { data(forType: $0) }
    }
  }

  func ghosttyAvailableMimes() -> [String] {
    let declaredTypes = types ?? []
    let declaredMimes = declaredTypes.compactMap { Self.ghosttyMime(for: $0) }
    let hasFileURL = declaredTypes.contains(.fileURL)
    let hasText = hasFileURL || declaredTypes.contains(.URL) || declaredMimes.contains("text/plain")

    let servedMimes = (hasText ? ["text/plain"] : []) + (hasFileURL ? ["text/uri-list"] : [])
    return Self.ghosttyUniqueMimes(servedMimes + declaredMimes)
  }

  func ghosttySet(_ items: [GhosttyRuntime.ClipboardItem]) {
    let writes = Self.ghosttyWrites(items)
    declareTypes(writes.map(\.type), owner: nil)

    for write in writes {
      setData(write.item.data, forType: write.type)
    }
  }

  private static func ghosttyMime(for type: PasteboardType) -> String? {
    guard let mime = UTType(type.rawValue)?.preferredMIMEType else { return nil }

    return mime == "text/plain;charset=utf-8" ? "text/plain" : mime
  }
}

extension NSPasteboard.PasteboardType {
  init?(mimeType: String) {
    if mimeType == "text/plain" {
      self = .string
      return
    }

    guard let utType = UTType(mimeType: mimeType) else {
      self.init(mimeType)
      return
    }

    self.init(utType.identifier)
  }
}
