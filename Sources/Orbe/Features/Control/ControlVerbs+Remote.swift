import Foundation

struct DeviceVerb {
  typealias Handler = (ControlServer) -> (Data, Any?, ControlParams, Connection) -> Void

  let params: [String: ControlParamType]
  let handler: Handler

  init(_ params: [String: ControlParamType], _ handler: @escaping Handler) {
    self.params = params
    self.handler = handler
  }

  init(_ handler: @escaping Handler) { self.init([:], handler) }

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
    "answer_request": DeviceVerb(
      ["requestId": .string, "optionId": .string, "text": .string, "answers": .objects],
      answerRequest),
    "cancel_instruction": DeviceVerb(
      ["tabId": .int, "instructionId": .string, "requestId": .string], cancelInstruction),
    "cancel_start": DeviceVerb(["startId": .string, "requestId": .string], cancelStart),
    "dismiss_start": DeviceVerb(["startId": .string], dismissStart),
    "get_start": DeviceVerb(["startId": .string], getStart),
    "list_start_options": DeviceVerb(["workspaceId": .workspaceId], listStartOptions),
    "list_start_sources": DeviceVerb(
      ["workspaceId": .workspaceId, "refresh": .bool], listStartSources),
    "mark_read": DeviceVerb(["tabId": .int, "stateChangedAt": .string], markRead),
    "register_push": DeviceVerb(
      ["token": .string, "environment": .string, "encryptionKey": .string], registerPush),
    "send_instruction": DeviceVerb(
      ["tabId": .int, "text": .string, "requestId": .string, "queue": .bool], sendInstruction),
    "start_conversation": DeviceVerb(
      [
        "workspaceId": .workspaceId, "agent": .string, "prompt": .string, "requestId": .string,
        "source": .string,
      ], startConversation),
    "unregister": DeviceVerb(unregister),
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
