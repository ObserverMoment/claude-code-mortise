import Foundation

nonisolated extension AgentPresenceOSC {
  static let transcriptTailBytes = 262_144

  static let sessionTokenByteCap = 64

  static let sessionPathByteCap = 512

  // Spelled out, not as ranges: macOS /bin/sh (bash 3.2) matches bracket ranges by locale collation.
  private static let sessionTokenCharacters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"

  static let readBudgetThatStillSpotsAnOverLongToken = sessionTokenByteCap + 1

  static let transcriptProbeAwk =
    #"{if(index($0,"\"isApiErrorMessage\":true")>0){if(sid!=""&&index($0,"\"sessionId\":\"" sid "\"")>0)c=1;next}"#
    + #"if(index($0,"\"type\":\"user\"")>0){c=0;next}"#
    + #"if(index($0,"\"type\":\"assistant\"")>0){c=0;next}}"#
    + #"END{printf "%s",(c?"1":"0")}"#

  static let transcriptPathSnippet =
    #"__tp=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="transcript_path" "#
    + #"-v budget=4096 '\#(notifyExtractAwk)')"#

  static let sessionIDSnippet =
    #"__sid=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="session_id" "#
    + #"-v budget=256 '\#(notifyExtractAwk)')"#

  private static let transcriptProbeSnippet =
    #"__apierr=""; [ -n "$__tp" ] && [ -f "$__tp" ] && "#
    + #"[ "$(tail -c \#(transcriptTailBytes) "$__tp" 2>/dev/null | LC_ALL=C awk -v sid="$__sid" "#
    + #"'\#(transcriptProbeAwk)')" = 1 ] && __apierr=1"#

  static let contextWindowSuffixPattern = #"\[*"#

  private static let modelFromHookInputSnippet =
    #"__model=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="\#(modelField)" "#
    + #"-v budget=\#(readBudgetThatStillSpotsAnOverLongToken) '\#(notifyExtractAwk)'); "#
    + #"__model=${__model%%\#(contextWindowSuffixPattern)}; "#
    + blankUnlessSessionTokenSnippet(variable: "__model")
    + #"; __me=""; [ -n "$__model" ] && __me=";\#(modelField)=$__model""#

  static func blankUnlessSessionTokenSnippet(variable: String) -> String {
    #"case "$\#(variable)" in *[!\#(sessionTokenCharacters)]*) \#(variable)="";; esac; "#
      + #"[ "${#\#(variable)}" -le \#(sessionTokenByteCap) ] || \#(variable)="""#
  }

  private static let accountFolderAndTranscriptSnippet =
    base64PathFieldSnippet(field: configDirectoryField, value: #"${CLAUDE_CONFIG_DIR:-}"#) + "; "
    + base64PathFieldSnippet(field: transcriptPathField, value: "$__tp")

  private static func base64PathFieldSnippet(field: String, value: String) -> String {
    #"__path="\#(value)"; [ -n "$__path" ] && [ "${#__path}" -le \#(sessionPathByteCap) ] "#
      + #"&& __me="$__me;\#(field)=$(printf '%s' "$__path" | base64 | tr -d '\n')""#
  }

  static func stopTranscriptProbeShell() -> String {
    [
      readStdinSnippet, transcriptPathSnippet, sessionIDSnippet, transcriptProbeSnippet,
    ]
    .joined(separator: "; ")
  }

  static func sessionStartProbeShell() -> String {
    [
      readStdinSnippet, transcriptPathSnippet, modelFromHookInputSnippet, accountFolderAndTranscriptSnippet,
    ]
    .joined(separator: "; ")
  }
}
