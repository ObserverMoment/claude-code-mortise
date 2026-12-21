import Foundation

nonisolated extension AgentPresenceOSC {
  static let toolKind = "tool"
  static let toolPhaseField = "phase"
  static let toolStartedPhase = "start"
  static let permissionRequestedPhase = "ask"
  static let toolUseIDField = "id"
  static let toolNameField = "name"
  static let subagentField = "subagent"
  static let subagentStartedPhase = "agentstart"
  static let subagentStoppedPhase = "agentstop"
  static let subagentTypeKey = "agent_type"

  public static let toolDetailKeys = [
    "file_path", "notebook_path", "command", "description", "pattern", "url", "query", "skill",
  ]

  static let permissionDetailKeys = ["command", "file_path", "notebook_path", "url", "pattern", "query", "skill"]

  public static func permissionDetail(in input: [String: String]) -> String? {
    permissionDetailKeys.lazy.compactMap { input[$0] }.first { !$0.isEmpty }
  }

  public static func toolDetail(in input: [String: String]) -> String? {
    for key in toolDetailKeys {
      guard let value = input[key], !value.isEmpty else { continue }

      return key.hasSuffix("path") ? URL(filePath: value).lastPathComponent : value
    }

    return nil
  }

  public static let planToolName = "ExitPlanMode"
  public static let questionToolName = "AskUserQuestion"
  public static let unannouncedTools = [planToolName, questionToolName]
  public static let unreadableToolName = "unreadable-tool"

  static let toolNameByteBudget = 128
  static let toolUseIDByteBudget = 64
  static let toolDetailByteBudget = 160
  static let permissionDetailByteBudget = 900
  static let toolDetailScanBytes = 4_096
  static let toolPayloadHeadBytes = 8_192
  static let toolPayloadTailBytes = 512

  public enum ToolSignal: Equatable, Sendable {
    public enum Outcome: String, Equatable, Sendable {
      case succeeded = "end"
      case failed = "fail"
    }

    case started(toolUseID: String, name: String, detail: String?)
    case permissionRequested(toolUseID: String?, name: String, detail: String?, isDetailCut: Bool)
    case ended(toolUseID: String?, name: String?, outcome: Outcome)
    case subagentStarted(agentID: String, type: String?)
    case subagentStopped(agentID: String)
    indirect case inSubagent(agentID: String, ToolSignal)
  }

  public static func isToolMetadata(_ metadata: String) -> Bool {
    parseFields(metadata)?[Substring(kindField)] == Substring(toolKind)
  }

  public static func parseToolSignal(metadata: String) -> ToolSignal? {
    guard let fields = parseFields(metadata), fields[Substring(kindField)] == Substring(toolKind),
      let phase = fields[Substring(toolPhaseField)].map(String.init)
    else { return nil }

    let subagentID = toolToken(fields[Substring(subagentField)], byteBudget: toolUseIDByteBudget)

    switch phase {
    case subagentStartedPhase:
      guard let subagentID else { return nil }

      return .subagentStarted(agentID: subagentID, type: decodedNotifyField(fields[Substring(bodyField)]))

    case subagentStoppedPhase:
      return subagentID.map(ToolSignal.subagentStopped(agentID:))

    default:
      guard let signal = toolSignal(phase: phase, fields: fields) else { return nil }

      return subagentID.map { ToolSignal.inSubagent(agentID: $0, signal) } ?? signal
    }
  }

  private static func toolSignal(phase: String, fields: [Substring: Substring]) -> ToolSignal? {
    let toolUseID = toolToken(fields[Substring(toolUseIDField)], byteBudget: toolUseIDByteBudget)
    let name = toolToken(fields[Substring(toolNameField)], byteBudget: toolNameByteBudget)

    if phase == toolStartedPhase {
      guard let toolUseID, let name else { return nil }

      return .started(toolUseID: toolUseID, name: name, detail: decodedNotifyField(fields[Substring(bodyField)]))
    }

    if phase == permissionRequestedPhase {
      guard let name else { return nil }

      let wireDetail = fields[Substring(bodyField)]
      return .permissionRequested(
        toolUseID: toolUseID, name: name, detail: decodedNotifyField(wireDetail),
        isDetailCut: fills(wireDetail, byteBudget: permissionDetailByteBudget))
    }

    guard let outcome = ToolSignal.Outcome(rawValue: phase), toolUseID != nil || name != nil else {
      return nil
    }

    return .ended(toolUseID: toolUseID, name: name, outcome: outcome)
  }

  private static func fills(_ base64: Substring?, byteBudget: Int) -> Bool {
    guard let base64, let bytes = Data(base64Encoded: String(base64)) else { return false }

    return bytes.count >= byteBudget
  }

  private static func toolToken(_ raw: Substring?, byteBudget: Int) -> String? {
    guard let raw, (1...byteBudget).contains(raw.utf8.count), raw.utf8.allSatisfy(isTokenByte) else {
      return nil
    }

    return String(raw)
  }

  // Claude Code writes the hook's own "tool_use_id" last, after a tool result that can nest others and be megabytes.
  static let toolFieldsAwk =
    #"function ws(c){return c==" "||c=="\t"||c=="\n"||c=="\r"}"#
    + #"function sv(s,key,cap,last,  p,i,v,o,c,e){p="\"" key "\"";v="";while((i=index(s,p))>0){"#
    + #"s=substr(s,i+length(p));i=1;while(ws(substr(s,i,1)))i++;if(substr(s,i,1)!=":")continue;i++;"#
    + #"while(ws(substr(s,i,1)))i++;if(substr(s,i,1)!="\"")continue;i++;o="";e=0;"#
    + #"while(length(o)<cap){c=substr(s,i,1);if(c=="")break;if(e){o=o c;e=0}else if(c=="\\"){o=o c;e=1}"#
    + #"else if(c=="\"")break;else o=o c;i++}v=o;if(!last)break}return v}"#
    + #"function tok(v,cap){if(length(v)>cap||v!~/^[A-Za-z0-9_.-]+$/)return "";return v}"#
    + #"NR==1&&/}$/{d=$0;exit}{d=d $0}"#
    + #"END{n=length(d);h=substr(d,1,head);t=substr(d,n>tail?n-tail+1:1);"#
    + #"id=sv(t,"tool_use_id",idcap+1,1);if(id=="")id=sv(h,"tool_use_id",idcap+1,1);"#
    + #"b=h;k=index(b,"\"tool_input\"");if(k>0)b=substr(b,1,k-1);ag=tok(sv(b,"agent_id",idcap+1,0),idcap);"#
    + #"v="";m=split(keys,ks,",");for(j=1;j<=m;j++){v=sv(d,ks[j],scan,0);if(v=="")continue;"#
    + #"if(leafonly&&ks[j]~/path$/){q=split(v,ps,"/");v=ps[q]}break}"#
    + #"printf "%s|%s|%s|%s",tok(sv(h,"tool_name",namecap+1,0),namecap),tok(id,idcap),ag,substr(v,1,budget)}"#

  private static func toolFieldsShell(
    detailKeys: [String], detailByteBudget: Int = toolDetailByteBudget, reducesPathsToFileNames: Bool = true
  ) -> String {
    #"LC_ALL=C awk -v keys="\#(detailKeys.joined(separator: ","))" -v budget=\#(detailByteBudget) "#
      + #"-v leafonly=\#(reducesPathsToFileNames ? 1 : 0) "#
      + #"-v scan=\#(toolDetailScanBytes) -v head=\#(toolPayloadHeadBytes) -v tail=\#(toolPayloadTailBytes) "#
      + #"-v namecap=\#(toolNameByteBudget) -v idcap=\#(toolUseIDByteBudget) '\#(toolFieldsAwk)'"#
  }

  private static let splitToolFieldsSnippet =
    #"__tn=${__to%%|*}; __to=${__to#*|}; __ti=${__to%%|*}; __to=${__to#*|}; __ta=${__to%%|*}; __td=${__to#*|}"#

  static let toolFieldsFromCapturedInputSnippet =
    #"__to=$(printf '%s' "$__in" | \#(toolFieldsShell(detailKeys: toolDetailKeys))); \#(splitToolFieldsSnippet)"#

  // head returns at the first newline; mawk and the shell's own read wait for the end of a stdin the host holds open.
  private static func toolFieldsFromStdinSnippet(_ fieldsShell: String) -> String {
    #"__to=$(head -n 1 | \#(fieldsShell)); \#(splitToolFieldsSnippet)"#
  }

  static let toolIdentityFromStdinSnippet = toolFieldsFromStdinSnippet(toolFieldsShell(detailKeys: []))

  static let permissionFieldsFromStdinSnippet = toolFieldsFromStdinSnippet(
    toolFieldsShell(
      detailKeys: permissionDetailKeys, detailByteBudget: permissionDetailByteBudget,
      reducesPathsToFileNames: false))

  private static func toolPayload(phase: String, carriesDetail: Bool) -> String {
    let detailField = carriesDetail ? ";\(bodyField)=%s" : ""
    return #"\033]3008;start=\#(agentID);\#(kindField)=\#(toolKind);"#
      + #"\#(toolPhaseField)=\#(phase);\#(toolUseIDField)=%s;\#(toolNameField)=%s;\#(subagentField)=%s"#
      + #"\#(detailField)\033\\"#
  }

  private static func emitToolWithDetailShell(phase: String) -> String {
    #"__td=$(printf '%s' "$__td" | base64 | tr -d '\n'); "#
      + #"printf '\#(toolPayload(phase: phase, carriesDetail: true))' "$__ti" "$__tn" "$__ta" "$__td" > "$__tty""#
  }

  static func emitToolStartedShell() -> String {
    #"if [ -n "$__tn" ] && [ -n "$__ti" ]; then \#(emitToolWithDetailShell(phase: toolStartedPhase)); fi"#
  }

  // A prompt the hook cannot name still asks, so a card for an earlier prompt never answers this one unseen.
  static func emitPermissionRequestedShell() -> String {
    #"[ -n "$__tn" ] || __tn=\#(unreadableToolName); \#(emitToolWithDetailShell(phase: permissionRequestedPhase))"#
  }

  static func emitToolEndedShell(outcome: ToolSignal.Outcome) -> String {
    let payload = toolPayload(phase: outcome.rawValue, carriesDetail: false)
    return #"if [ -n "$__tn$__ti" ]; then printf '\#(payload)' "$__ti" "$__tn" "$__ta" > "$__tty"; fi"#
  }

  static let subagentFieldsFromStdinSnippet = toolFieldsFromStdinSnippet(
    toolFieldsShell(detailKeys: [subagentTypeKey]))

  static func emitSubagentStartedShell() -> String {
    #"if [ -n "$__ta" ]; then \#(emitToolWithDetailShell(phase: subagentStartedPhase)); fi"#
  }

  static func emitSubagentStoppedShell() -> String {
    let payload = toolPayload(phase: subagentStoppedPhase, carriesDetail: false)
    return #"if [ -n "$__ta" ]; then printf '\#(payload)' "" "" "$__ta" > "$__tty"; fi"#
  }
}
