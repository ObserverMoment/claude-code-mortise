import ClaudeMortise
import Darwin
import Foundation

nonisolated struct SocketDirectory {
  enum SocketStatus: Equatable {
    case missing
    case trusted
    case refused
  }

  let path: String

  func closeToOtherAccounts() throws {
    let uid = getuid()
    guard case .success(let info) = Self.lstatInfo(path),
      AppSocketContract.directoryTrust(mode: info.st_mode, owner: info.st_uid, uid: uid) == .needsTightening
    else { return }

    guard chmod(path, 0o700) == 0 else { throw Self.errorOfCallThatJustFailed }
  }

  func liveSockets() throws -> [String] {
    let uid = getuid()

    let directoryInfo: stat
    switch Self.lstatInfo(path) {
    case .success(let info): directoryInfo = info
    case .failure(let error) where error.code == .ENOENT: return []
    case .failure(let error): throw error
    }

    let trust = AppSocketContract.directoryTrust(mode: directoryInfo.st_mode, owner: directoryInfo.st_uid, uid: uid)
    guard trust != .untrusted else {
      throw ToolFailure(
        "Refusing \(path): it is not a folder you own. If another account owns it, remove it with sudo or restart.")
    }

    return try FileManager.default.contentsOfDirectory(atPath: path).sorted().compactMap { entry in
      let socket = "\(path)/\(entry)"
      guard let pid = AppSocketContract.pid(fromSocketFileName: entry),
        case .success(let info) = Self.lstatInfo(socket),
        Self.isOwnedSocket(mode: info.st_mode, owner: info.st_uid, uid: uid),
        Self.isRunning(pid)
      else { return nil }

      return socket
    }
  }

  static func status(ofSocket path: String) -> SocketStatus {
    let uid = getuid()

    let socketInfo: stat
    switch lstatInfo(path) {
    case .success(let info): socketInfo = info
    case .failure(let error) where error.code == .ENOENT: return .missing
    case .failure: return .refused
    }

    let parent = (path as NSString).deletingLastPathComponent
    guard isOwnedSocket(mode: socketInfo.st_mode, owner: socketInfo.st_uid, uid: uid),
      case .success(let parentInfo) = lstatInfo(parent),
      AppSocketContract.directoryTrust(mode: parentInfo.st_mode, owner: parentInfo.st_uid, uid: uid) == .trusted
    else { return .refused }

    return .trusted
  }

  static func isAlive(_ socket: String) -> Bool {
    guard let pid = AppSocketContract.pid(fromSocketFileName: (socket as NSString).lastPathComponent) else {
      return false
    }

    return isRunning(pid)
  }

  static func isOwnedSocket(mode: mode_t, owner: uid_t, uid: uid_t) -> Bool {
    mode & S_IFMT == S_IFSOCK && owner == uid
  }

  static func isRunning(_ pid: pid_t) -> Bool {
    let probeErrno = kill(pid, 0) == 0 ? 0 : errno
    let existsButCannotBeSignalled = probeErrno == EPERM
    return probeErrno == 0 || existsButCannotBeSignalled
  }

  private static func lstatInfo(_ path: String) -> Result<stat, POSIXError> {
    var info = stat()
    guard lstat(path, &info) == 0 else { return .failure(errorOfCallThatJustFailed) }

    return .success(info)
  }

  private static var errorOfCallThatJustFailed: POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
