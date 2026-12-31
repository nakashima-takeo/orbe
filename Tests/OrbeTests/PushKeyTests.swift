import CryptoKit
import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class PushKeyTests: OrbeTestCase {
  static func keyFile(
    _ name: String = "AuthKey_AB12CD34EF.p8",
    _ key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()
  ) throws -> URL {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    try Data(key.pemRepresentation.utf8).write(to: url)
    return url
  }

  private func makeStore() -> PushKeyStore { PushKeyStore(directory: TestScratch.caseDir) }

  private var savedFile: URL {
    TestScratch.caseDir.appendingPathComponent(PushKeyStore.fileName)
  }

  func testAnImportedKeySurvivesARestartInAPrivateFileUntilItIsDeleted() throws {
    let store = makeStore()
    XCTAssertNil(store.key)
    var changes = 0
    store.onChange = { changes += 1 }

    let first = try Self.keyFile()
    try store.importKey(from: first)
    XCTAssertEqual(store.key?.id, "AB12CD34EF")
    XCTAssertTrue(FileManager.default.fileExists(atPath: first.path), "元のファイルに触った")
    let mode = try FileManager.default.attributesOfItem(atPath: savedFile.path)[.posixPermissions]
    XCTAssertEqual(mode as? Int, 0o600)
    XCTAssertEqual(makeStore().key, store.key)

    try store.importKey(from: Self.keyFile("AuthKey_ZZ99ZZ99ZZ (1).p8"))
    XCTAssertEqual(makeStore().key?.id, "ZZ99ZZ99ZZ", "名前の後ろに付いた文字を読み込んだ")
    try store.delete()
    XCTAssertNil(store.key)
    XCTAssertNil(makeStore().key)
    XCTAssertEqual(changes, 3)
  }

  func testAKeyWhoseFileIsAlreadyGoneCanBeDeleted() throws {
    let store = makeStore()
    try store.importKey(from: Self.keyFile())
    try FileManager.default.removeItem(at: savedFile)
    try store.delete()
    XCTAssertNil(store.key, "保存したファイルが無いと、鍵を使い続ける")
  }

  func testAFileThatCannotBeUsedLeavesTheCurrentKey() throws {
    let store = makeStore()
    try store.importKey(from: Self.keyFile())
    let current = store.key
    store.onChange = { XCTFail("取り込んでいないのに、替わったと伝えた") }

    for name in ["key.p8", "AuthKey_AB12.p8", "AuthKey_ab12cd34ef.p8", "AuthKey_ＡＢ12CD34EF.p8"] {
      XCTAssertThrowsError(try store.importKey(from: Self.keyFile(name)), name) {
        XCTAssertEqual($0 as? PushKey.ImportFailure, .unknownId, name)
      }
    }
    let secret = "-----BEGIN PRIVATE KEY-----\nc2VjcmV0\n-----END PRIVATE KEY-----"
    let broken = TestScratch.caseDir.appendingPathComponent("AuthKey_XX12CD34EF.p8")
    try Data(secret.utf8).write(to: broken)
    XCTAssertThrowsError(try store.importKey(from: broken)) {
      XCTAssertEqual($0 as? PushKey.ImportFailure, .unreadable)
    }

    let other = try Self.keyFile("AuthKey_YY12CD34EF.p8")
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    XCTAssertThrowsError(try store.importKey(from: other), "保存できない")
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    XCTAssertEqual(store.key, current)
    XCTAssertEqual(makeStore().key, current)
  }

  func testTheTokenIsSignedWithTheKeyAndNamesTheKeyAndTheTeam() throws {
    let signer = P256.Signing.PrivateKey()
    let key = try PushKey(contentsOf: Self.keyFile("AuthKey_AB12CD34EF.p8", signer))
    let issuedAt = Date(timeIntervalSince1970: 1_798_697_842.9)
    let parts = try key.token(teamId: "TEAM000000", issuedAt: issuedAt)
      .split(separator: ".").map(String.init)
    XCTAssertEqual(parts.count, 3)

    XCTAssertEqual(
      parts.prefix(2).map(\.self),
      [
        #"{"alg":"ES256","kid":"AB12CD34EF"}"#, #"{"iat":1798697842,"iss":"TEAM000000"}"#,
      ].map { Data($0.utf8).base64URL })
    let base64 = parts[2].replacing("-", with: "+").replacing("_", with: "/") + "=="
    let signature = try P256.Signing.ECDSASignature(
      rawRepresentation: XCTUnwrap(Data(base64Encoded: base64)))
    XCTAssertTrue(
      signer.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
  }
}
