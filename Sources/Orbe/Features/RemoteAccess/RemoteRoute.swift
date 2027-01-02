import Foundation
import OrbeRemoteWire

enum RemoteRoute: String, Codable {
  case relay
  case tailscale
}

// つなぎ方ごとの入口。開いている入口は、RemoteAccess が 1 つだけ持つ。
@MainActor
protocol RemoteEntrance: AnyObject {
  var route: RemoteRoute { get }
  var endpoint: RemoteEndpoint? { get }
  var status: RemoteAccess.Status { get }
  // 登録の情報を渡した相手が、すぐにつながれる。
  var isReady: Bool { get }

  func open()
  func update(for secrets: [RegistrationSecret])
  func close()
}

extension RemoteAccess {
  enum RouteChoice: Equatable {
    case use(RemoteRoute)
    case ask
  }

  // 1 台目の登録が済むまでは、進行中の登録が接続方法を持つ。
  var route: RemoteRoute? { contents?.route ?? chosenRoute }

  var routeChoice: RouteChoice {
    if let route = contents?.route { return .use(route) }
    guard offersRelay else { return .use(.tailscale) }
    return isOnTailnet ? .ask : .use(.relay)
  }

  // 中継を設置していなければ、先に設置する。
  func changeRoute(to route: RemoteRoute) throws {
    guard let current = contents?.route, route != current,
      route == .tailscale || relay != nil || devices.isEmpty
    else { return }
    try commit { $0.route = route }
    closeOffer(nil)
    disconnectAll()
    refresh()
    if !devices.isEmpty { offerRegistration() }
  }
}
