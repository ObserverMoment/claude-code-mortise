import Darwin
import Foundation
import Testing

@testable import ClaudeMortise
@testable import ClaudeMortiseTool

@MainActor
struct SocketDirectoryTests {
  @Test func listsOnlyLiveSocketsAndClosesTheFolderToOtherAccounts() throws {
    let directory = "/tmp/mortise-\(getpid())-\(UInt16.random(in: 0...UInt16.max))"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try #require(chmod(directory, 0o755) == 0)
    defer { try? FileManager.default.removeItem(atPath: directory) }

    for fixture in ["pid-999999999", "pid-abc", "pid-0", "garbage", "pid-\(getpid())"] {
      try #require(FileManager.default.createFile(atPath: "\(directory)/\(fixture)", contents: nil))
    }

    // launchd's pid 1 belongs to root, so probing it fails with EPERM, just like a sandboxed probe of the app.
    let server = AppSocketServer(socketPath: "\(directory)/pid-1", prunesStaleSockets: false)
    defer { server.shutdown() }
    try #require(server.socketPath == "\(directory)/pid-1")

    let socketDirectory = SocketDirectory(path: directory)
    try socketDirectory.closeToOtherAccounts()
    #expect(try socketDirectory.liveSockets() == ["\(directory)/pid-1"])

    var info = stat()
    try #require(lstat(directory, &info) == 0)
    #expect(info.st_mode & 0o777 == 0o700)
  }

  @Test func aTabsSocketIsTrustedOnlyWhenItIsOursInAPrivateFolder() throws {
    let directory = "/tmp/mortise-\(getpid())-\(UInt16.random(in: 0...UInt16.max))"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try #require(chmod(directory, 0o700) == 0)
    defer { try? FileManager.default.removeItem(atPath: directory) }

    let server = AppSocketServer(socketPath: "\(directory)/pid-1", prunesStaleSockets: false)
    defer { server.shutdown() }
    let socket = try #require(server.socketPath)
    let plainFile = "\(directory)/pid-2"
    try #require(FileManager.default.createFile(atPath: plainFile, contents: nil))

    #expect(SocketDirectory.status(ofSocket: socket) == .trusted)
    #expect(SocketDirectory.status(ofSocket: "\(directory)/pid-3") == .missing)
    #expect(SocketDirectory.status(ofSocket: plainFile) == .refused)

    try #require(chmod(directory, 0o755) == 0)
    #expect(SocketDirectory.status(ofSocket: socket) == .refused, "another account could swap a socket in this folder")
  }

  @Test func aMissingFolderMeansNoAppIsRunning() throws {
    #expect(try SocketDirectory(path: "/tmp/mortise-missing-\(UUID())").liveSockets().isEmpty)
  }
}
