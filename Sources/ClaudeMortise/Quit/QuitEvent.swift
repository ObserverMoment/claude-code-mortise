import Carbon
import Foundation

public nonisolated enum QuitEvent {
  static let reasonOfALogOutOrShutDown = AEKeyword(kAEQuitReason)
  static let savingOption = AEKeyword(keyAESaveOptions)

  // An installer quits its app with `quit saving no`, and macOS says why when it logs out, restarts or shuts down.
  public static func forbidsAsking(_ event: NSAppleEventDescriptor?) -> Bool {
    guard let event, event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEQuitApplication)
    else { return false }

    let isLoggingOutOrShuttingDown = event.attributeDescriptor(forKeyword: reasonOfALogOutOrShutDown) != nil
    let isAskedNotToSave = event.paramDescriptor(forKeyword: savingOption)?.enumCodeValue == OSType(kAENo)
    return isLoggingOutOrShuttingDown || isAskedNotToSave
  }
}
