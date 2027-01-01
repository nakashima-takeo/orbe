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
    var port: UInt16?
    var macKey: MacKey?
    var devices: [RegisteredDevice] = []
  }

  let directory: URL

  private var url: URL { directory.appendingPathComponent(Self.name) }

  func read(macId: UUID) -> Contents {
    let empty = Contents(macId: macId)
    guard let data = try? Data(contentsOf: url) else { return empty }
    let contents: Contents
    do {
      contents = try JSONDecoder().decode(Contents.self, from: data)
    } catch {
      Log.remote.error(
        """
        cannot read \(Self.name, privacy: .public) (\(url.path, privacy: .private)): \
        \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      return empty
    }
    guard contents.macId == macId else {
      try? FileManager.default.removeItem(at: url)
      return empty
    }
    return contents
  }

  func write(_ contents: Contents) throws {
    try PrivateFile.write(JSONEncoder().encode(contents), to: url)
  }
}
