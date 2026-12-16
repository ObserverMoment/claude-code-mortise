public nonisolated enum ShellWord {
  private static let scalarsSafeUnquoted = Set(
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:@%+,".unicodeScalars)

  public static func quoted(_ word: String) -> String {
    let isSafeUnquoted = !word.isEmpty && word.unicodeScalars.allSatisfy(scalarsSafeUnquoted.contains)

    return isSafeUnquoted ? word : alwaysQuoted(word)
  }

  // A shell reads bytes, while Swift joins a quote and a following accent into one character that is not a quote.
  static func alwaysQuoted(_ word: String) -> String {
    let escaped = word.unicodeScalars.map { $0 == "'" ? #"'\''"# : String($0) }.joined()

    return "'\(escaped)'"
  }
}
