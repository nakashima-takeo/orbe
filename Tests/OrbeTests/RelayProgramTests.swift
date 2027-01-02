import CryptoKit
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class RelayProgramTests: OrbeTestCase {
  func testTheUploadAddsTheTokenHashAndTurnsOffObservability() throws {
    let token = Data(repeating: 3, count: 32)
    let upload = try RelayProgram.forTest().upload(accepting: token, createsRoom: false)
    let parsed = try Upload(upload.body)
    XCTAssertEqual(
      upload.contentType, "multipart/form-data; boundary=\"\(parsed.boundary)\"")
    XCTAssertEqual(parsed.settings["main_module"] as? String, "worker.js")
    XCTAssertEqual(parsed.settings["observability"] as? NSDictionary, ["enabled": false])
    XCTAssertEqual(
      parsed.settings["bindings"] as? NSArray,
      [
        ["type": "durable_object_namespace", "name": "ROOM", "class_name": "Room"],
        [
          "type": "plain_text", "name": "MAC_TOKEN_HASH",
          "text": Data(SHA256.hash(data: token)).base64URL,
        ],
      ])
    XCTAssertEqual(
      parsed.worker,
      try Data(contentsOf: RelayProgram.sourceDirectory.appendingPathComponent("worker.js")))
    XCTAssertFalse(upload.body.contains(token), "トークンそのものは送らない")
  }

  func testTheHashChangesWithEitherFile() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("relay")
    try FileManager.default.copyItem(at: RelayProgram.sourceDirectory, to: folder)
    var hashes = [try RelayProgram(directory: folder).hash]
    for name in ["worker.js", "metadata.json"] {
      let file = folder.appendingPathComponent(name)
      try (Data(contentsOf: file) + Data("\n".utf8)).write(to: file)
      hashes.append(try RelayProgram(directory: folder).hash)
    }
    XCTAssertEqual(Set(hashes).count, 3)
    XCTAssertEqual(hashes[0], try RelayProgram.forTest().hash)
  }
}

struct Upload {
  let boundary: String
  let settings: [String: Any]
  let worker: Data

  init(_ body: Data) throws {
    let end = try XCTUnwrap(body.range(of: Data("\r\n".utf8)))
    let first = try XCTUnwrap(String(bytes: body[..<end.lowerBound], encoding: .utf8))
    boundary = String(first.dropFirst(2))
    var parts: [String: Data] = [:]
    var rest = body[end.upperBound...]
    while let next = rest.range(of: Data("\r\n--\(boundary)".utf8)) {
      let part = rest[..<next.lowerBound]
      let blank = try XCTUnwrap(part.range(of: Data("\r\n\r\n".utf8)))
      parts[String(bytes: part[..<blank.lowerBound], encoding: .utf8) ?? ""] =
        Data(part[blank.upperBound...])
      rest = rest[next.upperBound...].dropFirst(2)
    }
    settings = try XCTUnwrap(
      JSONSerialization.jsonObject(
        with: XCTUnwrap(
          parts[
            "Content-Disposition: form-data; name=\"metadata\"\r\nContent-Type: application/json"]))
        as? [String: Any])
    worker = try XCTUnwrap(
      parts[
        "Content-Disposition: form-data; name=\"worker.js\"; filename=\"worker.js\"\r\n"
          + "Content-Type: application/javascript+module"])
    XCTAssertEqual(parts.count, 2)
    XCTAssertEqual(Data(rest), Data("\r\n".utf8))
  }

  var macTokenHash: String? {
    (settings["bindings"] as? [[String: String]])?
      .first { $0["name"] == "MAC_TOKEN_HASH" }?["text"]
  }
}

extension RelayProgram {
  static let sourceDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("relay")

  static func forTest() throws -> RelayProgram { try RelayProgram(directory: sourceDirectory) }
}
