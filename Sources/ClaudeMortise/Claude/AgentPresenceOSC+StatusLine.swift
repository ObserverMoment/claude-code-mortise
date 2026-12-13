import Foundation

nonisolated extension AgentPresenceOSC {
  static func statusLineShell() -> String {
    [statusFieldsSnippet, statusMetadataSnippet].joined(separator: "; ")
  }

  private static let missingValue = "-"

  // Claude Code's status line input nests both values: "model":{"id":…} and "effort":{"level":…}.
  private static let statusFieldsAwk =
    #"function fv(s,o,k,  i,j){i=index(s,"\""o"\"");if(i==0)return "\#(missingValue)";s=substr(s,i);"#
    + #"i=index(s,"\""k"\"");if(i==0)return "\#(missingValue)";s=substr(s,i+length(k)+2);"#
    + #"if(match(s,/^[ \t\r\n]*:[ \t\r\n]*"/)==0)return "\#(missingValue)";s=substr(s,RLENGTH+1);"#
    + #"j=index(s,"\"");if(j<2)return "\#(missingValue)";return substr(s,1,j-1)}"#
    + #"{d=d $0 "\n"}END{printf "%s %s",fv(d,"\#(modelField)","id"),fv(d,"\#(effortField)","level")}"#

  private static let statusFieldsSnippet =
    #"set -f; set -- $(LC_ALL=C awk '\#(statusFieldsAwk)'); set +f; [ $# -eq 2 ] || set -- - -; "#
    + #"__m=$1; [ "$__m" = \#(missingValue) ] && __m=""; __m=${__m%%\#(contextWindowSuffixPattern)}; "#
    + blankUnlessSessionTokenSnippet(variable: "__m") + "; "
    + #"__e=$2; [ "$__e" = \#(missingValue) ] && __e=""; "#
    + blankUnlessSessionTokenSnippet(variable: "__e")

  private static let statusMetadataSnippet =
    #"__me=""; [ -n "$__m" ] && __me="$__me;\#(modelField)=$__m"; "#
    + #"[ -n "$__e" ] && __me="$__me;\#(effortField)=$__e""#
}
