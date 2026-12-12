import AppKit
import ConcurrencyExtras
import Darwin
import Dependencies
import Foundation
import Testing

@testable import ClaudeMortise

private enum ZmxWireFixture {
  static let esc: UInt8 = 0x1B
  static let bel: UInt8 = 0x07
  static let backslash: UInt8 = 0x5C
  static let openBracket: UInt8 = 0x5D

  static func frame(tag: UInt8, payload: [UInt8]) -> [UInt8] {
    header(tag: tag, declaredLength: UInt32(payload.count)) + payload
  }

  static func header(tag: UInt8, declaredLength: UInt32) -> [UInt8] {
    [
      tag,
      ZmxIPCFrame.protocolVersion,
      0, 0,
      UInt8(declaredLength & 0xFF),
      UInt8((declaredLength >> 8) & 0xFF),
      UInt8((declaredLength >> 16) & 0xFF),
      UInt8((declaredLength >> 24) & 0xFF),
    ]
  }

  static func oscBEL(_ code: Int, _ data: String) -> [UInt8] {
    var bytes: [UInt8] = [esc, openBracket]
    bytes.append(contentsOf: Array("\(code);\(data)".utf8))
    bytes.append(bel)
    return bytes
  }

  static func oscST(_ code: Int, _ data: String) -> [UInt8] {
    var bytes: [UInt8] = [esc, openBracket]
    bytes.append(contentsOf: Array("\(code);\(data)".utf8))
    bytes.append(contentsOf: [esc, backslash])
    return bytes
  }

  static func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }
}

@Suite(.serialized)
struct ZmxOSCScannerTests {
  @Test func extractsSingleBELTerminatedSequence() {
    var scanner = ZmxOSCScanner()
    let result = scanner.scan(ZmxWireFixture.oscBEL(9, "hello"))
    #expect(result == [ZmxOSCSequence(code: 9, payload: ZmxWireFixture.bytes("hello"))])
  }

  @Test func extractsSTTerminatedSequence() {
    var scanner = ZmxOSCScanner()
    let result = scanner.scan(ZmxWireFixture.oscST(0, "my title"))
    #expect(result == [ZmxOSCSequence(code: 0, payload: ZmxWireFixture.bytes("my title"))])
  }

  @Test func parsesCodeOnlySequenceWithoutSeparator() {
    var scanner = ZmxOSCScanner()
    var seq: [UInt8] = [ZmxWireFixture.esc, ZmxWireFixture.openBracket]
    seq.append(contentsOf: ZmxWireFixture.bytes("112"))
    seq.append(ZmxWireFixture.bel)

    let result = scanner.scan(seq)
    #expect(result == [ZmxOSCSequence(code: 112, payload: [])])
  }

  @Test func newSequenceInsideAnUnfinishedOneReplacesIt() {
    var scanner = ZmxOSCScanner()
    var bytes: [UInt8] = [ZmxWireFixture.esc, ZmxWireFixture.openBracket]
    bytes.append(contentsOf: ZmxWireFixture.bytes("0;unfinished title"))
    bytes.append(contentsOf: ZmxWireFixture.oscBEL(3008, "start=claude;event=idle"))

    let result = scanner.scan(bytes)
    #expect(result == [ZmxOSCSequence(code: 3008, payload: ZmxWireFixture.bytes("start=claude;event=idle"))])
  }

  @Test func reassemblesSequenceSplitByteByByte() {
    var scanner = ZmxOSCScanner()
    var collected: [ZmxOSCSequence] = []
    for byte in ZmxWireFixture.oscBEL(3008, "{\"event\":\"idle\"}") {
      collected.append(contentsOf: scanner.scan([byte]))
    }

    #expect(collected == [ZmxOSCSequence(code: 3008, payload: ZmxWireFixture.bytes("{\"event\":\"idle\"}"))])
  }

