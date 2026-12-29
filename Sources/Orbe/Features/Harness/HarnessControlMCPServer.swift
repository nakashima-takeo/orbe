import Foundation

enum HarnessControlMCPServer {
  static let serverName = "orbecontrol"

  static var socketPath: String? { OrbeRuntimeEnv.controlSocketPath }

  static func spec(
    bridgeBinaryPath: String, originEnvironment: [String: String]
  ) -> HarnessACPMCPServer? {
    socketPath.map {
      HarnessACPMCPServer(
        name: serverName, command: bridgeBinaryPath, args: [],
        env: [.init(name: OrbeRuntimeEnv.Marker.sock.rawValue, value: $0)]
          + originEnvironment.map { .init(name: $0.key, value: $0.value) })
    }
  }
}
