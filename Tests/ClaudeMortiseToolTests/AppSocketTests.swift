import ConcurrencyExtras
import Darwin
import Foundation
import Testing

@testable import ClaudeMortise
@testable import ClaudeMortiseTool

@MainActor
struct AppSocketTests {
  nonisolated static let socket = AppSocket(app: MortiseApp(name: "Notes", toolName: "notes"))

  @Test func readsTheRowsOfAQueryReply() throws {
    let reply = Data(#"{"ok":true,"data":[{"id":"1","name":"first"},{"id":"2"}]}"#.utf8)

    #expect(try Self.socket.rows(in: reply) == [["id": "1", "name": "first"], ["id": "2"]])
  }

  @Test func readsAnEmptyQueryReplyAsNoRows() throws {
    #expect(try Self.socket.rows(in: Data(#"{"ok":true,"data":[]}"#.utf8)).isEmpty)
  }

  @Test func readsTheCreatedIDOfACommandReply() throws {
    #expect(try Self.socket.createdID(in: Data(#"{"ok":true,"id":"tab-7"}"#.utf8)) == "tab-7")
  }

  @Test func aCommandReplyWithoutAnIDCreatedNothing() throws {
    #expect(try Self.socket.createdID(in: Data(#"{"ok":true}"#.utf8)) == nil)
  }

  @Test func throwsTheErrorTheAppReplied() {
    let reply = Data(#"{"ok":false,"error":"Unknown query: tabs"}"#.utf8)

    #expect(throws: ToolFailure("Unknown query: tabs")) { try Self.socket.rows(in: reply) }
    #expect(throws: ToolFailure("Unknown query: tabs")) { try Self.socket.createdID(in: reply) }
  }

  @Test func aFailureWithoutAnErrorSaysTheAppRefused() {
    #expect(throws: ToolFailure("Notes refused the command.")) {
      try Self.socket.createdID(in: Data(#"{"ok":false}"#.utf8))
    }
  }

  @Test(arguments: ["not json", "[]", #"{"data":[]}"#, #"{"ok":"yes"}"#])
  func throwsOnAReplyItCannotRead(reply: String) {
    let unreadable = ToolFailure("Notes sent a reply this command cannot read.")

    #expect(throws: unreadable) { try Self.socket.rows(in: Data(reply.utf8)) }
    #expect(throws: unreadable) { try Self.socket.createdID(in: Data(reply.utf8)) }
  }

  @Test(arguments: [#"{"ok":true}"#, #"{"ok":true,"data":{}}"#, #"{"ok":true,"data":[{"count":3}]}"#])
  func throwsOnAQueryReplyWhoseRowsAreNotStrings(reply: String) {
    #expect(throws: ToolFailure("Notes sent a reply this command cannot read.")) {
      try Self.socket.rows(in: Data(reply.utf8))
    }
  }

  @Test func aQueryThatMayNotLaunchTheAppFailsWhenItIsNotRunning() {
    let name = "Mortise Absent \(UUID().uuidString)"
    let socket = AppSocket(app: MortiseApp(name: name, toolName: "absent"))

    #expect(throws: ToolFailure("\(name) is not running.")) {
      try socket.query("notes", launchesApp: false)
    }
  }

  @Test func queriesAndCommandsReachTheRunningApp() async throws {
    let app = Self.appOfItsOwn()
    let server = try Self.server(for: app)
    defer { Self.stop(server, of: app) }

    let receivedParameters = LockIsolated<[String: String]>([:])
    server.onQuery = { resource, parameters, reply in
      receivedParameters.setValue(parameters)
      reply.succeed(rows: [["resource": resource]])
    }
    server.onDeeplink = { url, reply in reply.succeed(createdID: url.lastPathComponent) }

    let socket = AppSocket(app: app)
    let rows = try await Self.offTheMainActor { try socket.query("notes", parameters: ["folder": "inbox"]) }
    let createdID = try await Self.offTheMainActor { try socket.send(deeplink: "example://notes/new") }

    #expect(rows == [["resource": "notes"]])
    #expect(receivedParameters.value == ["folder": "inbox"])
    #expect(createdID == "new")
  }

  @Test func theToolReadsTheViewTheAppReported() async throws {
    let app = Self.appOfItsOwn()
    let server = try Self.server(for: app)
    defer { Self.stop(server, of: app) }
    let bindings = UserViewBindings(app: app, now: { Date(timeIntervalSince1970: 1_000) })
    bindings.navigated(to: ["Inbox"])
    bindings.navigated(to: ["Note"])
    bindings.opened(UserViewItem(kind: "note", id: "n-1", title: "Shopping", detail: "line 4"))
    server.userViewBindings = bindings

    let snapshot = try await Self.offTheMainActor { try AppSocket(app: app).userView() }

    #expect(snapshot == bindings.snapshot())
  }

  @Test func showReachesTheHandlerAndAPreviewDoesNot() async throws {
    let app = Self.appOfItsOwn()
    let server = try Self.server(for: app)
    defer { Self.stop(server, of: app) }
    let shown = LockIsolated<[String]>([])
    let bindings = UserViewBindings(app: app)
    bindings.onShowItem(ofKind: "note", describedAs: "A note, by id") { id in shown.withValue { $0.append(id) } }
    server.userViewBindings = bindings

    let kinds = try await Self.offTheMainActor { try AppSocket(app: app).showableKinds() }
    try await Self.offTheMainActor { try AppSocket(app: app).showItem(ofKind: "note", id: "n-1", isPreview: true) }
    #expect(kinds == [UserViewShowableKind(name: "note", description: "A note, by id")])
    #expect(shown.value.isEmpty)

    try await Self.offTheMainActor { try AppSocket(app: app).showItem(ofKind: "note", id: "n-1", isPreview: false) }
    #expect(shown.value == ["n-1"])
  }

  @Test func showCarriesTheReasonAHandlerRefused() async throws {
    let app = Self.appOfItsOwn()
    let server = try Self.server(for: app)
    defer { Self.stop(server, of: app) }
    let bindings = UserViewBindings(app: app)
    bindings.onShowItem(ofKind: "note", describedAs: "A note") { _ in throw UserViewRefusal("That note is locked.") }
    server.userViewBindings = bindings

    await #expect(throws: ToolFailure("That note is locked.")) {
      try await Self.offTheMainActor { try AppSocket(app: app).showItem(ofKind: "note", id: "n-1", isPreview: false) }
    }
  }

  @Test(arguments: [true, false])
  func showingAnUnknownKindNamesTheKnownOnes(isPreview: Bool) async throws {
    let app = Self.appOfItsOwn()
    let server = try Self.server(for: app)
    defer { Self.stop(server, of: app) }
    let bindings = UserViewBindings(app: app)
    bindings.onShowItem(ofKind: "note", describedAs: "A note") { _ in }
    server.userViewBindings = bindings

    let unknownKind = ToolFailure("\(app.name) cannot show an item of kind \"tag\". It can show: note.")
    await #expect(throws: unknownKind) {
      try await Self.offTheMainActor {
        try AppSocket(app: app).showItem(ofKind: "tag", id: "red", isPreview: isPreview)
      }
    }
  }

  @Test(arguments: ["mortise.user-view", "mortise.showable-kinds", "mortise.show-item", "mortise.not-yet-known"])
  func aQueryOfThePackagesOwnNeverReachesTheAppsHandler(query: String) async throws {
    let app = Self.appOfItsOwn()
    let server = try Self.server(for: app)
    defer { Self.stop(server, of: app) }
    let queriesTheAppSaw = LockIsolated<[String]>([])
    server.onQuery = { resource, _, reply in
      queriesTheAppSaw.withValue { $0.append(resource) }
      reply.succeed(rows: [])
    }
    server.userViewBindings = UserViewBindings(app: app)

    _ = try? await Self.offTheMainActor { try AppSocket(app: app).query(query) }

    #expect(queriesTheAppSaw.value.isEmpty)
  }

  @Test func neitherTheViewNorShowStartsAnAppThatIsNotRunning() {
    let absent = MortiseApp(
      name: "\(UUID().uuidString) Absent", toolName: "absent", bundleURL: URL(filePath: "/nonexistent/Absent.app"))
    let socket = AppSocket(app: absent)
    let notRunning = ToolFailure("\(absent.name) is not running.")

    #expect(throws: notRunning) { try socket.userView() }
    #expect(throws: notRunning) { try socket.showableKinds() }
    #expect(throws: notRunning) { try socket.showItem(ofKind: "note", id: "n-1", isPreview: false) }
  }

  @Test func anAppWithoutBindingsRefusesInsteadOfAskingItsOwnHandler() async throws {
    let app = Self.appOfItsOwn()
    let server = try Self.server(for: app)
    defer { Self.stop(server, of: app) }
    server.onQuery = { _, _, reply in reply.succeed(rows: []) }

    await #expect(throws: ToolFailure("This app does not share what the user is looking at.")) {
      try await Self.offTheMainActor { try AppSocket(app: app).userView() }
    }
  }

  @Test func anAppThatHasReportedNothingYetGivesNoView() async throws {
    let app = Self.appOfItsOwn()
    let server = try Self.server(for: app)
    defer { Self.stop(server, of: app) }
    server.userViewBindings = UserViewBindings(app: app)

    await #expect(throws: ToolFailure("The app has not said what the user is looking at yet.")) {
      try await Self.offTheMainActor { try AppSocket(app: app).userView() }
    }
  }

  private static func appOfItsOwn() -> MortiseApp {
    let startOfTheSocketFolderName = UUID().uuidString
    return MortiseApp(name: "\(startOfTheSocketFolderName) Mortise Test", toolName: "test")
  }

  private static func server(for app: MortiseApp) throws -> AppSocketServer {
    let path = "\(app.socketDirectory)/\(AppSocketContract.socketFileName(pid: getpid()))"
    let server = AppSocketServer(socketPath: path, prunesStaleSockets: false)
    try #require(server.socketPath == path)

    return server
  }

  private static func stop(_ server: AppSocketServer, of app: MortiseApp) {
    server.shutdown()
    try? FileManager.default.removeItem(atPath: app.socketDirectory)
  }

  private nonisolated static func offTheMainActor<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(with: Result { try work() })
      }
    }
  }
}
