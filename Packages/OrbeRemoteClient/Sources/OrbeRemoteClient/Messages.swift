import OrbeRemoteWire

struct RequestMessage<Params: Encodable>: Encodable {
  let jsonrpc = "2.0"
  let id: Int
  let method: Verb.RawValue
  let params: Params
}

struct ReceivedMessage: Decodable {
  struct Refusal: Decodable {
    let code: Int
    let message: String
  }

  let id: Int?
  let method: String?
  let error: Refusal?
}

struct ReplyMessage<Value: Decodable>: Decodable {
  let result: Value
}

struct StateChangedMessage: Decodable {
  let params: RemoteStateChange
}

struct Nothing: Codable {}
