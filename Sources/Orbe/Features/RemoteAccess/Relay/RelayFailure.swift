import Foundation

enum RelayFailure: Error, Equatable {
  case receiverFailed(String)
  case authorizationDenied
  case authorizationTimedOut
  case noAccount
  case severalAccounts
  case accountNotAuthorized(name: String)
  case unknownRelay
  case unreachable
  case rejected(CloudflareRejection)
  case notSaved(String)

  init(_ error: any Error) {
    self =
      switch error {
      case let failure as RelayFailure: failure
      case let rejection as CloudflareRejection: .rejected(rejection)
      default: .unreachable
      }
  }
}

extension RelayFailure: LogPublicError {
  var logPublicSummary: String {
    switch self {
    case .receiverFailed: "receiverFailed"
    case .authorizationDenied: "authorizationDenied"
    case .authorizationTimedOut: "authorizationTimedOut"
    case .noAccount: "noAccount"
    case .severalAccounts: "severalAccounts"
    case .accountNotAuthorized: "accountNotAuthorized"
    case .unknownRelay: "unknownRelay"
    case .unreachable: "unreachable"
    case .rejected(let rejection): "rejected HTTP \(rejection.status ?? 0)"
    case .notSaved: "notSaved"
    }
  }
}
