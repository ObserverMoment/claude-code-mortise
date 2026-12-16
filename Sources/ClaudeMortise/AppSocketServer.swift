import ConcurrencyExtras
import Darwin
import Foundation

private nonisolated let socketLogger = MortiseLogger("AppSocket")

public nonisolated struct AppSocketReply: Equatable, Sendable {
  let clientFD: Int32

  public func succeed() {
    AppSocketServer.sendCommandResponse(clientFD: clientFD, ok: true)
  }

  public func succeed(createdID: String) {
    AppSocketServer.sendCommandResponse(clientFD: clientFD, ok: true, createdID: createdID)
  }

  public func succeed(rows: [[String: String]]) {
    AppSocketServer.sendCommandResponse(clientFD: clientFD, ok: true, rows: rows)
  }

  public func fail(_ message: String) {
    AppSocketServer.sendCommandResponse(clientFD: clientFD, ok: false, error: message)
  }
}

@MainActor
public final class AppSocketServer {
  public private(set) var socketPath: String?
  public var onDeeplink: ((URL, AppSocketReply) -> Void)?
  public var onQuery: ((_ resource: String, _ parameters: [String: String], AppSocketReply) -> Void)?
  public var userViewBindings: UserViewBindings?

  private let listenStopped = LockIsolated(false)

  public convenience init(app: MortiseApp) {
    let directory = app.socketDirectory
    self.init(
      socketPath: "\(directory)/\(AppSocketContract.socketFileName(pid: ProcessInfo.processInfo.processIdentifier))",
      prunesStaleSockets: true)
  }

  init(socketPath path: String, prunesStaleSockets: Bool) {
    let directory = (path as NSString).deletingLastPathComponent

    do {
      try FileManager.default.createDirectory(
        atPath: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
    } catch {
      socketLogger.warning("Failed to create socket directory: \(error)")
      return
    }

    if prunesStaleSockets {
      guard Self.secureSocketDirectory(directory) else { return }

      Self.pruneStaleSocketFiles(in: directory)
    }

    unlink(path)
    guard startListening(path: path) else { return }

    socketPath = path
  }

  nonisolated static func secureSocketDirectory(_ directory: String) -> Bool {
    var info = stat()
    guard lstat(directory, &info) == 0 else {
      let lstatErrno = errno
      socketLogger.error("Failed to inspect socket directory \(directory): errno \(lstatErrno)")
      return false
    }

    let uid = getuid()
    switch AppSocketContract.directoryTrust(mode: info.st_mode, owner: info.st_uid, uid: uid) {
    case .trusted:
      return true

    case .needsTightening:
      guard chmod(directory, 0o700) == 0 else {
        let chmodErrno = errno
        socketLogger.error("Failed to restrict socket directory \(directory): errno \(chmodErrno)")
        return false
      }

      return true

    case .untrusted:
      socketLogger.error("Refusing socket directory \(directory): not a directory owned by uid \(uid)")
      return false
    }
  }

  nonisolated static func pruneStaleSocketFiles(in directory: String) {
    guard
      let entries = try? FileManager.default.contentsOfDirectory(atPath: directory)
    else { return }

    for entry in entries {
      guard let pid = AppSocketContract.pid(fromSocketFileName: entry) else { continue }

      let probeResult = kill(pid, 0)
      let probeErrno = errno
      guard probeResult != 0, probeErrno == ESRCH else { continue }

      let stalePath = "\(directory)/\(entry)"
      guard unlink(stalePath) == 0 else {
        socketLogger.error("Failed to prune stale socket \(entry): errno \(errno)")
        continue
      }

      socketLogger.info("Pruned stale socket: \(entry)")
    }
  }

  deinit {
    listenStopped.setValue(true)

    if let socketPath {
      unlink(socketPath)
    }
  }

  public func shutdown() {
    listenStopped.setValue(true)
    onDeeplink = nil
    onQuery = nil
    userViewBindings = nil

    if let socketPath {
      unlink(socketPath)
    }

    socketPath = nil
  }

  @discardableResult
  private func startListening(path: String) -> Bool {
    let socketFD = Self.createSocket(path: path)
    guard socketFD >= 0 else { return false }

    let stopped = listenStopped
    let thread = Thread { [weak self] in
      socketLogger.info("Listening on \(path)")
      defer { close(socketFD) }

      while !stopped.value {
        var pollFD = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pollFD, 1, 200)
        if ready < 0 {
          guard errno == EINTR else {
            socketLogger.warning("poll() failed: \(String(cString: strerror(errno)))")
            unlink(path)

            Task { @MainActor [weak self] in
              self?.socketPath = nil
            }
            break
          }

          continue
        }

        guard ready > 0 else { continue }

        guard let message = Self.acceptAndParse(socketFD: socketFD) else {
          continue
        }

        Task { @MainActor [weak self] in
          Self.dispatch(message: message, to: self)
        }
      }
    }
    thread.name = "claude-mortise.app-socket"
    thread.start()
    return true
  }