  @Test func reassemblesSTTerminatorSplitAcrossReads() {
    var scanner = ZmxOSCScanner()
    let full = ZmxWireFixture.oscST(7, "file:///tmp")
    let head = Array(full.dropLast())
    let tail = [full.last!]
    #expect(scanner.scan(head).isEmpty)
    let result = scanner.scan(tail)
    #expect(result == [ZmxOSCSequence(code: 7, payload: ZmxWireFixture.bytes("file:///tmp"))])
  }

  @Test func discardsInterleavedNonOSCBytes() {
    var scanner = ZmxOSCScanner()
    var stream = ZmxWireFixture.bytes("plain shell output\r\n")
    stream.append(contentsOf: ZmxWireFixture.oscBEL(9, "notify"))
    stream.append(contentsOf: ZmxWireFixture.bytes("more output"))

    let result = scanner.scan(stream)
    #expect(result == [ZmxOSCSequence(code: 9, payload: ZmxWireFixture.bytes("notify"))])
  }

  @Test func emitsMultipleSequencesInOneChunk() {
    var scanner = ZmxOSCScanner()
    var stream = ZmxWireFixture.oscBEL(0, "title")
    stream.append(contentsOf: ZmxWireFixture.oscST(3008, "busy"))
    stream.append(contentsOf: ZmxWireFixture.oscBEL(9, "done"))

    let result = scanner.scan(stream)
    #expect(
      result == [
        ZmxOSCSequence(code: 0, payload: ZmxWireFixture.bytes("title")),
        ZmxOSCSequence(code: 3008, payload: ZmxWireFixture.bytes("busy")),
        ZmxOSCSequence(code: 9, payload: ZmxWireFixture.bytes("done")),
      ]
    )
  }

  @Test func dropsOversizedSequenceWithoutLosingTheNextOne() {
    var scanner = ZmxOSCScanner()
    var stream = ZmxWireFixture.oscBEL(9, String(repeating: "x", count: ZmxOSCScanner.maxSequenceLength + 500))
    stream.append(contentsOf: ZmxWireFixture.oscBEL(3008, "ok"))

    let result = scanner.scan(stream)
    #expect(result == [ZmxOSCSequence(code: 3008, payload: ZmxWireFixture.bytes("ok"))])
  }

  @Test func abandonsSequenceOnMalformedInnerEscape() {
    var scanner = ZmxOSCScanner()
    var stream: [UInt8] = [ZmxWireFixture.esc, ZmxWireFixture.openBracket]
    stream.append(contentsOf: ZmxWireFixture.bytes("9;partial"))
    stream.append(ZmxWireFixture.esc)
    stream.append(UInt8(ascii: "A"))
    stream.append(contentsOf: ZmxWireFixture.oscBEL(2, "recovered"))

    let result = scanner.scan(stream)
    #expect(result == [ZmxOSCSequence(code: 2, payload: ZmxWireFixture.bytes("recovered"))])
  }

  @Test func dropsNonNumericCode() {
    var scanner = ZmxOSCScanner()
    var seq: [UInt8] = [ZmxWireFixture.esc, ZmxWireFixture.openBracket]
    seq.append(contentsOf: ZmxWireFixture.bytes("L;label"))
    seq.append(ZmxWireFixture.bel)

    #expect(scanner.scan(seq).isEmpty)
  }
}

