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
  // 中継が無いと分かったときだけ true。次に中継から返事があるまで、再起動しても残す。
  var isMissing: Bool?
}

extension RelayInstallation: SecretHolding {}
