import Foundation

@MainActor
public final class UserViewBindings {
  public typealias ShowItem = @MainActor (_ id: String) async throws -> Void

  private struct ShowHandler {
    let kind: UserViewShowableKind
    let show: ShowItem
  }

  static let previousScreensKept = 5

  private let app: MortiseApp
  private let now: () -> Date
  private var screenPath: [String] = []
  private var openItem: UserViewItem?
  private var selectedItems: [UserViewItem] = []
  private var facts: [UserViewSnapshot.Fact] = []
  private var readMoreCommands: [String] = []
  private var previousScreens: [UserViewSnapshot.PreviousScreen] = []
  private var showHandlers: [ShowHandler] = []

  public convenience init(app: MortiseApp = .host) {
    self.init(app: app, now: { Date() })
  }

  init(app: MortiseApp, now: @escaping () -> Date) {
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

  public func onShowItem(ofKind kindName: String, describedAs description: String, perform show: @escaping ShowItem) {
    let kind = UserViewShowableKind(name: kindName, description: description)

    showHandlers.removeAll { $0.kind.name == kindName }
    showHandlers.append(ShowHandler(kind: kind, show: show))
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

  func showItem(ofKind kindName: String, id: String) async throws {
    guard let handler = showHandlers.first(where: { $0.kind.name == kindName }) else {
      throw UserViewRefusal(UserViewShowableKind.messageForUnknownKind(kindName, in: app, knowing: showableKinds))
    }

    try await handler.show(id)
  }
}
