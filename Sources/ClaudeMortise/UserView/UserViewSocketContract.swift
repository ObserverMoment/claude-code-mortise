import Foundation

public nonisolated enum UserViewSocketContract {
  static let prefixOfQueriesThePackageAnswers = "mortise."

  public static let snapshotQuery = "mortise.user-view"
  public static let showableKindsQuery = "mortise.showable-kinds"
  public static let showItemQuery = "mortise.show-item"

  public static let kindKey = "kind"
  public static let idKey = "id"
  static let snapshotKey = "snapshot"
  static let descriptionKey = "description"

  public static func snapshot(in rows: [[String: String]]) throws -> UserViewSnapshot? {
    guard let encoded = rows.first?[snapshotKey] else { return nil }

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(UserViewSnapshot.self, from: Data(encoded.utf8))
  }

  public static func showableKinds(in rows: [[String: String]]) -> [UserViewShowableKind] {
    rows.compactMap { row in
      guard let kind = row[kindKey], let description = row[descriptionKey] else { return nil }

      return UserViewShowableKind(name: kind, description: description)
    }
  }

  static func rows(for snapshot: UserViewSnapshot) throws -> [[String: String]] {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    guard let encoded = String(bytes: try encoder.encode(snapshot), encoding: .utf8) else {
      throw UserViewRefusal("What the user is looking at could not be encoded.")
    }

    return [[snapshotKey: encoded]]
  }

  static func rows(for showableKinds: [UserViewShowableKind]) -> [[String: String]] {
    showableKinds.map { [kindKey: $0.name, descriptionKey: $0.description] }
  }
}

extension UserViewBindings {
  func answer(query: String, parameters: [String: String]) async throws -> [[String: String]] {
    switch query {
    case UserViewSocketContract.snapshotQuery:
      guard hasReportedSomething else { throw UserViewRefusal("The app has not said what the user is looking at yet.") }

      return try UserViewSocketContract.rows(for: snapshot())

    case UserViewSocketContract.showableKindsQuery:
      return UserViewSocketContract.rows(for: showableKinds)

    case UserViewSocketContract.showItemQuery:
      guard let kind = parameters[UserViewSocketContract.kindKey], let id = parameters[UserViewSocketContract.idKey]
      else { throw UserViewRefusal("Showing an item needs its kind and its id.") }

      try await showItem(ofKind: kind, id: id)
      return []

    default:
      throw UserViewRefusal("Unknown query: \(query)")
    }
  }
}
