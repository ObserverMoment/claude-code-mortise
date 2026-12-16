import ClaudeMortise

nonisolated extension AppSocket {
  func userView(replyTimeout: Duration = AppSocket.replyTimeout) throws -> UserViewSnapshot {
    let rows = try query(UserViewSocketContract.snapshotQuery, replyTimeout: replyTimeout, launchesApp: false)
    guard let snapshot = try? UserViewSocketContract.snapshot(in: rows) else { throw unreadableReply }

    return snapshot
  }

  func showableKinds() throws -> [UserViewShowableKind] {
    let rows = try query(UserViewSocketContract.showableKindsQuery, launchesApp: false)

    return UserViewSocketContract.showableKinds(in: rows)
  }

  func showItem(ofKind kind: String, id: String, isPreview: Bool) throws {
    guard !isPreview else { return try checkThatItemsCanBeShown(ofKind: kind) }

    let parameters = [UserViewSocketContract.kindKey: kind, UserViewSocketContract.idKey: id]

    _ = try query(UserViewSocketContract.showItemQuery, parameters: parameters, launchesApp: false)
  }

  private func checkThatItemsCanBeShown(ofKind kind: String) throws {
    let knownKinds = try showableKinds()
    guard !knownKinds.map(\.name).contains(kind) else { return }

    throw ToolFailure(UserViewShowableKind.messageForUnknownKind(kind, in: app, knowing: knownKinds))
  }
}