@Suite(.serialized)
struct ZmxIPCFrameDecoderTests {
  @Test func decodesSingleFrame() throws {
    var decoder = ZmxIPCFrameDecoder()
    let frame = ZmxWireFixture.frame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("hello"))
    let frames = try decoder.decode(frame)
    #expect(frames == [ZmxIPCFrame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("hello"))])
  }

  @Test func decodesTwoFramesInOneChunk() throws {
    var decoder = ZmxIPCFrameDecoder()
    var chunk = ZmxWireFixture.frame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("a"))
    chunk.append(contentsOf: ZmxWireFixture.frame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("bb")))

    let frames = try decoder.decode(chunk)
    #expect(
      frames == [
        ZmxIPCFrame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("a")),
        ZmxIPCFrame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("bb")),
      ]
    )
  }

  @Test func buffersPartialHeaderAcrossReads() throws {
    var decoder = ZmxIPCFrameDecoder()
    let frame = ZmxWireFixture.frame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("split"))
    #expect(try decoder.decode(Array(frame.prefix(5))).isEmpty)
    let frames = try decoder.decode(Array(frame.dropFirst(5)))
    #expect(frames == [ZmxIPCFrame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("split"))])
  }

  @Test func buffersPartialPayloadAcrossReads() throws {
    var decoder = ZmxIPCFrameDecoder()
    let frame = ZmxWireFixture.frame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("payload"))
    #expect(
      try decoder.decode(Array(frame.prefix(ZmxIPCFrameDecoder.headerSize + 2))).isEmpty,
      "header plus two payload bytes, then the remainder")

    let frames = try decoder.decode(Array(frame.dropFirst(ZmxIPCFrameDecoder.headerSize + 2)))
    #expect(frames == [ZmxIPCFrame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("payload"))])
  }

  @Test func yieldsUnknownTagForTheConsumerToSkip() throws {
    var decoder = ZmxIPCFrameDecoder()
    let unknownTag: UInt8 = 99
    let frame = ZmxWireFixture.frame(tag: unknownTag, payload: ZmxWireFixture.bytes("x"))

    let frames = try decoder.decode(frame)
    #expect(frames.count == 1)
    #expect(frames[0].tag == unknownTag)
    #expect(
      frames.filter { $0.tag == ZmxIPCTag.output }.isEmpty,
      "A passive client keeps only `.Output`; the unknown tag is skipped")
  }

  @Test func skipsEmptyPayloadFrame() throws {
    var decoder = ZmxIPCFrameDecoder()
    let taskCompleteTag: UInt8 = 13
    var chunk = ZmxWireFixture.frame(tag: taskCompleteTag, payload: [7])
    chunk.append(contentsOf: ZmxWireFixture.frame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("hi")))

    let frames = try decoder.decode(chunk)
    #expect(frames.count == 2)
    #expect(frames[0] == ZmxIPCFrame(tag: taskCompleteTag, payload: [7]))
    #expect(frames[1] == ZmxIPCFrame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.bytes("hi")))
  }

  @Test func tailRequestIsAnEmptyVersionedFrame() {
    #expect(ZmxIPCFrame.tailRequest.encoded == [ZmxIPCTag.tail, ZmxIPCFrame.protocolVersion, 0, 0, 0, 0, 0, 0])
  }

  @Test func throwsOnOversizedDeclaredLength() {
    var decoder = ZmxIPCFrameDecoder()
    let oversized = UInt32(ZmxIPCFrameDecoder.maxPayloadSize + 1)
    let header = ZmxWireFixture.header(tag: ZmxIPCTag.output, declaredLength: oversized)
    #expect(throws: ZmxIPCFrameDecoder.DecodeError.payloadTooLarge(oversized)) {
      _ = try decoder.decode(header)
    }
  }
}

private final class FakeZmxDaemon {
  let path: String
  let firstRequest = LockIsolated<[UInt8]>([])
  private let listenFD: Int32
  private let stopped = LockIsolated(false)

  init?(explicitPath: String? = nil) {
    self.path = explicitPath ?? "/tmp/zmxw-\(UUID().uuidString.prefix(8)).sock"
    unlink(path)
    let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
    guard socketFD >= 0 else { return nil }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)

