import Foundation

nonisolated extension AgentPresenceOSC {
  private static let switchedModelField = "to_model"

  static func switchedModelShell() -> String {
    [readStdinSnippet, switchedModelSnippet, switchedModelMetadataSnippet].joined(separator: "; ")
  }

  private static let switchedModelSnippet =
    #"__m=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="\#(switchedModelField)" "#
    + #"-v budget=\#(readBudgetThatStillSpotsAnOverLongToken) '\#(notifyExtractAwk)'); "#
    + #"__m=${__m%%\#(contextWindowSuffixPattern)}; "#
    + blankUnlessSessionTokenSnippet(variable: "__m")

  private static let switchedModelMetadataSnippet = #"__me=""; [ -n "$__m" ] && __me=";\#(modelField)=$__m""#
}
