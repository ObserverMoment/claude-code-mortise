import Foundation

nonisolated extension AgentPresenceOSC {
  static let transcriptTailBytes = 262_144

  static let sessionTokenByteCap = 64

  static let sessionPathByteCap = 512

  // Spelled out, not as ranges: macOS /bin/sh (bash 3.2) matches bracket ranges by locale collation.
  private static let sessionTokenCharacters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"

  static let readBudgetThatStillSpotsAnOverLongToken = sessionTokenByteCap + 1

  static let transcriptProbeAwk =
    #"function fv(s,k,  p,i,j){p="\"" k "\":\"";i=index(s,p);if(i==0)return "";i+=length(p);"#
    + #"j=index(substr(s,i),"\"");if(j==0)return "";return substr(s,i,j-1)}"#
    + #"function tok(v){if(v==""||length(v)>\#(sessionTokenByteCap)"#
    + #"||v!~/^[\#(sessionTokenCharacters)]+$/)return "-";return v}"#
    + #"{if(index($0,"\"type\":\"assistant\"")>0){v=tok(fv($0,"\#(modelField)"));if(v!="-")m=v;"#
    + #"v=tok(fv($0,"\#(effortField)"));if(v!="-")e=v}"#
    + #"if(index($0,"\"isApiErrorMessage\":true")>0){if(sid!=""&&index($0,"\"sessionId\":\"" sid "\"")>0)c=1;next}"#
    + #"if(index($0,"\"type\":\"user\"")>0){c=0;next}"#
    + #"if(index($0,"\"type\":\"assistant\"")>0){c=0;next}}"#
    + #"END{printf "%s %s %s",(c?"1":"0"),tok(m),tok(e)}"#

  static let transcriptPathSnippet =
    #"__tp=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="transcript_path" "#
    + #"-v budget=4096 '\#(notifyExtractAwk)')"#

  static let sessionIDSnippet =
    #"__sid=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="session_id" "#
    + #"-v budget=256 '\#(notifyExtractAwk)')"#

  private static let noSessionIDSnippet = #"__sid="""#

  private static let transcriptProbeSnippet =
    #"__probe=""; [ -n "$__tp" ] && [ -f "$__tp" ] && "#
    + #"__probe=$(tail -c \#(transcriptTailBytes) "$__tp" 2>/dev/null "#
    + #"| LC_ALL=C awk -v sid="$__sid" '\#(transcriptProbeAwk)'); "#
    + #"set -f; set -- $__probe; set +f; [ $# -eq 3 ] || set -- 0 - -; "#
    + #"__apierr=""; [ "$1" = 1 ] && __apierr=1; "#
    + #"__model=""; [ "$2" != - ] && __model=$2; "#
    + #"__effort=""; [ "$3" != - ] && __effort=$3"#

  static let contextWindowSuffixPattern = #"\[*"#

  private static let modelFromHookInputSnippet =
    #"__given_model=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="\#(modelField)" "#
    + #"-v budget=\#(readBudgetThatStillSpotsAnOverLongToken) '\#(notifyExtractAwk)'); "#
    + #"__given_model=${__given_model%%\#(contextWindowSuffixPattern)}; "#
    + blankUnlessSessionTokenSnippet(variable: "__given_model")
    + #"; [ -n "$__given_model" ] && __model=$__given_model"#

  private static let effortLevelKey = "level"

  private static let fromTheEffortKeyOnAwk =
    #"{d=d $0 "\n"}END{i=index(d,"\"\#(effortField)\"");if(i>0)printf "%s",substr(d,i)}"#

  private static let effortFromHookInputSnippet =
    #"__given_effort=$(printf '%s' "$__in" | LC_ALL=C awk '\#(fromTheEffortKeyOnAwk)' "#
    + #"| LC_ALL=C awk -v keys="\#(effortLevelKey)" "#
    + #"-v budget=\#(readBudgetThatStillSpotsAnOverLongToken) '\#(notifyExtractAwk)')"#

  static let effortLevelEnvVar = "CLAUDE_CODE_EFFORT_LEVEL"

  static let knownEffortLevels = ["low", "medium", "high", "xhigh", "max"]

  private static func takeIfKnownEffortLevelSnippet(_ value: String) -> String {
    #"case "\#(value)" in \#(knownEffortLevels.joined(separator: "|"))) __given_effort=\#(value);; esac"#
  }

  private static let effortFromLaunchFlagSnippet =
    #"__flag_effort=""; set -f; set -- $(ps -o args= -p "$__ppid" 2>/dev/null); set +f; "#
    + #"while [ $# -gt 0 ]; do case "$1" in --effort) __flag_effort=${2:-};; "#
    + #"--effort=*) __flag_effort=${1#--effort=};; esac; shift; done; "#
    + takeIfKnownEffortLevelSnippet("$__flag_effort")

  private static let effortSavedForModelSnippet =
    #"__saved_effort=$(plutil -extract "modelSettings.$__model.effortLevel" raw -o - "#
    + #""${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/settings.json" 2>/dev/null); "#
    + takeIfKnownEffortLevelSnippet("$__saved_effort")

  // SessionStart hooks get no effort, so resolve it the way Claude Code does (code.claude.com/docs/en/model-config).
  private static let startingEffortSnippet =
    #"__given_effort=""; if [ -n "${\#(effortLevelEnvVar):-}" ]; then "#
    + takeIfKnownEffortLevelSnippet("${\(effortLevelEnvVar):-}") + "; else "
    + #"[ -n "$__ppid" ] && { \#(effortFromLaunchFlagSnippet); }; "#
    + #"[ -z "$__given_effort" ] && [ -n "$__model" ] && { \#(effortSavedForModelSnippet); }; fi"#

  private static let givenEffortSnippet =
    blankUnlessSessionTokenSnippet(variable: "__given_effort")
    + #"; [ -n "$__given_effort" ] && __effort=$__given_effort"#

  static func blankUnlessSessionTokenSnippet(variable: String) -> String {
    #"case "$\#(variable)" in *[!\#(sessionTokenCharacters)]*) \#(variable)="";; esac; "#
      + #"[ "${#\#(variable)}" -le \#(sessionTokenByteCap) ] || \#(variable)="""#
  }

  private static let sessionMetadataSnippet =
    #"__me=""; [ -n "$__model" ] && __me="$__me;\#(modelField)=$__model"; "#
    + #"[ -n "$__effort" ] && __me="$__me;\#(effortField)=$__effort""#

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
      effortFromHookInputSnippet, givenEffortSnippet, sessionMetadataSnippet,
    ]
    .joined(separator: "; ")
  }

  static func sessionStartProbeShell() -> String {
    [
      readStdinSnippet, transcriptPathSnippet, noSessionIDSnippet, transcriptProbeSnippet,
      modelFromHookInputSnippet, startingEffortSnippet, givenEffortSnippet, sessionMetadataSnippet,
      accountFolderAndTranscriptSnippet,
    ]
    .joined(separator: "; ")
  }
}
