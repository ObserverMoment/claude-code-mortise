import Foundation

nonisolated extension AgentPresenceOSC {
  static let mailKind = "mail"
  static let mailIDField = "id"
  static let mailSequenceField = "seq"
  static let mailTotalField = "total"
  public static let mailBodyKey = "last_assistant_message"
  public static let mailBodyByteBudget = 65_536
  public static let mailChunkCharacters = 1_200

  static let maxChunkCount =
    2 * (((mailBodyByteBudget + 2) / 3 * 4 + mailChunkCharacters - 1) / mailChunkCharacters)

  static let maxMessageIDLength = 64

  static let promptKind = "prompt"
  public static let promptBodyKey = "prompt"

  public struct MailChunk: Equatable, Sendable {
    public let agent: String
    public let messageID: String
    public let index: Int
    public let total: Int
    public let body: String
  }

  public static func isMailMetadata(_ metadata: String) -> Bool {
    parseFields(metadata)?[Substring(kindField)] == Substring(mailKind)
  }

  public static func isPromptMetadata(_ metadata: String) -> Bool {
    parseFields(metadata)?[Substring(kindField)] == Substring(promptKind)
  }

  public static func parseMailChunk(id: String, metadata: String) -> MailChunk? {
    parseChunk(id: id, metadata: metadata, kind: mailKind)
  }

  public static func parsePromptChunk(id: String, metadata: String) -> MailChunk? {
    parseChunk(id: id, metadata: metadata, kind: promptKind)
  }

  static func parseChunk(id: String, metadata: String, kind: String) -> MailChunk? {
    guard !id.isEmpty, let fields = parseFields(metadata),
      fields[Substring(kindField)] == Substring(kind),
      let messageID = fields[Substring(mailIDField)], !messageID.isEmpty,
      messageID.utf8.count <= maxMessageIDLength,
      let index = fields[Substring(mailSequenceField)].flatMap({ Int($0) }),
      let total = fields[Substring(mailTotalField)].flatMap({ Int($0) }),
      index >= 1, total >= index, total <= maxChunkCount,
      let body = fields[Substring(bodyField)], !body.isEmpty
    else { return nil }

    return MailChunk(agent: id, messageID: String(messageID), index: index, total: total, body: String(body))
  }

  public static func decodeMailBody(_ base64: String) -> String? {
    guard var raw = Data(base64Encoded: base64) else { return nil }

    let quote = Data([0x22])
    let decoder = JSONDecoder()
    for _ in 0..<8 {
      if let text = try? decoder.decode(String.self, from: quote + raw + quote), !text.isEmpty { return text }
      guard !raw.isEmpty else { return nil }

      raw.removeLast()
    }

    return nil
  }

  private static let lastMessageRawTextName = "__lr"
  static let lastMessageRawTextVariable = "$\(lastMessageRawTextName)"

  static let lastMessageRawTextSnippet =
    "\(lastMessageRawTextName)=$(\(bodyExtractShell(source: "$__in", bodyKey: mailBodyKey)))"

  static func emitLastMessageMailShell(fallback: String) -> String {
    emitLastMessageShell(kind: mailKind, fallback: fallback)
  }

  static func emitLastMessageShell(kind: String, fallback: String) -> String {
    emitChunkedShell(
      kind: kind,
      extract: #"printf '%s' "\#(lastMessageRawTextVariable)""#,
      fallback: fallback,
      id: sessionReportID)
  }

  static func emitPromptShell() -> String {
    emitChunkedShell(kind: promptKind, bodyKey: promptBodyKey, fallback: nil)
  }
}
