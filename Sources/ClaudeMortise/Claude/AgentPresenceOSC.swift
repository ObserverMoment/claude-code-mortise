import Foundation

public nonisolated enum AgentPresenceOSC {
  public static let agentID = "claude"

  static let eventField = "event"
  static let pidField = "pid"
  public static let modelField = "model"
  public static let effortField = "effort"
  public static let configDirectoryField = "configDirectory"
  public static let transcriptPathField = "transcriptPath"
  public static let endReasonField = "endReason"
  static let kindField = "kind"
  static let titleField = "title"
  static let bodyField = "body"
  static let notifyKind = "notify"

  public static let notifyBodyKeys = ["message", "last_assistant_message", "assistant_response"]

  static let notifyBodyByteBudget = 1000
  static let notifyTitleByteBudget = 160

  public struct Signal: Equatable, Sendable {
    public let agent: String
    public let eventRawValue: String
    public let pid: pid_t?
    public let model: String?
    public let effort: String?
    public let configDirectory: String?
    public let transcriptPath: String?
    public let endReason: String?
  }

  public static func parse(id: String, metadata: String) -> Signal? {
    guard !id.isEmpty else { return nil }
    guard let fields = parseFields(metadata) else { return nil }

    guard
      let rawEvent = fields[Substring(eventField)],
      HookEvent(rawValue: String(rawEvent)) != nil
    else { return nil }

    return Signal(
      agent: id,
      eventRawValue: String(rawEvent),
      pid: parsePid(fields[Substring(pidField)]),
      model: parseSessionToken(fields[Substring(modelField)]),
      effort: parseSessionToken(fields[Substring(effortField)]),
      configDirectory: parseSessionPath(fields[Substring(configDirectoryField)]),
      transcriptPath: parseSessionPath(fields[Substring(transcriptPathField)]),
      endReason: parseSessionToken(fields[Substring(endReasonField)]),
    )
  }

  private static func parseSessionPath(_ raw: Substring?) -> String? {
    guard let raw, let data = Data(base64Encoded: String(raw)), let path = String(data: data, encoding: .utf8) else {
      return nil
    }

    let fitsTheCap = (1...sessionPathByteCap).contains(data.count)
    let hasControlCharacters = path.unicodeScalars.contains(where: isControl)
    return fitsTheCap && !hasControlCharacters ? path : nil
  }

  private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.generalCategory == .control
  }

  private static func parseSessionToken(_ raw: Substring?) -> String? {
    guard let raw, (1...sessionTokenByteCap).contains(raw.utf8.count),
      raw.utf8.allSatisfy(isTokenByte)
    else { return nil }

    return String(raw)
  }

  static func isTokenByte(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
      UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"):
      return true
    default:
      return false
    }
  }

  private static func parsePid(_ raw: Substring?) -> pid_t? {
    guard let raw, let value = pid_t(raw), value > 0 else { return nil }

    return value
  }

  public static func isNotifyMetadata(_ metadata: String) -> Bool {
    parseFields(metadata)?[Substring(kindField)] == Substring(notifyKind)
  }

  public static func parseFields(_ metadata: String) -> [Substring: Substring]? {
    var fields: [Substring: Substring] = [:]
    for pair in metadata.split(separator: ";", omittingEmptySubsequences: true) {
      guard let equalsIndex = pair.firstIndex(of: "=") else { continue }

      let key = pair[..<equalsIndex]
      if fields[key] != nil, Self.dedupedFields.contains(key) {
        return nil
      }

      fields[key] = pair[pair.index(after: equalsIndex)...]
    }

    return fields
  }

  private static let dedupedFields: Set<Substring> = [
    Substring(eventField), Substring(kindField),
  ]

  public struct NotifySignal: Equatable, Sendable {
    public let agent: String
    public let title: String?
    public let body: String?
    public let wireBodyByteCount: Int
  }

  public static func parseNotify(id: String, metadata: String) -> NotifySignal? {
    guard !id.isEmpty else { return nil }
    guard let fields = parseFields(metadata) else { return nil }
    guard fields[Substring(kindField)] == Substring(notifyKind) else { return nil }

    return NotifySignal(
      agent: id,
      title: decodedNotifyField(fields[Substring(titleField)]),
      body: decodedNotifyField(fields[Substring(bodyField)]),
      wireBodyByteCount: fields[Substring(bodyField)]?.utf8.count ?? 0,
    )
  }

  static func decodedNotifyField(_ raw: Substring?) -> String? {
    guard let raw, let text = decodeNotifyValue(String(raw)), !text.isEmpty else { return nil }

    return text
  }

  private static let surrogatePairEscapeByteCount = #"\uD83D\uDE00"#.utf8.count

  static func decodeNotifyValue(_ base64: String) -> String? {
    guard var data = Data(base64Encoded: base64) else { return nil }

    let quote = Data([0x22])
    let decoder = JSONDecoder()
    for _ in 0...min(surrogatePairEscapeByteCount, data.count) {
      if let text = try? decoder.decode(String.self, from: quote + data + quote) {
        return text
      }

      if data.isEmpty { break }
      data.removeLast()
    }

    return ""
  }

  static func action(for event: HookEvent) -> String {
    event == .sessionEnd ? "end" : "start"
  }

  static func metadata(event: HookEvent, pidSuffix: String = "") -> String {
    "\(eventField)=\(event.rawValue)\(pidSuffix)"
  }

  static let ttyResolveSnippet =
    #"__ppid=${PPID:-}; "#
    + #"set -f; set -- $(ps -o tty= -p "$__ppid" 2>/dev/null); __tty=${1:-}; set +f; "#
    + #"case "$__ppid" in 0|1) __ppid="";; esac; "#
    + #"case "$__tty" in *[0-9]*) __tty="/dev/${__tty#/dev/}";; *) __tty="/dev/tty";; esac"#

  static func emitShell(event: HookEvent) -> String {
    presenceEmitShell(event: event, suffixArguments: [])
  }

  static func emitShell(event: HookEvent, metadataSuffixVariable: String) -> String {
    presenceEmitShell(event: event, suffixArguments: [metadataSuffixVariable])
  }

  private static func presenceEmitShell(event: HookEvent, suffixArguments: [String]) -> String {
    let arguments = ["$__sp"] + suffixArguments
    let meta = metadata(event: event, pidSuffix: String(repeating: "%s", count: arguments.count))
    let payload = #"\033]3008;\#(action(for: event))=\#(agentID);\#(meta)\033\\"#
    let quotedArguments = arguments.map { "\"\($0)\"" }.joined(separator: " ")

    return #"__sp=""; [ -n "$__ppid" ] "#
      + #"&& __sp=";\#(pidField)=$__ppid"; "#
      + #"printf '\#(payload)' \#(quotedArguments) > "$__tty""#
  }

  static func notifyMetadata(title: String, body: String) -> String {
    "\(kindField)=\(notifyKind);\(titleField)=\(title);\(bodyField)=\(body)"
  }

  static func emitFixedNotifyShell(title: String, body: String) -> String {
    let encodedTitle = Data(title.utf8).base64EncodedString()
    let encodedBody = Data(body.utf8).base64EncodedString()
    let start = "start=\(agentID)"
    let payload = #"\033]3008;\#(start);\#(notifyMetadata(title: encodedTitle, body: encodedBody))\033\\"#
    return #"printf '\#(payload)' > "$__tty""#
  }

  static let notifyExtractAwk =
    #"function ws(c){return c==" "||c=="\t"||c=="\n"||c=="\r"}"#
    + #"function fv(s,key,  p,i,n,c,o,e){p="\""key"\"";i=index(s,p);if(i==0)return "";"#
    + #"i+=length(p);n=length(s);while(i<=n){if(ws(substr(s,i,1)))i++;else break}"#
    + #"if(substr(s,i,1)!=":")return "";i++;while(i<=n){if(ws(substr(s,i,1)))i++;else break}"#
    + #"if(substr(s,i,1)!="\"")return "";i++;o="";e=0;while(i<=n&&length(o)<budget+0){c=substr(s,i,1);"#
    + #"if(e){o=o c;e=0;i++;continue}if(c=="\\"){o=o c;e=1;i++;continue}if(c=="\"")break;o=o c;i++}return o}"#
    + #"{d=d $0}END{n=split(keys,ks,",");v="";for(j=1;j<=n;j++){v=fv(d,ks[j]);if(v!="")break}"#
    + #"if(length(v)>budget+0)v=substr(v,1,budget+0);printf "%s",v}"#

  static let readStdinSnippet =
    #"IFS= read -r __in || true; case "$__in" in *"}") ;; *) __in=$__in$(cat) ;; esac"#

  static func emitNotifyShell(readsStdin: Bool = true) -> String {
    let start = "start=\(agentID)"
    let payload = #"\033]3008;\#(start);\#(notifyMetadata(title: "%s", body: "%s"))\033\\"#
    let bodyKeys = notifyBodyKeys.joined(separator: ",")

    return (readsStdin ? "\(readStdinSnippet); " : "")
      + #"__t=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="\#(titleField)" "#
      + #"-v budget=\#(notifyTitleByteBudget) '\#(notifyExtractAwk)' | base64 | tr -d '\n'); "#
      + #"__b=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="\#(bodyKeys)" "#
      + #"-v budget=\#(notifyBodyByteBudget) '\#(notifyExtractAwk)' | base64 | tr -d '\n'); "#
      + #"[ -n "$__t$__b" ] && printf '\#(payload)' "$__t" "$__b" > "$__tty""#
  }
}
