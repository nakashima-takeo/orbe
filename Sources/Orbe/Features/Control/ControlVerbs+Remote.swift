import Foundation

struct DeviceVerb {
  typealias Handler = (ControlServer) -> (Data, Any?, Connection) -> Void

  let handler: Handler

  func bound(to deviceKey: Data) -> ControlVerb {
    ControlVerb(.connection { server in { id, _, conn in handler(server)(deviceKey, id, conn) } })
  }
}

extension ControlServer {
  static let handshakeVerbs: [String: ControlVerb] = [
    "register": ControlVerb(
      ["name": .string, "deviceKey": .string, "macKey": .string, "proof": .string],
      .connection(register)),
    "hello": ControlVerb(["deviceKey": .string, "deviceNonce": .string], .connection(hello)),
    "authenticate": ControlVerb(["signature": .string], .connection(authenticate)),
  ]

  static let deviceOnlyVerbs = ["unregister": DeviceVerb(handler: unregister)]

  static let verbsOpenToDevices = verbs.filter {
    ["list_workspaces", "list_tabs", "get_tab_text", "read_conversation", "watch_state"]
      .contains($0.key)
  }

  static var deviceVerbNames: [String] {
    (Array(deviceOnlyVerbs.keys) + verbsOpenToDevices.keys).sorted()
  }
}
