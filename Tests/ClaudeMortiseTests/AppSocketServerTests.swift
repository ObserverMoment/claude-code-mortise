import ConcurrencyExtras
import Darwin
import Foundation
import Testing

@testable import ClaudeMortise

@MainActor
struct AppSocketServerTests {
  @Test func nonJSONPayloadIsRejected() {
    let raw = "wt \(UUID().uuidString) \(UUID().uuidString) 1"
    #expect(AppSocketServer.parse(data: Data(raw.utf8)) == nil)
  }

  @Test func emptyInputReturnsNil() {
    #expect(AppSocketServer.parse(data: Data()) == nil)
  }

  @Test func whitespaceOnlyInputReturnsNil() {
    #expect(AppSocketServer.parse(data: Data("   \n  \n  ".utf8)) == nil)
  }

  @Test func parsesValidCommandMessage() {
    let json = #"{"deeplink":"example://settings/agents"}"#
    let request = AppSocketServer.parse(data: Data(json.utf8))

    #expect(request == .command(deeplinkURL: URL(string: "example://settings/agents")!))
  }

  @Test func rejectsCommandWithoutAScheme() {
    let json = #"{"deeplink":"settings/agents"}"#
    #expect(AppSocketServer.parse(data: Data(json.utf8)) == nil)
  }

  @Test func parsesValidQueryMessage() {
    let json = #"{"query":"worktrees"}"#
    let request = AppSocketServer.parse(data: Data(json.utf8))

    #expect(request == .query(resource: "worktrees", parameters: [:]))
  }