    let pathBytes = path.utf8CString
    guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
      close(socketFD)
      return nil
    }

    _ = withUnsafeMutablePointer(to: &addr.sun_path) { sunPath in
      pathBytes.withUnsafeBufferPointer { buffer in
        memcpy(sunPath, buffer.baseAddress!, buffer.count)
      }
    }

    let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
    let bindResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, addrLen) }
    }

    guard bindResult == 0, listen(socketFD, 4) == 0 else {
      close(socketFD)
      return nil
    }

    self.listenFD = socketFD
  }

  func serveOnce(payload: [UInt8]) {
    serve(payload: payload, loop: false, closeAfterWrite: false)
  }

  func serve(payload: [UInt8], loop: Bool, closeAfterWrite: Bool) {
    let listenFD = self.listenFD
    let stopped = self.stopped
    let firstRequest = self.firstRequest
    let thread = Thread {
      var pollFD = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
      while !stopped.value {
        guard poll(&pollFD, 1, 100) > 0 else { continue }

        let clientFD = accept(listenFD, nil, nil)
        guard clientFD >= 0 else { continue }

        var noSIGPIPE: Int32 = 1
        _ = setsockopt(
          clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSIGPIPE, socklen_t(MemoryLayout<Int32>.size))

        Self.recordRequest(from: clientFD, into: firstRequest)

        payload.withUnsafeBytes { raw in
          if let base = raw.baseAddress { _ = write(clientFD, base, raw.count) }
        }

        if closeAfterWrite {
          close(clientFD)
        } else {
          while !stopped.value { usleep(50_000) }
          close(clientFD)
        }

        if !loop { return }
      }
    }
    thread.name = "fake-zmx-daemon"
    thread.start()
  }

  func serveSplit(prelude: [UInt8], then payload: [UInt8], loop: Bool) {
    let listenFD = self.listenFD
    let stopped = self.stopped
    let longerThanOneWatcherPoll: useconds_t = 120_000
    let thread = Thread {
      var pollFD = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
      while !stopped.value {
        guard poll(&pollFD, 1, 100) > 0 else { continue }

        let clientFD = accept(listenFD, nil, nil)
        guard clientFD >= 0 else { continue }

        var noSIGPIPE: Int32 = 1
        _ = setsockopt(
          clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSIGPIPE, socklen_t(MemoryLayout<Int32>.size))

        prelude.withUnsafeBytes { raw in
          if let base = raw.baseAddress { _ = write(clientFD, base, raw.count) }
        }

        usleep(longerThanOneWatcherPoll)

        payload.withUnsafeBytes { raw in
          if let base = raw.baseAddress { _ = write(clientFD, base, raw.count) }
        }

        close(clientFD)
        if !loop { return }
      }
    }
    thread.name = "fake-zmx-daemon"
    thread.start()
  }

  func stop() {
    stopped.setValue(true)
    close(listenFD)
    unlink(path)
  }

  private static func recordRequest(from clientFD: Int32, into firstRequest: LockIsolated<[UInt8]>) {
    var pollFD = pollfd(fd: clientFD, events: Int16(POLLIN), revents: 0)
    guard poll(&pollFD, 1, 1000) > 0 else { return }

    var buffer = [UInt8](repeating: 0, count: 64)
    let count = read(clientFD, &buffer, buffer.count)
    guard count > 0 else { return }

    let request = Array(buffer[0..<count])
    firstRequest.withValue { if $0.isEmpty { $0 = request } }
  }
}

private enum ZmxTestBudget {
  static let signalTimeout: TimeInterval = 30
}

@MainActor
@Suite(.serialized)
struct ZmxSessionWatcherLifecycleTests {
  private static let fastTuning = ZmxSessionWatcher.Tuning(
    maxConnectAttempts: 6,
    baseBackoffMilliseconds: 1,
    maxBackoffMilliseconds: 5,
    minHealthyConnectionMilliseconds: 1000
  )

  @Test func connectsReadsAndEmitsOSCSequences() {
    guard let daemon = FakeZmxDaemon() else {
      Issue.record("Failed to bind fake zmx daemon socket")
      return
    }
    defer { daemon.stop() }

    let frame = ZmxWireFixture.frame(
      tag: ZmxIPCTag.output,
      payload: ZmxWireFixture.oscBEL(9, "ping")
    )
    daemon.serveOnce(payload: frame)

    let received = LockIsolated<[ZmxOSCSequence]>([])
    let semaphore = DispatchSemaphore(value: 0)
    let watcher = ZmxSessionWatcher(socketPath: daemon.path) { sequences in
      received.withValue { $0.append(contentsOf: sequences) }
      semaphore.signal()
    }
    watcher.start()
    defer { watcher.stop() }

    #expect(semaphore.wait(timeout: .now() + ZmxTestBudget.signalTimeout) == .success)
    #expect(received.value == [ZmxOSCSequence(code: 9, payload: ZmxWireFixture.bytes("ping"))])
    #expect(daemon.firstRequest.value == ZmxIPCFrame.tailRequest.encoded)
  }

