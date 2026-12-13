import Foundation

nonisolated extension AgentPresenceOSC {
  public static let clearReason = "clear"

  private static let endReasonKey = "reason"

  static func sessionEndReasonShell() -> String {
    [readStdinSnippet, endReasonSnippet, endReasonMetadataSnippet].joined(separator: "; ")
  }

  private static let endReasonSnippet =
    #"__end_reason=$(printf '%s' "$__in" | LC_ALL=C awk -v keys="\#(endReasonKey)" "#
    + #"-v budget=\#(readBudgetThatStillSpotsAnOverLongToken) '\#(notifyExtractAwk)'); "#
    + blankUnlessSessionTokenSnippet(variable: "__end_reason")

  private static let endReasonMetadataSnippet =
    #"__me=""; [ -n "$__end_reason" ] && __me=";\#(endReasonField)=$__end_reason""#
}
