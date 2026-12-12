import Foundation

public nonisolated struct ToolFailure: Error, LocalizedError, Equatable {
  public let errorDescription: String?

  public init(_ message: String) {
    errorDescription = message
  }
}
