import CryptoKit
import Foundation
import OrbeRemoteWire
import os

struct RelayProgram {
  struct Upload {
    let contentType: String
    let body: Data
  }

  static var bundledDirectory: URL? {
    guard let directory = BundledResources.root?.appendingPathComponent("relay", isDirectory: true),
      FileManager.default.fileExists(atPath: directory.path)
    else { return nil }
    return directory
  }

  let hash: Data
  private let worker: Data
  private let settings: [String: Any]
  private let module: String

  init(directory: URL) throws {
    worker = try Data(contentsOf: directory.appendingPathComponent("worker.js"))
    let metadata = try Data(contentsOf: directory.appendingPathComponent("metadata.json"))
    guard let settings = try JSONSerialization.jsonObject(with: metadata) as? [String: Any],
      let module = settings["main_module"] as? String
    else { throw CocoaError(.fileReadCorruptFile) }
    self.settings = settings
    self.module = module
    hash = Data(
      SHA256.hash(data: Data(SHA256.hash(data: worker)) + Data(SHA256.hash(data: metadata))))
  }

  static func bundled() -> RelayProgram? {
    guard let directory = bundledDirectory else { return nil }
    do {
      return try RelayProgram(directory: directory)
    } catch {
      Log.remote.error("cannot read the relay: \(Log.errorSummary(error), privacy: .public)")
      return nil
    }
  }

  func upload(accepting macToken: Data, createsRoom: Bool) throws -> Upload {
    var settings = settings
    let bindings = settings["bindings"] as? [[String: Any]] ?? []
    let macTokenHash = Data(SHA256.hash(data: macToken)).base64URL
    settings["bindings"] =
      bindings + [["type": "plain_text", "name": "MAC_TOKEN_HASH", "text": macTokenHash]]
    settings["observability"] = ["enabled": false]
    if createsRoom {
      let classes = bindings.compactMap { $0["class_name"] as? String }
      settings["migrations"] = ["new_tag": "v1", "new_sqlite_classes": classes]
    }

    let boundary = "orbe-" + Data.remoteNonce().base64URL
    var body = Data()
    func add(_ disposition: String, _ type: String, _ content: Data) {
      body += Data(
        """
        --\(boundary)\r
        Content-Disposition: form-data; \(disposition)\r
        Content-Type: \(type)\r
        \r\n
        """.utf8)
      body += content + Data("\r\n".utf8)
    }
    add(
      #"name="metadata""#, "application/json", try JSONSerialization.data(withJSONObject: settings))
    add(#"name="\#(module)"; filename="\#(module)""#, "application/javascript+module", worker)
    body += Data("--\(boundary)--\r\n".utf8)
    return Upload(contentType: "multipart/form-data; boundary=\"\(boundary)\"", body: body)
  }
}
