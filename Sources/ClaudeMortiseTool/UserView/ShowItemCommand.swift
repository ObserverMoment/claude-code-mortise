import ArgumentParser
import ClaudeMortise

public nonisolated struct ShowItemCommand: ParsableCommand {
  public static let configuration = CommandConfiguration(
    commandName: "show",
    abstract: "Show the user one item in the app, such as the one you are talking about.",
    discussion: """
      Moves the app to the item, so the user sees it beside this terminal. Give the item's kind and id; --list \
      prints the kinds the running app can show. The "Open" and "Selected" lines of the user-view note use the \
      same kinds and ids.

      It only navigates. It never changes, saves, posts or deletes anything, and the keyboard stays in the \
      terminal. Use it when the user asks to see something, or when showing the item you mention helps them. Do \
      not move the app repeatedly while the user is reading.

      The app refuses, and says why, when moving would disturb the user, such as during unsaved work. Tell the \
      user the reason instead of trying again. It fails if the app is not running and never starts it.
      """
  )

  @Argument(help: "The kind of item, from --list.")
  var kind: String?

  @Argument(help: "The item's id.")
  var id: String?

  @Flag(name: .customLong("list"), help: "List the kinds of item the running app can show.")
  var listsKinds = false

  @OptionGroup var dryRun: DryRunOption
  @OptionGroup var output: JSONOutputOption

  public init() {}

  public func validate() throws {
    let namesAnItem = kind != nil && id != nil
    let namesNothing = kind == nil && id == nil
    guard listsKinds ? namesNothing : namesAnItem else {
      throw ValidationError("Give an item's kind and id, or --list alone.")
    }
  }

  public func run() throws {
    let socket = AppSocket(app: .host)

    guard let kind, let id else {
      return try output.print(ShowableKindList(kinds: socket.showableKinds()))
    }

    if dryRun.isOn {
      try socket.checkThatItemsCanBeShown(ofKind: kind)
    } else {
      try socket.showItem(ofKind: kind, id: id)
    }

    try output.print(ShownItem(app: socket.app.name, kind: kind, id: id, isPreview: dryRun.isOn))
  }
}

nonisolated struct ShowableKindList: ToolOutput {
  let kinds: [UserViewShowableKind]

  var text: String {
    guard !kinds.isEmpty else { return "The app has no items it can show." }

    return kinds.map { "\($0.kind)\t\($0.description)" }.joined(separator: "\n")
  }
}

nonisolated struct ShownItem: ToolOutput {
  let app: String
  let kind: String
  let id: String
  let isPreview: Bool

  var text: String {
    isPreview
      ? "\(app) would be asked to show \(kind) \(id). It can still refuse."
      : "\(app) now shows \(kind) \(id)."
  }
}
