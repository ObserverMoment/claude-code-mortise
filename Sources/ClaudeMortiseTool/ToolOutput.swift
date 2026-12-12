import Foundation

public nonisolated protocol ToolOutput: Encodable {
  var text: String { get }
}
