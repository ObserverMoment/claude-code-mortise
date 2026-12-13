import Foundation

nonisolated extension AgentPresenceOSC {
  static let toolHookResentTextCount = 3
  static let stopHookResentTextCount = 6
  static let toolHookTranscriptTailBytes = 262_144
  static let stopHookTranscriptTailBytes = 2_097_152
  static let sweptTextsByteBudget = 65_536
  private static let transcriptTailReadBlockBytes = 65_536
  private static let skippedRawTextEnvironmentKey = "__skip"

  static let currentTurnTextsAwk =
    #"BEGIN{x=ENVIRON["\#(skippedRawTextEnvironmentKey)"];c="\"content\":[{\"type\":\"text\"";k="\"text\":\""}"#
    + #"{if(index($0,"\"subtype\":\"stop_hook_summary\"")>0){n=0;next}"#
    + #"if(index($0,"\"type\":\"user\"")>0){"#
    + #"if(index($0,"\"type\":\"tool_result\"")==0&&index($0,"\"isMeta\":true")==0)n=0;next}"#
    + #"if(index($0,"\"type\":\"assistant\"")==0||(sid!=""&&index($0,"\"sessionId\":\"" sid "\"")==0))next;"#
    + #"if(index($0,"\"model\":\"<synthetic>\"")>0&&index($0,"\"isApiErrorMessage\":true")==0)next;"#
    + #"p=index($0,c);if(p==0)next;r=substr($0,p+length(c));q=index(r,k);if(q==0)next;"#
    + #"r=substr(r,q+length(k));match(r,/^([^"\\]|\\.)*/);v=substr(r,1,RLENGTH);"#
    + #"if(length(v)>mailBudget)v=substr(v,1,mailBudget);if(v==""||v==x)next;"#
    + #"i=index($0,"\"uuid\":\"");if(i==0)next;u=substr($0,i+8);j=index(u,"\"");if(j==0)next;"#
    + #"u=substr(u,1,j-1);if(u!~/^[A-Za-z0-9-]+$/)next;n++;R[n]=u " " v}"#
    + #"END{m=0;t=0;for(e=n;e>=1&&m<newest;e--){t+=length(R[e]);if(m>0&&t>sweepBudget)break;m++}"#
    + #"for(e=n-m+1;e<=n;e++)print R[e]}"#

  static func emitCurrentTurnTextsMailShell(tailBytes: Int, newestCount: Int, skipsLastMessage: Bool) -> String {
    let skippedRawText = skipsLastMessage ? lastMessageRawTextVariable : ""
    let emit = emitChunkedShell(kind: mailKind, extract: #"printf '%s' "$__tt""#, fallback: nil, id: "$__eu")
    return "\(transcriptPathSnippet); \(sessionIDSnippet); "
      + #"__tl=""; if [ -n "$__tp" ] && [ -f "$__tp" ]; then "#
      + #"__tl=$(\#(transcriptTailShell(bytes: tailBytes)) "#
      + #"| \#(skippedRawTextEnvironmentKey)="\#(skippedRawText)" LC_ALL=C awk -v sid="$__sid" "#
      + #"-v newest=\#(newestCount) -v sweepBudget=\#(sweptTextsByteBudget) -v mailBudget=\#(mailBodyByteBudget) "#
      + #"'\#(currentTurnTextsAwk)'); fi; "#
      + #"printf '%s\n' "$__tl" | while IFS= read -r __tr; do "#
      + #"case "$__tr" in ?*" "?*) __eu=${__tr%% *}; __tt=${__tr#* }; \#(emit);; esac; done"#
  }

  private static func transcriptTailShell(bytes: Int) -> String {
    let block = transcriptTailReadBlockBytes
    return #"{ __ts=$(wc -c < "$__tp" 2>/dev/null); "#
      + #"dd if="$__tp" bs=\#(block) skip=$(( ${__ts:-0} > \#(bytes) ? (${__ts:-0} - \#(bytes)) / \#(block) : 0 )) "#
      + #"2>/dev/null; }"#
  }

  static let sessionReportID = "${__ppid:-0}"

  static func emitChunkedShell(
    kind: String, bodyKey: String, fallback: String?,
    source: String = "$__in", id: String = sessionReportID
  ) -> String {
    emitChunkedShell(
      kind: kind, extract: bodyExtractShell(source: source, bodyKey: bodyKey), fallback: fallback, id: id)
  }

  static func emitChunkedShell(
    kind: String, extract: String, fallback: String?, id: String
  ) -> String {
    let payload = chunkPayload(kind: kind)

    return #"__mb=$(\#(extract) | base64 | tr -d '\n'); "#
      + #"if [ -n "$__mb" ]; then __mid=\#(id); "#
      + #"__mt=$(( (${#__mb} + \#(mailChunkCharacters - 1)) / \#(mailChunkCharacters) )); __mi=0; "#
      + #"printf '%s\n' "$__mb" | fold -w \#(mailChunkCharacters) | while IFS= read -r __mc; do "#
      + #"__mi=$((__mi+1)); printf '\#(payload)' "$__mid" "$__mi" "$__mt" "$__mc" > "$__tty"; done; "#
      + (fallback.map { #"else \#($0); fi"# } ?? "fi")
  }

  static func chunkPayload(kind: String) -> String {
    #"\033]3008;start=\#(agentID);\#(kindField)=\#(kind);\#(mailIDField)=%s;"#
      + #"\#(mailSequenceField)=%s;\#(mailTotalField)=%s;\#(bodyField)=%s\033\\"#
  }

  static func bodyExtractShell(source: String, bodyKey: String) -> String {
    #"printf '%s' "\#(source)" | LC_ALL=C awk -v keys="\#(bodyKey)" "#
      + #"-v budget=\#(mailBodyByteBudget) '\#(notifyExtractAwk)'"#
  }
}
