public nonisolated struct UserViewItem: Codable, Equatable, Sendable {
  public let kind: String
  public let id: String
  public let title: String?
  public let detail: String?

  public init(kind: String, id: String, title: String? = nil, detail: String? = nil) {
    self.kind = kind
    self.id = id
    self.title = title
    self.detail = detail
  }
}
