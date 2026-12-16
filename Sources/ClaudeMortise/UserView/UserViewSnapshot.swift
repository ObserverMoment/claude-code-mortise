import Foundation

public nonisolated struct UserViewSnapshot: Codable, Equatable, Sendable {
  public struct Fact: Codable, Equatable, Sendable {
    public let label: String
    public let value: String
  }

  public struct PreviousScreen: Codable, Equatable, Sendable {
    public let path: [String]
    public let leftAt: Date
  }

  public let appName: String
  public let takenAt: Date
  public let screenPath: [String]
  public let openItem: UserViewItem?
  public let selectedItems: [UserViewItem]
  public let facts: [Fact]
  public let readMoreCommands: [String]
  public let previousScreens: [PreviousScreen]
}
