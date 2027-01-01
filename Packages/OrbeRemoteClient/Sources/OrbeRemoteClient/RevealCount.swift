import Foundation
import OrbeRemoteWire

// 1 つの登録の情報で、番号の計算に使う乱数を明かした回数。相手は乱数を受け取るたびに、番号を 1 つ試せる。
public struct RevealCount: Codable, Equatable, Sendable {
  private static let limit = 3

  public let registrationId: Data
  private var count = 0

  init(registrationId: Data) { self.registrationId = registrationId }

  public var hasReachedLimit: Bool { count >= Self.limit }

  mutating func add() { count += 1 }
  mutating func useUp() { count = Self.limit }
}

extension RevealCount: SecretHolding {}
