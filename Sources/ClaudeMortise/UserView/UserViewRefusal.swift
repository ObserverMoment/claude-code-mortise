import Foundation

public nonisolated struct UserViewRefusal: Error, LocalizedError, Equatable {
  public let errorDescription: String?

  public init(_ reason: String) {
    errorDescription = reason
  }
}
