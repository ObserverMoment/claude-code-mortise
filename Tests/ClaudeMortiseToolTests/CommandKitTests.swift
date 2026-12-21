import ArgumentParser
import Foundation
import Testing

@testable import ClaudeMortise
@testable import ClaudeMortiseTool

struct CommandKitTests {
  @Test func aChangeThatDeletesOrSpendsNeedsConfirm() throws {
    #expect(throws: ToolFailure.self) { try ConfirmOption.parse([]).require(for: "Delete the note") }
    try ConfirmOption.parse(["--confirm"]).require(for: "Delete the note")
  }

  @Test func textOutputCannotDriveTheTerminal() {
    let clipboardWrite = "Done\u{1B}]52;c;ZXZpbA==\u{07}\n\tnext\u{9B}"

    let printed = JSONOutputOption.withoutTerminalControls(clipboardWrite)

    #expect(printed == "Done\u{FFFD}]52;c;ZXZpbA==\u{FFFD}\n\tnext\u{FFFD}")
  }

  @Test func theSkillIsBuiltFromEveryCommandsHelp() {
    let skill = SkillDocument.make(for: Notes.self, app: MortiseApp(name: "Notes", toolName: "notes"))

    #expect(skill.hasPrefix("---\nname: notes\ndescription: "))
    #expect(skill.contains("\n## notes\n"))
    #expect(skill.contains("\n## notes add\n"))
    #expect(skill.contains("\n## notes delete\n"))
    #expect(skill.contains("--dry-run"))
    #expect(skill.contains("--confirm"))
  }

  @Test func thePluginBuiltFromACommandCarriesItsExtraHooks() throws {
    let app = MortiseApp(name: "Notes", toolName: "notes")
    let extraHooks = ["SessionStart": ["printf 'hello'"]]

    let plugin = try MortisePlugin(app: app, tool: Notes.self, extraHooks: extraHooks)

    let skill = SkillDocument.make(for: Notes.self, app: app)
    #expect(plugin == (try MortisePlugin(app: app, skill: skill, extraHooks: extraHooks)))
    #expect(plugin != (try MortisePlugin(app: app, skill: skill)))
  }

  @Test func thePluginBuiltFromACommandForHeadlessSessionsIsTheHeadlessOne() throws {
    let app = MortiseApp(name: "Notes", toolName: "notes")

    let plugin = try MortisePlugin(app: app, tool: Notes.self, for: .headless)

    let skill = SkillDocument.make(for: Notes.self, app: app)
    #expect(plugin == (try MortisePlugin(app: app, skill: skill, for: .headless)))
    #expect(plugin != (try MortisePlugin(app: app, skill: skill)))
  }

  private struct Notes: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Work with notes.", subcommands: [Add.self, Delete.self])
  }

  private struct Add: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Add a note.")

    @Argument(help: "The note's text.") var text: String
    @OptionGroup var dryRun: DryRunOption
    @OptionGroup var output: JSONOutputOption
  }

  private struct Delete: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Delete a note.")

    @Argument(help: "The note's number.") var number: Int
    @OptionGroup var confirm: ConfirmOption
  }
}
