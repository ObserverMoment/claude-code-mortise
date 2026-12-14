import Foundation

public nonisolated struct MailAssembler: Equatable, Sendable {
  public struct Completed: Equatable, Sendable {
    public let agent: String
    public let body: String
  }

  public enum Body: Equatable, Sendable {
    case text
    case object
    case raw
  }

  private struct Partial: Equatable, Sendable {
    let agent: String
    let total: Int
    let order: Int
    var chunks: [Int: String] = [:]
  }

  static let maxPartials = 8
  static let maxDeliveredEntries = 2_048

  private let body: Body

  private var partials: [String: Partial] = [:]
  private var started = 0
  private var deliveredEntryIDs: [String] = []
  private var deliveredEntryIDSet: Set<String> = []

  public init(body: Body = .text) {
    self.body = body
  }

  public mutating func accept(_ chunk: AgentPresenceOSC.MailChunk) -> Completed? {
    let isTranscriptEntry = Self.isTranscriptEntryID(chunk.messageID)
    if isTranscriptEntry, deliveredEntryIDSet.contains(chunk.messageID) { return nil }

    var partial: Partial
    if chunk.index == 1 {
      started += 1
      partial = Partial(agent: chunk.agent, total: chunk.total, order: started)
    } else if let existing = partials[chunk.messageID], existing.total == chunk.total {
      partial = existing
    } else {
      return nil
    }
    partial.chunks[chunk.index] = chunk.body

    guard partial.chunks.count == partial.total else {
      if partials[chunk.messageID] == nil, partials.count >= Self.maxPartials,
        let oldest = partials.min(by: { $0.value.order < $1.value.order })?.key
      {
        partials.removeValue(forKey: oldest)
      }

      partials[chunk.messageID] = partial
      return nil
    }

    partials.removeValue(forKey: chunk.messageID)
    let joined = (1...partial.total).compactMap { partial.chunks[$0] }.joined()
    guard partial.agent == AgentPresenceOSC.agentID, let body = decode(joined), !body.isEmpty else {
      return nil
    }

    if isTranscriptEntry { rememberDelivered(chunk.messageID) }
    return Completed(agent: partial.agent, body: body)
  }

  private static func isTranscriptEntryID(_ messageID: String) -> Bool {
    Int(messageID) == nil
  }

  private mutating func rememberDelivered(_ entryID: String) {
    deliveredEntryIDs.append(entryID)
    deliveredEntryIDSet.insert(entryID)
    guard deliveredEntryIDs.count > Self.maxDeliveredEntries else { return }

    deliveredEntryIDSet.remove(deliveredEntryIDs.removeFirst())
  }

  private func decode(_ joined: String) -> String? {
    switch body {
    case .text: AgentPresenceOSC.decodeMailBody(joined)?.trimmingCharacters(in: .whitespacesAndNewlines)
    case .object: AgentPresenceOSC.decodeObjectBody(joined)
    case .raw: AgentPresenceOSC.decodeForwardedHookPayload(joined)
    }
  }
}
