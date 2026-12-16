import Foundation

public nonisolated struct UserViewRefusal: Error, LocalizedError, Equatable {
  public let errorDescription: String?

  public init(_ reason: String) {
    errorDescription = reason
  }
}

public nonisolated struct UserViewShowableKind: Codable, Equatable, Sendable {
  public let kind: String
  public let description: String
}

@MainActor
public final class UserViewBindings {
  public typealias ShowItem = @MainActor (_ id: String) async throws -> Void

  static let previousScreensKept = 5

  private let app: MortiseApp
  private let now: () -> Date
  private var screenPath: [String] = []
  private var openItem: UserViewItem?
  private var selectedItems: [UserViewItem] = []
  private var facts: [UserViewSnapshot.Fact] = []
  private var readMoreCommands: [String] = []
  private var previousScreens: [UserViewSnapshot.PreviousScreen] = []
  private var showHandlers: [(kind: UserViewShowableKind, show: ShowItem)] = []

  public init(app: MortiseApp = .host, now: @escaping () -> Date = { Date() }) {
    self.app = app
    self.now = now
  }

  public func navigated(to screenPath: [String]) {
    guard screenPath != self.screenPath else { return }

    if !self.screenPath.isEmpty {
      let screenJustLeft = UserViewSnapshot.PreviousScreen(path: self.screenPath, leftAt: now())
      previousScreens = Array(([screenJustLeft] + previousScreens).prefix(Self.previousScreensKept))
    }

    self.screenPath = screenPath
  }

  public func opened(_ item: UserViewItem?) {
    openItem = item
  }

  public func selectionChanged(to items: [UserViewItem]) {
    selectedItems = items
  }

  public func factChanged(label: String, value: String?) {
    let position = facts.firstIndex { $0.label == label }
    let fact = value.map { UserViewSnapshot.Fact(label: label, value: $0) }

    switch (position, fact) {
    case (let position?, let fact?): facts[position] = fact
    case (let position?, nil): facts.remove(at: position)
    case (nil, let fact?): facts.append(fact)
    case (nil, nil): break
    }
  }

  public func readMoreCommandsChanged(to argumentLists: [[String]]) {
    readMoreCommands = argumentLists.map { arguments in
      ([app.toolName] + arguments).map(ShellWord.quoted).joined(separator: " ")
    }
  }

  public func onShowItem(ofKind kind: String, describedAs description: String, perform show: @escaping ShowItem) {
    showHandlers.removeAll { $0.kind.kind == kind }
    showHandlers.append((UserViewShowableKind(kind: kind, description: description), show))
  }

  public func snapshot() -> UserViewSnapshot {
    UserViewSnapshot(
      appName: app.name, takenAt: now(), screenPath: screenPath, openItem: openItem, selectedItems: selectedItems,
      facts: facts, readMoreCommands: readMoreCommands, previousScreens: previousScreens)
  }

  var hasReportedSomething: Bool {
    !screenPath.isEmpty || openItem != nil || !selectedItems.isEmpty || !facts.isEmpty
  }

  var showableKinds: [UserViewShowableKind] { showHandlers.map(\.kind) }

  func showItem(ofKind kind: String, id: String) async throws {
    guard let handler = showHandlers.first(where: { $0.kind.kind == kind }) else {
      throw UserViewRefusal(UserViewShowableKind.messageForUnknownKind(kind, in: app, knowing: showableKinds))
    }

    try await handler.show(id)
  }
}

nonisolated extension UserViewShowableKind {
  public static func messageForUnknownKind(
    _ kind: String, in app: MortiseApp, knowing knownKinds: [UserViewShowableKind]
  ) -> String {
    guard !knownKinds.isEmpty else { return "\(app.name) has no items it can show." }

    let names = knownKinds.map(\.kind).joined(separator: ", ")
    return "\(app.name) cannot show an item of kind \"\(kind)\". It can show: \(names)."
  }
}