  @Test func stopWakesAReaderWaitingOnASilentSession() {
    guard let daemon = FakeZmxDaemon() else {
      Issue.record("Failed to bind fake zmx daemon socket")
      return
    }
    defer { daemon.stop() }

    daemon.serveOnce(payload: ZmxWireFixture.frame(tag: ZmxIPCTag.output, payload: ZmxWireFixture.oscBEL(9, "ping")))
    let delivered = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let watcher = ZmxSessionWatcher(
      socketPath: daemon.path,
      tuning: Self.fastTuning,
      onReaderFinished: { finished.signal() },
      onSequences: { _ in delivered.signal() }
    )
    watcher.start()
    #expect(delivered.wait(timeout: .now() + ZmxTestBudget.signalTimeout) == .success)

    watcher.stop()

    #expect(
      finished.wait(timeout: .now() + ZmxTestBudget.signalTimeout) == .success,
      "the daemon keeps the connection open, so only stop() can end the blocked read")
  }

  @Test func startsAtMostOneThread() {
    let watcher = ZmxSessionWatcher(socketPath: "/tmp/zmxw-missing.sock") { _ in }
    watcher.start()
    watcher.start()
    watcher.stop()
  }

  @Test func reconnectsAndResumesAfterEOF() {
    guard let daemon = FakeZmxDaemon() else {
      Issue.record("Failed to bind fake zmx daemon socket")
      return
    }
    defer { daemon.stop() }

    let frame = ZmxWireFixture.frame(
      tag: ZmxIPCTag.output,
      payload: ZmxWireFixture.oscBEL(9, "ping")
    )
    daemon.serve(payload: frame, loop: true, closeAfterWrite: true)

    let deliveries = LockIsolated(0)
    let resumed = DispatchSemaphore(value: 0)
    let watcher = ZmxSessionWatcher(
      socketPath: daemon.path, tuning: Self.fastTuning
    ) { _ in
      let count = deliveries.withValue {
        $0 += 1
        return $0
      }
      if count >= 2 { resumed.signal() }
    }
    watcher.start()
    defer { watcher.stop() }

    #expect(resumed.wait(timeout: .now() + ZmxTestBudget.signalTimeout) == .success)
  }

  @Test func givesUpAfterExhaustingBudgetOnDeadSocket() {
    let finished = DispatchSemaphore(value: 0)
    let delivered = LockIsolated(false)
    let watcher = ZmxSessionWatcher(
      socketPath: "/tmp/zmxw-nonexistent-\(UUID().uuidString.prefix(8)).sock",
      tuning: Self.fastTuning,
      onReaderFinished: { finished.signal() },
      onSequences: { _ in delivered.setValue(true) }
    )
    watcher.start()
    defer { watcher.stop() }

    #expect(finished.wait(timeout: .now() + ZmxTestBudget.signalTimeout) == .success)
    #expect(delivered.value == false)
  }

  @Test func givesUpWhenDaemonAlwaysDesyncs() {
    guard let daemon = FakeZmxDaemon() else {
      Issue.record("Failed to bind fake zmx daemon socket")
      return
    }
    defer { daemon.stop() }

    let prelude = ZmxWireFixture.frame(
      tag: ZmxIPCTag.output,
      payload: ZmxWireFixture.oscBEL(9, "ping")
    )

    let garbage = ZmxWireFixture.header(
      tag: ZmxIPCTag.output,
      declaredLength: UInt32(ZmxIPCFrameDecoder.maxPayloadSize + 1)
    )
    daemon.serveSplit(prelude: prelude, then: garbage, loop: true)

    let finished = DispatchSemaphore(value: 0)
    let delivered = LockIsolated(false)
    let watcher = ZmxSessionWatcher(
      socketPath: daemon.path, tuning: Self.fastTuning,
      onReaderFinished: { finished.signal() },
      onSequences: { _ in delivered.setValue(true) }
    )
    watcher.start()
    defer { watcher.stop() }

    #expect(
      finished.wait(timeout: .now() + ZmxTestBudget.signalTimeout) == .success,
      "a desync charges the budget even after a frame was delivered, so a chatty but corrupt daemon is given up on")
    #expect(delivered.value == true)
  }

  @Test func startAfterStopIsANoOp() {
    let finished = DispatchSemaphore(value: 0)
    let watcher = ZmxSessionWatcher(
      socketPath: "/tmp/zmxw-nonexistent-\(UUID().uuidString.prefix(8)).sock",
      tuning: Self.fastTuning,
      onReaderFinished: { finished.signal() },
      onSequences: { _ in }
    )
    watcher.stop()
    watcher.start()

    #expect(finished.wait(timeout: .now() + 0.3) == .timedOut)
  }

  @Test func backoffMillisecondsStaysWithinBounds() {
    #expect(ZmxSessionWatcher.backoffMilliseconds(1) == 200)
    #expect(ZmxSessionWatcher.backoffMilliseconds(2) == 400)
    #expect(ZmxSessionWatcher.backoffMilliseconds(3) == 800)
    #expect(ZmxSessionWatcher.backoffMilliseconds(4) == 1600)
    #expect(ZmxSessionWatcher.backoffMilliseconds(5) == 3200)
    #expect(ZmxSessionWatcher.backoffMilliseconds(6) == 5000, "capped once the exponential exceeds the ceiling")
    #expect(ZmxSessionWatcher.backoffMilliseconds(100) == 5000)
  }
}

