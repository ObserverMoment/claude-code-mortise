import Carbon
import Foundation
import Testing

@testable import ClaudeMortise

struct QuitEventTests {
  private static func appleEvent(_ eventID: Int) -> NSAppleEventDescriptor {
    NSAppleEventDescriptor(
      eventClass: AEEventClass(kCoreEventClass),
      eventID: AEEventID(eventID),
      targetDescriptor: nil,
      returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
  }

  private static func quit(saving option: Int) -> NSAppleEventDescriptor {
    let event = appleEvent(Int(kAEQuitApplication))
    event.setParam(NSAppleEventDescriptor(enumCode: OSType(option)), forKeyword: QuitEvent.savingOption)
    return event
  }

  @Test func anInstallerQuittingWithoutSavingIsNeverAsked() {
    #expect(QuitEvent.forbidsAsking(Self.quit(saving: Int(kAENo))))
    #expect(!QuitEvent.forbidsAsking(Self.quit(saving: Int(kAEAsk))))
  }

  @Test func loggingOutIsNeverAsked() {
    let event = Self.appleEvent(Int(kAEQuitApplication))
    event.setAttribute(
      NSAppleEventDescriptor(enumCode: OSType(kAELogOut)), forKeyword: QuitEvent.reasonOfALogOutOrShutDown)

    #expect(QuitEvent.forbidsAsking(event))
  }

  @Test func quittingFromTheMenuOrTheDockMayAsk() {
    #expect(!QuitEvent.forbidsAsking(nil))
    #expect(!QuitEvent.forbidsAsking(Self.appleEvent(Int(kAEQuitApplication))))
    #expect(!QuitEvent.forbidsAsking(Self.appleEvent(Int(kAEOpenApplication))))
  }
}
