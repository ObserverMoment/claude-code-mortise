import Foundation

nonisolated struct KeptSessionFolder: Equatable, Sendable {
  enum Refusal: LocalizedError, Equatable {
    case anotherAppHoldsTheSession(processID: pid_t)
    case inboxCouldNotBeMade(path: String)

    var errorDescription: String? {
      switch self {
      case .anotherAppHoldsTheSession(let processID):
        "Another app (process \(processID)) holds this session."
      case .inboxCouldNotBeMade(let path):
        "The session's inbox could not be made at \(path)."
      }
    }
  }

  static let launcherName = "mortise-session"
  static let launchIDVariable = "MORTISE_SESSION_LAUNCH"
  static let secondsBetweenChecksForTheApp = "2"
  static let checksASessionWithNoAppIsGivenToStart = "30"
  static let statusOfASessionThatLeftNone = EXIT_FAILURE

  private static let shellOffsetOfSignals: Int32 = 128
  private static let bookmarkWidth = String(UInt64.max).count

  // Claude Code reads its inbox open both ways, so it never sees the end of input when the app that wrote to it goes.
  // It writes no state line before its first turn, so a log with none is a session with nothing to do.
  // It writes nothing while it starts up, so an empty log may be a session about to find a message waiting.
  static let launcher = #"""
    folder=$1
    pause=$2
    checks_left_to_start=$3
    shift 3

    launch=$\#(launchIDVariable)
    unset \#(launchIDVariable)

    state_line='"subtype":"session_state_changed"'
    tasks_line='"subtype":"background_tasks_changed"'
    idle_checks_before_ending=2
    bytes_searched=0
    bytes_searched_again=4096

    is_the_newest_launch() {
      newest=
      read -r newest 2>/dev/null < "$folder/launch"
      [ "$newest" = "$launch" ]
    }
    give_up_the_launch() {
      is_the_newest_launch && rm -f "$folder/launch"
    }
    app_is_here() {
      app=
      read -r app 2>/dev/null < "$folder/app"
      [ -n "$app" ] && kill -0 "$app" 2>/dev/null
    }
    folder_is_still_this_sessions() {
      current=
      read -r current 2>/dev/null < "$folder/pid"
      [ "$current" = "$session" ]
    }
    may_still_be_starting() {
      [ ! -s "$folder/log" ] && [ "$checks_left_to_start" -gt 0 ]
    }
    newest_line_past() {
      tail -c "+$(($1 + 1))" "$folder/log" | grep "$2" | tail -n 1
    }
    note_newest_state_and_tasks() {
      size=$(($(wc -c < "$folder/log")))
      from=$((bytes_searched > bytes_searched_again ? bytes_searched - bytes_searched_again : 0))

      found=$(newest_line_past "$from" "$state_line")
      [ -z "$found" ] || state=$found

      found=$(newest_line_past "$from" "$tasks_line")
      [ -z "$found" ] || tasks=$found

      bytes_searched=$size
    }
    count_in_tasks() {
      printf '%s\n' "$tasks" | grep -o "$1" | wc -l
    }
    is_background_work_running() {
      [ $(($(count_in_tasks '"task_id":') - $(count_in_tasks '"ambient":true'))) -gt 0 ]
    }
    is_idle() {
      note_newest_state_and_tasks

      case $state in
        *'"state":"running"'* | *'"state":"requires_action"'*) return 1 ;;
      esac

      ! is_background_work_running
    }

    is_the_newest_launch || exit 0

    "$@" <> "$folder/inbox" >> "$folder/log" 2>> "$folder/errors" &
    session=$!
    echo "$session" > "$folder/pid"

    idle_checks=0
    while kill -0 "$session" 2>/dev/null; do
      is_the_newest_launch || kill -TERM "$session"
      sleep "$pause"

      if app_is_here; then
        idle_checks=0
      elif may_still_be_starting; then
        checks_left_to_start=$((checks_left_to_start - 1))
        idle_checks=0
      elif is_idle; then
        idle_checks=$((idle_checks + 1))
      else
        idle_checks=0
      fi

      [ "$idle_checks" -lt "$idle_checks_before_ending" ] || give_up_the_launch
    done

    wait "$session"
    status=$?
    if folder_is_still_this_sessions; then
      echo "$status" > "$folder/exit-being-written"
      mv "$folder/exit-being-written" "$folder/exit"
    fi
    """#

  var url: URL

  var inbox: URL { url.appending(path: "inbox") }
  var log: URL { url.appending(path: "log") }
  var errors: URL { url.appending(path: "errors") }
  var newestLaunchFile: URL { url.appending(path: "launch") }
  var sessionProcessIDFile: URL { url.appending(path: "pid") }
  var appProcessIDFile: URL { url.appending(path: "app") }
  var exitStatusFile: URL { url.appending(path: "exit") }
  var bookmarkFile: URL { url.appending(path: "bookmark") }
  var unfinishedWriteMark: URL { url.appending(path: "writing") }
  var answeredAsksFile: URL { url.appending(path: "answered") }

  func launcherArguments(
    pauseBetweenChecks: String = secondsBetweenChecksForTheApp,
    checksGivenToStart: String = checksASessionWithNoAppIsGivenToStart
  ) -> [String] {
    let folder = url.path(percentEncoded: false)

    return ["/bin/sh", "-c", Self.launcher, Self.launcherName, folder, pauseBetweenChecks, checksGivenToStart]
  }

  // A session told to stop gives up its launch at once, so it is never joined on its way out.
  var holdsARunningSession: Bool {
    isReadByASession && FileManager.default.fileExists(atPath: newestLaunchFile.path(percentEncoded: false))
  }

  // A pipe opens for writing without waiting only while something reads it, so a stale process number cannot mislead.
  private var isReadByASession: Bool {
    let descriptor = open(inbox.path(percentEncoded: false), O_WRONLY | O_NONBLOCK)
    guard descriptor >= 0 else { return false }

    close(descriptor)

    return true
  }

  var mayHoldHalfALine: Bool {
    FileManager.default.fileExists(atPath: unfinishedWriteMark.path(percentEncoded: false))
  }

  // A process number is used again once its app has gone, so the app is known by when it started as well.
  func claim(for app: pid_t) throws {
    if let holder = appHoldingTheSession, holder.processID != app, holder.isStillRunning {
      throw Refusal.anotherAppHoldsTheSession(processID: holder.processID)
    }

    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

    let claim = "\(app)\n\(RunningProcess.startTime(of: app) ?? "")\n"
    try Data(claim.utf8).write(to: appProcessIDFile, options: .atomic)
  }

  private var appHoldingTheSession: (processID: pid_t, isStillRunning: Bool)? {
    guard let claim = try? String(contentsOf: appProcessIDFile, encoding: .utf8) else { return nil }

    let lines = claim.split(whereSeparator: \.isNewline)
    guard let processID = lines.first.flatMap({ pid_t($0) }), lines.count > 1 else { return nil }

    return (processID, RunningProcess.startTime(of: processID) == String(lines[1]))
  }

  func emptyForANewSession(startedBy launchID: String) throws {
    let leftByTheLastSession = [
      inbox, log, errors, sessionProcessIDFile, exitStatusFile, bookmarkFile, unfinishedWriteMark, answeredAsksFile,
    ]
    for file in leftByTheLastSession {
      try? FileManager.default.removeItem(at: file)
    }

    guard mkfifo(inbox.path(percentEncoded: false), 0o600) == 0 else {
      throw Refusal.inboxCouldNotBeMade(path: inbox.path(percentEncoded: false))
    }

    try Data().write(to: log)
    try Data("\(launchID)\n".utf8).write(to: newestLaunchFile, options: .atomic)
  }

  var newestLaunchID: String? {
    guard let text = try? String(contentsOf: newestLaunchFile, encoding: .utf8) else { return nil }

    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // An older start that ends late must not stop the session that has since taken its folder.
  func stopTheSession(startedBy launchID: String) {
    guard newestLaunchID == launchID else { return }

    stopTheSessionItHolds()
  }

  // A launcher still starting up finds its launch gone and starts nothing.
  func stopTheSessionItHolds() {
    try? FileManager.default.removeItem(at: newestLaunchFile)

    guard isReadByASession, let session = number(in: sessionProcessIDFile).map(pid_t.init) else { return }

    kill(session, SIGTERM)
  }

  func isStillTheLog(_ openLog: FileHandle) -> Bool {
    var opened = stat()
    var kept = stat()
    guard fstat(openLog.fileDescriptor, &opened) == 0, stat(log.path(percentEncoded: false), &kept) == 0 else {
      return false
    }

    return opened.st_ino == kept.st_ino && opened.st_dev == kept.st_dev
  }

  var bookmarkedOffset: UInt64 {
    number(in: bookmarkFile) ?? 0
  }

  // One overwrite of a fixed width cannot leave half a number behind, as a shorter rewrite could.
  func moveBookmark(to offset: UInt64) {
    let digits = String(offset)
    let fixedWidth = String(repeating: "0", count: max(0, Self.bookmarkWidth - digits.count)) + digits + "\n"

    let descriptor = open(bookmarkFile.path(percentEncoded: false), O_WRONLY | O_CREAT, 0o600)
    guard descriptor >= 0 else { return }

    _ = fixedWidth.withCString { pwrite(descriptor, $0, strlen($0), 0) }
    close(descriptor)
  }

  // A shell reports a process ended by a signal as 128 more than the signal, where Process reports the signal.
  var exitStatusOfTheSession: Int32? {
    number(in: exitStatusFile).map { status in
      let status = Int32(clamping: status)

      return status > Self.shellOffsetOfSignals ? status - Self.shellOffsetOfSignals : status
    }
  }

  var whatTheSessionWroteToItsErrors: String? {
    guard let errors = try? String(contentsOf: errors, encoding: .utf8), !errors.isEmpty else { return nil }

    return errors
  }

  var answeredAskIDs: [String] {
    guard let text = try? String(contentsOf: answeredAsksFile, encoding: .utf8) else { return [] }

    return text.split(whereSeparator: \.isNewline).map(String.init)
  }

  func noteAnsweredAsk(_ requestID: String) {
    let line = Data("\(requestID)\n".utf8)

    guard let notes = try? FileHandle(forWritingTo: answeredAsksFile) else {
      try? line.write(to: answeredAsksFile)
      return
    }

    _ = try? notes.seekToEnd()
    try? notes.write(contentsOf: line)
    try? notes.close()
  }

  private func number(in file: URL) -> UInt64? {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }

    return UInt64(text.trimmingCharacters(in: .whitespacesAndNewlines))
  }
}
