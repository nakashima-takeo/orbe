import Foundation

struct DeviceVerb {
  typealias Handler = (ControlServer) -> (Data, Any?, ControlParams, Connection) -> Void

  let params: [String: ControlParamType]
  let handler: Handler

  init(_ params: [String: ControlParamType], _ handler: @escaping Handler) {
    self.params = params
    self.handler = handler
  }

  func bound(to deviceKey: Data) -> ControlVerb {
    ControlVerb(
      params,
      .connection { server in
        { id, params, conn in handler(server)(deviceKey, id, params, conn) }
      })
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

  static let deviceOnlyVerbs = [
    "unregister": DeviceVerb([:], unregister),
    "answer_request": DeviceVerb(
      ["requestId": .string, "optionId": .string, "answers": .objects], answerRequest),
  ]

  static let verbsOpenToDevices = verbs.filter {
    [
      "list_workspaces", "list_tabs", "get_tab_text", "read_conversation", "watch_state",
      "get_request",
    ].contains($0.key)
  }

  static var deviceVerbNames: [String] {
    (Array(deviceOnlyVerbs.keys) + verbsOpenToDevices.keys).sorted()
  }
}
