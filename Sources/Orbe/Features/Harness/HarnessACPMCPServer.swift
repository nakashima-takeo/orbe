import Foundation

/// ACP `session/new`・`session/resume` へ渡す MCP サーバー定義。stdio は `type` を出力せず絶対パスのコマンドを、
/// Streamable HTTP は `type: "http"` と（空でも）`headers` を出力する。
struct HarnessACPMCPServer: Equatable, Sendable {
  struct EnvEntry: Equatable, Sendable {
    let name: String
    let value: String
  }

  struct HTTPHeader: Equatable, Sendable {
    let name: String
    let value: String
  }

  enum Transport: Equatable, Sendable {
    case stdio(command: String, args: [String], env: [EnvEntry])
    case http(url: String, headers: [HTTPHeader])
  }

  let name: String
  let transport: Transport

  init(name: String, transport: Transport) {
    self.name = name
    self.transport = transport
  }

  init(name: String, command: String, args: [String], env: [EnvEntry] = []) {
    self.init(name: name, transport: .stdio(command: command, args: args, env: env))
  }

  static func http(name: String, url: String, headers: [HTTPHeader] = []) -> Self {
    Self(name: name, transport: .http(url: url, headers: headers))
  }

  var isHTTP: Bool {
    if case .http = transport { return true }
    return false
  }

  var jsonValue: HarnessJSONValue {
    switch transport {
    case .stdio(let command, let args, let env):
      .object([
        "name": .string(name),
        "command": .string(command),
        "args": .array(args.map(HarnessJSONValue.string)),
        "env": .array(env.map { .object(["name": .string($0.name), "value": .string($0.value)]) }),
      ])
    case .http(let url, let headers):
      .object([
        "type": .string("http"),
        "name": .string(name),
        "url": .string(url),
        "headers": .array(
          headers.map { .object(["name": .string($0.name), "value": .string($0.value)]) }),
      ])
    }
  }
}

/// `initialize` 応答の `agentCapabilities.mcpCapabilities`。真偽値 `true` の広告だけを対応とみなす。
struct HarnessACPMCPCapabilities: Equatable, Sendable {
  var http = false
}