@MainActor
@Suite(.serialized)
struct ZmxSessionWatcherRegistryTests {
  private func makeRegistry(madeWatchers: LockIsolated<Int> = LockIsolated(0)) -> ZmxSessionWatcherRegistry {
    withDependencies {
      $0.zmxSessionWatcherClient = ZmxSessionWatcherClient { _, _ in
        madeWatchers.withValue { $0 += 1 }
        return InertZmxSessionWatcher()
      }
    } operation: {
      ZmxSessionWatcherRegistry(socketDirectory: "/tmp/mortise-registry-\(UUID())")
    }
  }

  @Test func reconcileWatchesEveryTab() {
    let surfaces: Set = [UUID(), UUID()]
    let registry = makeRegistry()

    registry.reconcile(surfaceIDs: surfaces)

    #expect(registry.watchedSurfaceIDs == surfaces)
  }

  @Test func closedTabsStopBeingWatched() {
    let kept = UUID()
    let registry = makeRegistry()

    registry.reconcile(surfaceIDs: [kept, UUID()])
    registry.reconcile(surfaceIDs: [kept])

    #expect(registry.watchedSurfaceIDs == [kept])
  }

  @Test func aWatcherThatGaveUpStaysUntilItsTabIsRestarted() {
    let madeWatchers = LockIsolated(0)
    let surface = UUID()
    let registry = makeRegistry(madeWatchers: madeWatchers)

    registry.reconcile(surfaceIDs: [surface])
    registry.reconcile(surfaceIDs: [surface])
    #expect(madeWatchers.value == 1)

    registry.restart(surfaceID: surface)

    #expect(madeWatchers.value == 2)
    #expect(registry.watchedSurfaceIDs == [surface])
  }

  @Test func stopAllStopsEveryWatcher() {
    let registry = makeRegistry()

    registry.reconcile(surfaceIDs: [UUID()])
    registry.stopAll()

    #expect(registry.watchedSurfaceIDs.isEmpty)
  }
}
