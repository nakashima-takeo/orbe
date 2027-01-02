import Foundation
import OrbeRemoteWire
import os

struct RegisteredDevice: Codable {
  var name: String
  let deviceKey: Data
  let linkSecret: RegistrationSecret
  var registeredAt: RemoteTimestamp
  var lastConnectedAt: RemoteTimestamp?
  var push: PushRegistration?
}

struct RemoteAccessFile {
  static let name = "remote-access.json"

  struct Contents: Codable {
    var macId: UUID
    var isEnabled = false
    var route: RemoteRoute?
    var port: UInt16?
    var macKey: MacKey?
    var relay: RelayInstallation?
    var devices: [RegisteredDevice] = []
  }

  let directory: URL
  var checkKey: (MacKey) throws -> Void = { try $0.check() }

  private var url: URL { directory.appendingPathComponent(Self.name) }

  func read(macId: UUID) -> Contents {
    let empty = Contents(macId: macId)
    guard let data = try? Data(contentsOf: url) else { return empty }
    do {
      var contents = try JSONDecoder().decode(Contents.self, from: data)
      guard contents.macId == macId else {
        try? FileManager.default.removeItem(at: url)
        return empty
      }
      if let macKey = contents.macKey { try checkKey(macKey) }
      // 接続方法を保存しない版で登録したデバイスは、Tailscale でつながる。
      if contents.route == nil, !contents.devices.isEmpty { contents.route = .tailscale }
      return contents
    } catch {
      Log.remote.error(
        """
        cannot read \(Self.name, privacy: .public) (\(url.path, privacy: .private)): \
        \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      return empty
    }
  }

  func write(_ contents: Contents) throws {
    try PrivateFile.write(JSONEncoder().encode(contents), to: url)
  }
}
