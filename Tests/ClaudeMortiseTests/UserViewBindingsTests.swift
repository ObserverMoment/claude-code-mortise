import Foundation
import Testing

@testable import ClaudeMortise

@MainActor
struct UserViewBindingsTests {
  private final class AdjustableTime {
    var now = Date(timeIntervalSince1970: 1_000)
  }

  private let time = AdjustableTime()
  private let bindings: UserViewBindings

  init() {
    let time = time
    bindings = UserViewBindings(app: MortiseApp(name: "Notes", toolName: "notes"), now: { time.now })
  }

  @Test func aSnapshotHoldsTheLatestOfEverythingTheAppReported() {
    let note = UserViewItem(kind: "note", id: "n-1", title: "Shopping")
    bindings.navigated(to: ["Folders", "Inbox"])
    bindings.opened(UserViewItem(kind: "note", id: "n-0"))
    bindings.opened(note)
    bindings.selectionChanged(to: [note])
    bindings.factChanged(label: "Folder", value: "/tmp/inbox")
    bindings.readMoreCommandsChanged(to: [["show", "n-1"]])

    let snapshot = bindings.snapshot()

    #expect(snapshot.appName == "Notes")
    #expect(snapshot.takenAt == time.now)
    #expect(snapshot.screenPath == ["Folders", "Inbox"])
    #expect(snapshot.openItem == note)
    #expect(snapshot.selectedItems == [note])
    #expect(snapshot.facts == [.init(label: "Folder", value: "/tmp/inbox")])
    #expect(snapshot.readMoreCommands == ["notes show n-1"])
    #expect(snapshot.previousScreens.isEmpty)
  }

  @Test func closingAndDeselectingClearWhatWasReported() {
    let note = UserViewItem(kind: "note", id: "n-1")
    bindings.opened(note)
    bindings.selectionChanged(to: [note])

    bindings.opened(nil)
    bindings.selectionChanged(to: [])

    #expect(bindings.snapshot().openItem == nil)
    #expect(bindings.snapshot().selectedItems.isEmpty)
  }

  @Test func goingToAnotherScreenKeepsTheOpenItemAndTheSelection() {
    let note = UserViewItem(kind: "note", id: "n-1")
    bindings.opened(note)
    bindings.selectionChanged(to: [note])

    bindings.navigated(to: ["Elsewhere"])

    #expect(bindings.snapshot().openItem == note)
    #expect(bindings.snapshot().selectedItems == [note])
  }

  @Test func aChangedFactKeepsItsPlaceAndANilValueRemovesIt() {
    bindings.factChanged(label: "Folder", value: "inbox")
    bindings.factChanged(label: "Sync", value: "on")
    bindings.factChanged(label: "Folder", value: "archive")
    #expect(bindings.snapshot().facts.map(\.value) == ["archive", "on"])

    bindings.factChanged(label: "Folder", value: nil)
    bindings.factChanged(label: "Never reported", value: nil)
    #expect(bindings.snapshot().facts.map(\.label) == ["Sync"])
  }

  @Test func leavingAScreenRecordsWhenNewestFirst() {
    bindings.navigated(to: ["First"])
    time.now += 10
    bindings.navigated(to: ["Second"])
    bindings.navigated(to: ["Second"])
    time.now += 10
    bindings.navigated(to: ["Third"])

    let previous = bindings.snapshot().previousScreens

    #expect(
      previous == [
        .init(path: ["Second"], leftAt: Date(timeIntervalSince1970: 1_020)),
        .init(path: ["First"], leftAt: Date(timeIntervalSince1970: 1_010)),
      ])
  }

  @Test func theTrailStaysShort() {
    for number in 0...50 { bindings.navigated(to: ["Screen \(number)"]) }

    let previous = bindings.snapshot().previousScreens

    #expect(previous.count == UserViewBindings.previousScreensKept)
    #expect(previous.first?.path == ["Screen 49"])
  }

  @Test func aReadMoreCommandQuotesWhatAShellWouldRun() {
    bindings.readMoreCommandsChanged(to: [["show", "$(rm -rf x)"]])

    #expect(bindings.snapshot().readMoreCommands == ["notes show '$(rm -rf x)'"])
  }

  @Test func showingReachesTheHandlerOfThatKind() async throws {
    var shown: [String] = []
    bindings.onShowItem(ofKind: "note", describedAs: "A note, by id") { shown.append("note \($0)") }
    bindings.onShowItem(ofKind: "folder", describedAs: "A folder, by name") { shown.append("folder \($0)") }

    try await bindings.showItem(ofKind: "folder", id: "inbox")

    #expect(shown == ["folder inbox"])
  }

  @Test func registeringAKindAgainReplacesItsHandler() async throws {
    var shown: [String] = []
    bindings.onShowItem(ofKind: "note", describedAs: "Old") { _ in shown.append("old") }
    bindings.onShowItem(ofKind: "note", describedAs: "New") { _ in shown.append("new") }

    try await bindings.showItem(ofKind: "note", id: "n-1")

    #expect(shown == ["new"])
    #expect(bindings.showableKinds == [UserViewShowableKind(name: "note", description: "New")])
  }

  @Test func anUnknownKindNamesTheKnownOnes() async {
    bindings.onShowItem(ofKind: "note", describedAs: "A note") { _ in }
    bindings.onShowItem(ofKind: "folder", describedAs: "A folder") { _ in }

    await #expect(
      throws: UserViewRefusal(#"Notes cannot show an item of kind "tag". It can show: note, folder."#)
    ) {
      try await bindings.showItem(ofKind: "tag", id: "red")
    }
  }

  @Test func anAppWithNoHandlersSaysSo() async {
    await #expect(throws: UserViewRefusal("Notes has no items it can show.")) {
      try await bindings.showItem(ofKind: "note", id: "n-1")
    }
  }
}
