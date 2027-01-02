import Foundation
import OrbeRemoteWire

struct RelayInstallation: Codable, Equatable {
  struct Account: Codable, Equatable {
    let id: String
    let name: String
  }

  let url: URL
  let token: Data
  let account: Account
  let programHash: Data
}

extension RelayInstallation: SecretHolding {}
