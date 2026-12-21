import Foundation

nonisolated struct KeptSessionFolder: Equatable, Sendable {
  enum Refusal: Error, Equatable {
    case anotherAppHoldsTheSession(processID: pid_t)
  }

  static let launcherName = "mortise-session"
  static let secondsBetweenChecksForTheApp = "2"

  // Claude Code reads its inbox open both ways, so it never sees the end of input when the app that wrote to it goes.
  static let launcher = #"""
    folder=$1
    pause=$2
    shift 2
    "$@" <> "$folder/inbox" >> "$folder/log" 2>> "$folder/errors" &
    session=$!
    echo "$session" > "$folder/pid"

    app_is_here() { app=; read -r app < "$folder/app" 2>/dev/null; [ -n "$app" ] && kill -0 "$app" 2>/dev/null; }
    folder_is_still_this_sessions() { read -r current < "$folder/pid" 2>/dev/null; [ "$current" = "$session" ]; }
    is_idle() {
      tail -c 65536 "$folder/log" | grep '"subtype":"session_state_changed"' | tail -n 1 | grep -q '"state":"idle"'
    }

    idle_checks=0
    while kill -0 "$session" 2>/dev/null; do
      sleep "$pause"
      if app_is_here || ! is_idle; then idle_checks=0; else idle_checks=$((idle_checks + 1)); fi
      [ "$idle_checks" -ge 2 ] && kill -TERM "$session"
    done

    wait "$session"
    status=$?
    folder_is_still_this_sessions && echo "$status" > "$folder/exit"
    """#

  var url: URL

  var inbox: URL { url.appending(path: "inbox") }
  var log: URL { url.appending(path: "log") }
  var errors: URL { url.appending(path: "errors") }
  var sessionProcessID: URL { url.appending(path: "pid") }
  var appProcessID: URL { url.appending(path: "app") }
  var exitStatus: URL { url.appending(path: "exit") }
  var bookmark: URL { url.appending(path: "bookmark") }
  var unfinishedWrite: URL { url.appending(path: "writing") }
  var answeredAsks: URL { url.appending(path: "answered") }

  func launcherArguments(pauseBetweenChecks: String = secondsBetweenChecksForTheApp) -> [String] {
    ["/bin/sh", "-c", Self.launcher, Self.launcherName, url.path(percentEncoded: false), pauseBetweenChecks]
  }

  // A pipe opens for writing without waiting only while something reads it, so a stale process number cannot mislead.
  var holdsARunningSession: Bool {
    let descriptor = open(inbox.path(percentEncoded: false), O_WRONLY | O_NONBLOCK)
    guard descriptor >= 0 else { return false }

    close(descriptor)

    return true
  }

  var mayHoldHalfALine: Bool {
    FileManager.default.fileExists(atPath: unfinishedWrite.path(percentEncoded: false))
  }

  func claim(for app: pid_t) throws {
    if let holder = number(in: appProcessID).map(pid_t.init), holder != app, kill(holder, 0) == 0 {
      throw Refusal.anotherAppHoldsTheSession(processID: holder)
    }

    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try Data("\(app)\n".utf8).write(to: appProcessID, options: .atomic)
  }

  func emptyForANewSession() throws {
    let leftByTheLastSession = [
      inbox, log, errors, sessionProcessID, exitStatus, bookmark, unfinishedWrite, answeredAsks,
    ]
    for file in leftByTheLastSession {
      try? FileManager.default.removeItem(at: file)
    }

    guard mkfifo(inbox.path(percentEncoded: false), 0o600) == 0 else {
      throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: inbox])
    }

    try Data().write(to: log)
  }

  func stopTheSession() {
    guard holdsARunningSession, let session = number(in: sessionProcessID).map(pid_t.init) else { return }

    kill(session, SIGTERM)
  }

  var bookmarkedOffset: UInt64 {
    number(in: bookmark) ?? 0
  }

  // One overwrite of a fixed width cannot leave half a number behind, as a shorter rewrite could.
  func moveBookmark(to offset: UInt64) {
    let digits = String(offset)
    let fixedWidth = String(repeating: "0", count: max(0, Self.bookmarkWidth - digits.count)) + digits + "\n"

    let descriptor = open(bookmark.path(percentEncoded: false), O_WRONLY | O_CREAT, 0o600)
    guard descriptor >= 0 else { return }

    _ = fixedWidth.withCString { pwrite(descriptor, $0, strlen($0), 0) }
    close(descriptor)
  }

  // A shell reports a process ended by a signal as 128 more than the signal, where Process reports the signal.
  var exitStatusOfTheSession: Int32? {
    number(in: exitStatus).map { status in
      let status = Int32(clamping: status)

      return status > Self.shellOffsetOfSignals ? status - Self.shellOffsetOfSignals : status
    }
  }

  var answeredAskIDs: [String] {
    guard let text = try? String(contentsOf: answeredAsks, encoding: .utf8) else { return [] }

    return text.split(whereSeparator: \.isNewline).map(String.init)
  }

  func noteAnsweredAsk(_ requestID: String) {
    let line = Data("\(requestID)\n".utf8)

    guard let notes = try? FileHandle(forWritingTo: answeredAsks) else {
      try? line.write(to: answeredAsks)
      return
    }

    _ = try? notes.seekToEnd()
    try? notes.write(contentsOf: line)
    try? notes.close()
  }

  private static let shellOffsetOfSignals: Int32 = 128
  private static let bookmarkWidth = String(UInt64.max).count

  private func number(in file: URL) -> UInt64? {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }

    return UInt64(text.trimmingCharacters(in: .whitespacesAndNewlines))
  }
}