  private static func dispatch(message: Message, to server: AppSocketServer?) {
    let reply = AppSocketReply(clientFD: message.clientFD)

    switch message.request {
    case .command(let deeplinkURL):
      guard let handler = server?.onDeeplink else { return reply.fail("Not ready.") }

      handler(deeplinkURL, reply)

    case .query(let resource, let parameters)
    where resource.hasPrefix(UserViewSocketContract.prefixOfQueriesThePackageAnswers):
      guard let bindings = server?.userViewBindings else {
        return reply.fail("This app does not share what the user is looking at.")
      }

      answer(resource, parameters, from: bindings, with: reply)

    case .query(let resource, let parameters):
      guard let handler = server?.onQuery else { return reply.fail("This app answers no queries.") }

      handler(resource, parameters, reply)
    }
  }

  private static func answer(
    _ query: String, _ parameters: [String: String], from bindings: UserViewBindings, with reply: AppSocketReply
  ) {
    Task {
      do {
        reply.succeed(rows: try await bindings.answer(query: query, parameters: parameters))
      } catch {
        reply.fail(error.localizedDescription)
      }
    }
  }

  private nonisolated static func writeAll(to fileDescriptor: Int32, data: Data) {
    data.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress else { return }

      var totalWritten = 0
      while totalWritten < data.count {
        let written = write(
          fileDescriptor, base.advanced(by: totalWritten), data.count - totalWritten)
        if written < 0 {
          guard errno == EINTR else {
            socketLogger.warning("write() failed: \(String(cString: strerror(errno)))")
            return
          }

          continue
        }

        guard written > 0 else { return }

        totalWritten += written
      }
    }
  }

  nonisolated static func setCloseOnExec(_ fileDescriptor: Int32) {
    let flags = fcntl(fileDescriptor, F_GETFD)
    guard flags != -1 else {
      socketLogger.warning("fcntl(F_GETFD) failed: \(String(cString: strerror(errno)))")
      return
    }

    guard fcntl(fileDescriptor, F_SETFD, flags | FD_CLOEXEC) != -1 else {
      socketLogger.warning("fcntl(F_SETFD) failed: \(String(cString: strerror(errno)))")
      return
    }
  }

  private nonisolated static func setNoSIGPIPE(_ fileDescriptor: Int32) {
    var enabled: Int32 = 1
    guard
      setsockopt(
        fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0
    else {
      socketLogger.warning("setsockopt(SO_NOSIGPIPE) failed: \(String(cString: strerror(errno)))")
      return
    }
  }

  private nonisolated static func shutdownAndClose(_ clientFD: Int32) {
    Darwin.shutdown(clientFD, SHUT_WR)
    close(clientFD)
  }

  private nonisolated static func createSocket(path: String) -> Int32 {
    let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
    guard socketFD >= 0 else {
      socketLogger.warning("socket() failed: \(String(cString: strerror(errno)))")
      return -1
    }

    setCloseOnExec(socketFD)

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)

    let pathBytes = path.utf8CString
    guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
      socketLogger.warning("Socket path too long: \(path)")
      close(socketFD)
      return -1
    }

    _ = withUnsafeMutablePointer(to: &addr.sun_path) { sunPath in
      pathBytes.withUnsafeBufferPointer { buffer in
        memcpy(sunPath, buffer.baseAddress!, buffer.count)
      }
    }

    let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
    let bindResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
        bind(socketFD, sockaddrPtr, addrLen)
      }
    }

    guard bindResult == 0 else {
      socketLogger.warning("bind() failed: \(String(cString: strerror(errno)))")
      close(socketFD)
      return -1
    }

    if chmod(path, 0o600) != 0 {
      socketLogger.warning("chmod(socket) failed: \(String(cString: strerror(errno)))")
    }

    guard listen(socketFD, 8) == 0 else {
      socketLogger.warning("listen() failed: \(String(cString: strerror(errno)))")
      close(socketFD)
      return -1
    }

    return socketFD
  }

  nonisolated enum Request: Equatable, Sendable {
    case command(deeplinkURL: URL)
    case query(resource: String, parameters: [String: String])
  }

  nonisolated struct Message: Equatable, Sendable {
    let request: Request
    let clientFD: Int32
  }

  nonisolated static func sendCommandResponse(
    clientFD: Int32,
    ok succeeded: Bool,
    error: String? = nil,
    createdID: String? = nil,
    rows: [[String: String]]? = nil
  ) {
    var json: [String: Any] = [AppSocketContract.succeededKey: succeeded]
    if let error { json[AppSocketContract.errorKey] = error }
    if let createdID { json[AppSocketContract.createdIDKey] = createdID }
    if let rows { json[AppSocketContract.dataKey] = rows }

    guard let data = try? JSONSerialization.data(withJSONObject: json) else {
      socketLogger.warning("Failed to encode command response")
      writeAll(
        to: clientFD, data: Data("{\"ok\":false,\"error\":\"Internal encoding error.\"}".utf8))
      shutdownAndClose(clientFD)
      return
    }

    writeAll(to: clientFD, data: data)
    shutdownAndClose(clientFD)
  }

  private nonisolated static func acceptAndParse(
    socketFD: Int32
  ) -> Message? {
    let clientFD = accept(socketFD, nil, nil)
    guard clientFD >= 0 else {
      let err = errno
      if err != EAGAIN, err != EWOULDBLOCK {
        socketLogger.warning("accept() failed: \(String(cString: strerror(err)))")
      }

      return nil
    }

    setCloseOnExec(clientFD)
    setNoSIGPIPE(clientFD)

    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    guard
      setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        == 0
    else {
      socketLogger.warning("setsockopt(SO_RCVTIMEO) failed: \(String(cString: strerror(errno)))")
      shutdownAndClose(clientFD)
      return nil
    }

    if setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) != 0 {
      socketLogger.warning("setsockopt(SO_SNDTIMEO) failed: \(String(cString: strerror(errno)))")
    }

    guard let data = readPayload(from: clientFD) else {
      shutdownAndClose(clientFD)
      return nil
    }

    guard let request = parse(data: data) else {
      if data.first == UInt8(ascii: "{") {
        sendCommandResponse(clientFD: clientFD, ok: false, error: "Malformed request.")
      } else {
        shutdownAndClose(clientFD)
      }

      return nil
    }

    return Message(request: request, clientFD: clientFD)
  }

  nonisolated static func readPayload(
    from clientFD: Int32,
    readChunk: (Int32, UnsafeMutableBufferPointer<UInt8>) -> Int = { fileDescriptor, buffer in
      guard let baseAddress = buffer.baseAddress else { return 0 }

      return Darwin.read(fileDescriptor, baseAddress, buffer.count)
    }
  ) -> Data? {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let bytesRead = buffer.withUnsafeMutableBufferPointer { buffer in
        readChunk(clientFD, buffer)
      }

      if bytesRead < 0 {
        let err = errno
        if err == EINTR { continue }

        socketLogger.warning("read() failed (\(err)): \(String(cString: strerror(err)))")
        return nil
      }

      if bytesRead == 0 { return data }
      data.append(contentsOf: buffer.prefix(bytesRead))

      if data.count > AppSocketContract.maxMessageSize {
        socketLogger.warning("Payload exceeded \(AppSocketContract.maxMessageSize) bytes, dropping connection")
        return nil
      }
    }
  }

  nonisolated static func parse(data: Data) -> Request? {
    guard let rawString = String(data: data, encoding: .utf8) else {
      socketLogger.warning("Dropped non-UTF8 CLI payload (\(data.count) bytes)")
      return nil
    }

    let raw = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else {
      socketLogger.debug("Dropped empty CLI payload")
      return nil
    }

    guard raw.hasPrefix("{") else {
      socketLogger.debug("Dropped non-JSON socket payload")
      return nil
    }

    return parseJSONMessage(data: data)
  }

  private nonisolated static func parseJSONMessage(data: Data) -> Request? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      socketLogger.warning("Failed to decode CLI message payload")
      return nil
    }

    switch (json[AppSocketContract.queryKey], json[AppSocketContract.deeplinkKey]) {
    case (let resource as String, nil):
      let parameters = json.filter { $0.key != AppSocketContract.queryKey }.compactMapValues { $0 as? String }
      return .query(resource: resource, parameters: parameters)

    case (nil, let deeplink as String):
      guard let url = URL(string: deeplink), url.scheme != nil else {
        socketLogger.warning("Invalid CLI deeplink URL: \(deeplink)")
        return nil
      }

      return .command(deeplinkURL: url)

    default:
      socketLogger.warning("CLI message needs one of a deeplink or a query")
      return nil
    }
  }
}