  @Test func parsesQueryMessageWithParameters() {
    let json = #"{"query":"tabs","worktreeID":"/tmp/repo/wt-1","limit":5,"all":true}"#
    let request = AppSocketServer.parse(data: Data(json.utf8))

    #expect(
      request == .query(resource: "tabs", parameters: ["worktreeID": "/tmp/repo/wt-1"]),
      "only top-level strings are parameters")
  }

  @Test func rejectsRequestWithBothQueryAndDeeplink() {
    let json = #"{"query":"worktrees","deeplink":"example://settings/agents"}"#
    #expect(AppSocketServer.parse(data: Data(json.utf8)) == nil)
  }

  @Test func rejectsQueryWhoseResourceIsNotAString() {
    let json = #"{"query":7}"#
    #expect(AppSocketServer.parse(data: Data(json.utf8)) == nil)
  }

  @Test func rejectsCommandWithMalformedJSON() {
    let json = #"{"not_deeplink":"example://test"}"#
    #expect(AppSocketServer.parse(data: Data(json.utf8)) == nil)
  }

  @Test func rejectsJSONWithNeitherQueryNorDeeplink() {
    let json = #"{"foo":"bar"}"#
    #expect(AppSocketServer.parse(data: Data(json.utf8)) == nil)
  }

  @Test func readPayloadDropsAClientThatSendsMoreThanItsCap() {
    let pastTheCap = 300_000
    var sent = 0
    let payload = AppSocketServer.readPayload(from: -1) { _, buffer in
      guard sent < pastTheCap else { return 0 }

      let count = min(buffer.count, pastTheCap - sent)
      for index in 0..<count { buffer[index] = UInt8(ascii: "a") }
      sent += count
      return count
    }
    #expect(payload == nil)
  }

  @Test func readPayloadReturnsNilOnReadError() {
    let payload = AppSocketServer.readPayload(from: -1) { _, _ in
      errno = EIO
      return -1
    }
    #expect(payload == nil)
  }

  @Test func acceptLoopDispatchesCommandAndWritesResponse() async throws {
    let path = "/tmp/mortise-tests/\(UUID().uuidString)"
    let server = AppSocketServer(socketPath: path, prunesStaleSockets: false)
    #expect(server.socketPath == path)

    let received = LockIsolated<URL?>(nil)
    let closesOnExec = LockIsolated(false)
    let ignoresSIGPIPE = LockIsolated(false)
    server.onDeeplink = { url, reply in
      let clientFD = reply.clientFD
      received.setValue(url)
      closesOnExec.setValue(fcntl(clientFD, F_GETFD) & FD_CLOEXEC != 0)

      var noSIGPIPE: Int32 = 0
      var length = socklen_t(MemoryLayout<Int32>.size)
      _ = getsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSIGPIPE, &length)
      let isNoSIGPIPESet = noSIGPIPE != 0
      ignoresSIGPIPE.setValue(isNoSIGPIPESet)

      reply.succeed()
    }

    let payload = #"{"deeplink":"example://settings/agents"}"#
    let response = try #require(await Self.sendAndReceive(path: path, payload: payload))

    #expect(response.contains(#""ok":true"#))
    #expect(received.value?.scheme == "example")
    #expect(closesOnExec.value, "a shell spawned while the command runs must not inherit the connection")
    #expect(ignoresSIGPIPE.value, "a late reply to a CLI that already left must not kill the app")
    server.shutdown()
  }

  @Test func commandWithoutHandlerGetsNotReadyResponse() async throws {
    let path = "/tmp/mortise-tests/\(UUID().uuidString)"
    let server = AppSocketServer(socketPath: path, prunesStaleSockets: false)
    #expect(server.socketPath == path)

    let payload = #"{"deeplink":"example://settings/agents"}"#
    let response = try #require(await Self.sendAndReceive(path: path, payload: payload))

    #expect(response.contains(#""ok":false"#))
    #expect(response.contains("Not ready."))
    server.shutdown()
  }

  @Test func acceptLoopDispatchesQueryAndWritesRows() async throws {
    let path = "/tmp/mortise-tests/\(UUID().uuidString)"
    let server = AppSocketServer(socketPath: path, prunesStaleSockets: false)
    #expect(server.socketPath == path)

    let receivedResource = LockIsolated<String?>(nil)
    let receivedParameters = LockIsolated<[String: String]>([:])
    server.onQuery = { resource, parameters, reply in
      receivedResource.setValue(resource)
      receivedParameters.setValue(parameters)
      reply.succeed(rows: [["id": "1", "name": "first"], ["id": "2"]])
    }

    let payload = #"{"query":"tabs","worktreeID":"wt-1"}"#
    let response = try #require(await Self.sendAndReceive(path: path, payload: payload))

    let json = try #require(try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
    #expect(json["ok"] as? Bool == true)
    #expect(json["data"] as? [[String: String]] == [["id": "1", "name": "first"], ["id": "2"]])
    #expect(receivedResource.value == "tabs")
    #expect(receivedParameters.value == ["worktreeID": "wt-1"])
    server.shutdown()
  }

  @Test func queryWithoutHandlerIsToldTheAppAnswersNoQueries() async throws {
    let path = "/tmp/mortise-tests/\(UUID().uuidString)"
    let server = AppSocketServer(socketPath: path, prunesStaleSockets: false)
    #expect(server.socketPath == path)
    server.onDeeplink = { _, reply in reply.succeed() }

    let response = try #require(await Self.sendAndReceive(path: path, payload: #"{"query":"tabs"}"#))

    let json = try #require(try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
    #expect(json["ok"] as? Bool == false)
    #expect(json["error"] as? String == "This app answers no queries.")
    server.shutdown()
  }

  @Test func commandReplyCarriesTheCreatedID() async throws {
    let path = "/tmp/mortise-tests/\(UUID().uuidString)"
    let server = AppSocketServer(socketPath: path, prunesStaleSockets: false)
    #expect(server.socketPath == path)
    server.onDeeplink = { _, reply in reply.succeed(createdID: "tab-7") }

    let payload = #"{"deeplink":"example://tabs/new"}"#
    let response = try #require(await Self.sendAndReceive(path: path, payload: payload))

    let json = try #require(try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
    #expect(json["ok"] as? Bool == true)
    #expect(json["id"] as? String == "tab-7")
    #expect(json.count == 2)
    server.shutdown()
  }

  @Test func plainSuccessReplyHasNoIDOrData() async throws {
    let path = "/tmp/mortise-tests/\(UUID().uuidString)"
    let server = AppSocketServer(socketPath: path, prunesStaleSockets: false)
    #expect(server.socketPath == path)
    server.onDeeplink = { _, reply in reply.succeed() }

    let payload = #"{"deeplink":"example://tabs/new"}"#
    let response = try #require(await Self.sendAndReceive(path: path, payload: payload))

    #expect(response == #"{"ok":true}"#)
    server.shutdown()
  }

  @Test func malformedJSONRequestGetsMalformedResponse() async throws {
    let path = "/tmp/mortise-tests/\(UUID().uuidString)"
    let server = AppSocketServer(socketPath: path, prunesStaleSockets: false)
    #expect(server.socketPath == path)
    server.onDeeplink = { _, reply in reply.succeed() }
    server.onQuery = { _, _, reply in reply.succeed(rows: []) }

    let payload = #"{"query":"tabs","deeplink":"example://tabs/new"}"#
    let response = try #require(await Self.sendAndReceive(path: path, payload: payload))

    #expect(response.contains(#""ok":false"#))
    #expect(response.contains("Malformed request."))
    server.shutdown()
  }

  @Test func shutdownRemovesSocketAndRefusesNewConnections() async throws {
    let path = "/tmp/mortise-tests/\(UUID().uuidString)"
    let server = AppSocketServer(socketPath: path, prunesStaleSockets: false)
    #expect(server.socketPath == path)

    server.shutdown()

    #expect(server.socketPath == nil)
    #expect(!FileManager.default.fileExists(atPath: path))
    let response = await Self.sendAndReceive(path: path, payload: "{}")
    #expect(response == nil)
  }

  private nonisolated static func sendAndReceive(path: String, payload: String) async -> String? {
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        let clientFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard clientFD >= 0 else {
          continuation.resume(returning: nil)
          return
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)

        let pathBytes = path.utf8CString
        guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
          close(clientFD)
          continuation.resume(returning: nil)
          return
        }

        _ = withUnsafeMutablePointer(to: &addr.sun_path) { sunPath in
          pathBytes.withUnsafeBufferPointer { buffer in
            memcpy(sunPath, buffer.baseAddress!, buffer.count)
          }
        }

        let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
        let connected = withUnsafePointer(to: &addr) { pointer in
          pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            Darwin.connect(clientFD, sockaddrPointer, addrLen)
          }
        }

        guard connected == 0 else {
          close(clientFD)
          continuation.resume(returning: nil)
          return
        }

        let bytes = Array(payload.utf8)
        _ = bytes.withUnsafeBufferPointer { buffer in
          write(clientFD, buffer.baseAddress, buffer.count)
        }

        // Half-close so the server's read-to-EOF loop completes while the response can still come back.
        Darwin.shutdown(clientFD, SHUT_WR)

        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
          let count = chunk.withUnsafeMutableBufferPointer { buffer in
            read(clientFD, buffer.baseAddress, buffer.count)
          }
          guard count > 0 else { break }

          data.append(contentsOf: chunk.prefix(count))
        }

        close(clientFD)
        continuation.resume(returning: String(data: data, encoding: .utf8))
      }
    }
  }

  @Test func boundSocketIsOwnerOnly() throws {
    let path = "/tmp/mortise-tests/\(UUID().uuidString)"
    let server = AppSocketServer(socketPath: path, prunesStaleSockets: false)
    defer { server.shutdown() }
    try #require(server.socketPath == path)

    var info = stat()
    try #require(lstat(path, &info) == 0)
    #expect(info.st_mode & S_IFMT == S_IFSOCK)
    #expect(info.st_mode & 0o777 == 0o600)
  }

  @Test func socketDirectoryTrustClassifiesTypeOwnerAndMode() {
    let uid = getuid()
    let trust = AppSocketContract.directoryTrust
    #expect(trust(S_IFDIR | 0o700, uid, uid) == .trusted)
    #expect(trust(S_IFDIR | 0o755, uid, uid) == .needsTightening)
    #expect(trust(S_IFDIR | 0o777, uid, uid) == .needsTightening)
    #expect(
      trust(S_IFDIR | 0o700, uid &+ 1, uid) == .untrusted,
      "another account's directory, even a private one, can swap the socket")
    #expect(trust(S_IFLNK | 0o777, uid, uid) == .untrusted, "lstat reports a symlink as S_IFLNK; it may point anywhere")
    #expect(trust(S_IFREG | 0o700, uid, uid) == .untrusted)
  }

  @Test func secureSocketDirectoryTightensOwnedLooseDirectory() throws {
    let directory = NSTemporaryDirectory() + "mortise-sec-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: directory) }
    try #require(chmod(directory, 0o755) == 0)

    #expect(AppSocketServer.secureSocketDirectory(directory))

    var info = stat()
    try #require(lstat(directory, &info) == 0)
    #expect(info.st_mode & 0o777 == 0o700)
  }

  @Test func secureSocketDirectoryRejectsSymlinkedDirectory() throws {
    let directory = NSTemporaryDirectory() + "mortise-sec-\(UUID().uuidString)"
    let link = directory + "-link"

    try FileManager.default.createDirectory(
      atPath: directory,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: directory)
    defer {
      try? FileManager.default.removeItem(atPath: link)
      try? FileManager.default.removeItem(atPath: directory)
    }

    #expect(!AppSocketServer.secureSocketDirectory(link))
    #expect(AppSocketServer.secureSocketDirectory(directory))
  }

  @Test func pruneRemovesDeadEntriesButKeepsUnsignalableAndMalformedOnes() throws {
    let directory = NSTemporaryDirectory() + "mortise-prune-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: directory) }

    let launchdReachableOnlyAsEPERM = "pid-1"
    let abovePidCeilingSoESRCH = "pid-999999999"
    let notAPidFile = "pid-abc"
    for name in [launchdReachableOnlyAsEPERM, abovePidCeilingSoESRCH, notAPidFile] {
      #expect(FileManager.default.createFile(atPath: "\(directory)/\(name)", contents: nil))
    }

    AppSocketServer.pruneStaleSocketFiles(in: directory)

    #expect(FileManager.default.fileExists(atPath: "\(directory)/\(launchdReachableOnlyAsEPERM)"))
    #expect(!FileManager.default.fileExists(atPath: "\(directory)/\(abovePidCeilingSoESRCH)"))
    #expect(FileManager.default.fileExists(atPath: "\(directory)/\(notAPidFile)"))
  }

  @Test func shutdownDropsTheHandlersSoALateConnectionIsNotReady() {
    let server = AppSocketServer(socketPath: "/tmp/mortise-tests/\(UUID().uuidString)", prunesStaleSockets: false)
    server.onDeeplink = { _, _ in }
    server.onQuery = { _, _, _ in }

    server.shutdown()

    #expect(server.onDeeplink == nil)
    #expect(server.onQuery == nil)
  }
}
