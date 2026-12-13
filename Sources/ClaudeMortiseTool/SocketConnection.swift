import ClaudeMortise
import Darwin
import Foundation

nonisolated enum SocketConnection {
  static func exchange(_ request: Data, with path: String, readTimeout: Duration) throws -> Data {
    let maxSize = AppSocketContract.maxMessageSize
    guard request.count <= maxSize else {
      throw ToolFailure("The command is too large (\(request.count) bytes, at most \(maxSize)).")
    }

    let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
    guard socketFD >= 0 else { throw failure("Could not open a socket") }

    defer { close(socketFD) }

    try failClosedConnectionWritesWithEPIPENotSIGPIPE(socketFD)
    try setReadTimeoutBeforeWriteShutdownForbidsIt(socketFD, readTimeout)
    try connect(socketFD, to: path)
    try writeAll(request, to: socketFD)
    shutdown(socketFD, SHUT_WR)

    let reply = try readAll(from: socketFD)
    guard !reply.isEmpty else { throw ToolFailure("The app closed the connection without a reply.") }

    return reply
  }

  private static func connect(_ socketFD: Int32, to path: String) throws {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)

    let pathBytes = path.utf8CString
    guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      throw ToolFailure("The socket path is too long: \(path)")
    }

    _ = withUnsafeMutablePointer(to: &address.sun_path) { sunPath in
      pathBytes.withUnsafeBufferPointer { memcpy(sunPath, $0.baseAddress!, $0.count) }
    }

    let addressLength = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
    let connected = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socketFD, $0, addressLength) }
    }

    guard connected == 0 else {
      let code = errno
      let sandboxHint =
        code == EPERM || code == EACCES
        ? " A sandbox likely blocked it; run the command from an unsandboxed shell." : ""
      throw ToolFailure("Could not connect to \(path): \(String(cString: strerror(code))).\(sandboxHint)")
    }
  }

  private static func writeAll(_ data: Data, to socketFD: Int32) throws {
    try data.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress else { return }

      var totalWritten = 0
      while totalWritten < data.count {
        let written = write(socketFD, base.advanced(by: totalWritten), data.count - totalWritten)
        if written < 0, errno == EINTR { continue }

        guard written > 0 else {
          throw errno == EPIPE
            ? ToolFailure("The app closed the connection before the command was sent.")
            : failure("Could not send the command")
        }

        totalWritten += written
      }
    }
  }

  private static func readAll(from socketFD: Int32) throws -> Data {
    var reply = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let bytesRead = buffer.withUnsafeMutableBufferPointer { Darwin.read(socketFD, $0.baseAddress, $0.count) }
      if bytesRead == 0 { return reply }

      if bytesRead > 0 {
        reply.append(contentsOf: buffer.prefix(bytesRead))
        continue
      }

      switch errno {
      case EINTR: continue
      case EAGAIN, EWOULDBLOCK: throw ToolFailure("Timed out waiting for the app's reply.")
      default: throw failure("Could not read the app's reply")
      }
    }
  }

  private static func failClosedConnectionWritesWithEPIPENotSIGPIPE(_ socketFD: Int32) throws {
    var enabled: Int32 = 1
    guard setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0
    else { throw failure("Could not set up the socket") }
  }

  private static func setReadTimeoutBeforeWriteShutdownForbidsIt(_ socketFD: Int32, _ readTimeout: Duration) throws {
    var timeout = timeval(tv_sec: Int(readTimeout.components.seconds), tv_usec: 0)
    guard setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
    else { throw failure("Could not set up the socket") }
  }

  private static func failure(_ action: String) -> ToolFailure {
    ToolFailure("\(action): \(String(cString: strerror(errno))).")
  }
}
