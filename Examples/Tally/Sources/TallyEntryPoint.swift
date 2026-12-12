import ClaudeMortise

@main
enum TallyEntryPoint {
  static func main() {
    guard MortiseApp.isRunningAsTool else { return TallyApp.main() }

    TallyTool.main()
  }
}
