public nonisolated enum ShellWord {
  private static let charactersSafeUnquoted = Set(
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:@%+,")

  public static func quoted(_ word: String) -> String {
    guard word.isEmpty || !charactersSafeUnquoted.isSuperset(of: word) else { return word }

    let escaped = word.replacing("'", with: #"'\''"#)
    return "'\(escaped)'"
  }
}
