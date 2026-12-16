public nonisolated struct UserViewShowableKind: Encodable, Equatable, Sendable {
  public let name: String
  public let description: String

  public static func messageForUnknownKind(
    _ unknownName: String, in app: MortiseApp, knowing knownKinds: [UserViewShowableKind]
  ) -> String {
    guard !knownKinds.isEmpty else { return "\(app.name) has no items it can show." }

    let names = knownKinds.map(\.name).joined(separator: ", ")
    return "\(app.name) cannot show an item of kind \"\(unknownName)\". It can show: \(names)."
  }
}
