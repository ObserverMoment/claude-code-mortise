import ClaudeMortise
import Foundation

nonisolated enum TallyChange: Equatable {
  case add(Int)
  case reset

  private static let addHost = "add"
  private static let resetHost = "reset"
  private static let amountName = "amount"

  init?(url: URL) {
    guard url.scheme == MortiseApp.host.toolName else { return nil }

    switch url.host() {
    case Self.addHost:
      let amount = URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first { $0.name == Self.amountName }?.value
        .flatMap(Int.init)
      guard let amount, amount > 0 else { return nil }

      self = .add(amount)

    case Self.resetHost:
      self = .reset

    default:
      return nil
    }
  }

  var deeplink: String {
    var components = URLComponents()
    components.scheme = MortiseApp.host.toolName

    switch self {
    case .add(let amount):
      components.host = Self.addHost
      components.queryItems = [URLQueryItem(name: Self.amountName, value: String(amount))]

    case .reset:
      components.host = Self.resetHost
    }

    return components.string ?? ""
  }

  func applied(to count: Int) -> Int? {
    switch self {
    case .add(let amount):
      let (sum, overflowed) = count.addingReportingOverflow(amount)
      return overflowed ? nil : sum

    case .reset:
      return 0
    }
  }
}
