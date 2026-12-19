import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス設定 DB ストア（`HarnessConfigStore` / `HarnessConfigPersistence` / `HarnessConfigDatabase`）
/// の永続往復・名前空間分離・入力検証・`ORBE_STATE_DIR` 隔離を守る。
///
/// 壊れると何が起きるか: 再起動後にリポジトリ信頼記録が失われる、不正な優先順や温存が保存されて次回起動で
/// DB ごと退避される、退避時に会話 DB まで巻き込まれる、または運転中破損時に旧信頼キャッシュが残留して
/// 信頼取消ができなくなる。
@MainActor
final class HarnessConfigStoreTests: OrbeTestCase {
  nonisolated static let baseTime = Date(timeIntervalSince1970: 1_800_000_000.1234)
  nonisolated static let laterTime = Date(timeIntervalSince1970: 1_800_000_050.9876)
  nonisolated static let wsA = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
  nonisolated static let wsB = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
  nonisolated static let digest1 = String(repeating: "a", count: 64)
  nonisolated static let digest2 = String(repeating: "b", count: 64)

  /// 信頼記録の upsert・ミリ秒丸め・`revokeTrust`・`(kind, path)` 分離・ソート・再オープン復元を守る。
  func testTrustRecordsRoundTripUpdateRevokeAndIsolateScopeKinds() throws {
    let gitScope = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir("/tmp/repo"))
    let dirScope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/repo"))

    let store = HarnessConfigStore.open()
    XCTAssertTrue(store.isAvailable)
    try store.setTrust(
      scope: gitScope, kind: .skill, name: "review", digestSHA256: Self.digest1, at: Self.baseTime)
    try store.setTrust(
      scope: dirScope, kind: .skill, name: "review", digestSHA256: Self.digest2, at: Self.baseTime)
    try store.setTrust(
      scope: gitScope, kind: .role, name: "model", digestSHA256: Self.digest1, at: Self.baseTime)
    try store.setTrust(
      scope: gitScope, kind: .skill, name: "review", digestSHA256: Self.digest2, at: Self.laterTime)
    XCTAssertEqual(
      store.trustedDigest(scope: gitScope, kind: .skill, name: "review"), Self.digest2)
    XCTAssertTrue(try store.revokeTrust(scope: dirScope, kind: .skill, name: "review"))
    XCTAssertFalse(try store.revokeTrust(scope: dirScope, kind: .skill, name: "review"))
    store.close()

    let reopened = HarnessConfigStore.open()
    defer { reopened.close() }
    let records = reopened.trustRecords()
    XCTAssertEqual(records.count, 2)
    XCTAssertEqual(records.map(\.kind), [.role, .skill], "決定論的昇順")
    XCTAssertEqual(records[1].digestSHA256, Self.digest2)
    XCTAssertEqual(
      records[1].trustedAt, HarnessConfigPersistence.storedInstant(Self.laterTime),
      "ミリ秒丸めで DB 往復一致")
    XCTAssertNil(reopened.trustedDigest(scope: dirScope, kind: .skill, name: "review"))
  }

  /// `repository_trust` は NFC・NFD スコープを生 UTF-8 で共存させ、再オープンで誤退避せず、
  /// 片方の取消が他方へ波及せず、一覧を生 UTF-8 バイト昇順で返す。
  func testTrustRecordsIsolateAndSortNfcNfdScopesByRawUtf8() throws {
    let nfc = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir("/tmp/\u{304C}/.git"))
    let nfd = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir("/tmp/\u{304B}\u{3099}/.git"))
    let folder = TestScratch.caseDir.appendingPathComponent(
      "trust-nfc-nfd/config", isDirectory: true)

    let store = HarnessConfigStore.open(folder: folder)
    try store.setTrust(
      scope: nfc, kind: .skill, name: "deploy", digestSHA256: Self.digest1, at: Self.baseTime)
    try store.setTrust(
      scope: nfd, kind: .skill, name: "deploy", digestSHA256: Self.digest2, at: Self.baseTime)
    XCTAssertEqual(store.trustedDigest(scope: nfc, kind: .skill, name: "deploy"), Self.digest1)
    XCTAssertEqual(store.trustedDigest(scope: nfd, kind: .skill, name: "deploy"), Self.digest2)
    // U+304B (E3 81 8B) < U+304C (E3 81 8C) のため生 UTF-8 昇順は NFD が先。
    XCTAssertEqual(
      store.trustRecords().map { Array($0.scope.path.utf8) },
      [Array(nfd.path.utf8), Array(nfc.path.utf8)],
      "trustRecords は生 UTF-8 バイト昇順")
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    XCTAssertEqual(try quarantinedNames(for: folder), [], "NFC/NFD 共存で誤退避しない")
    XCTAssertEqual(reopened.trustedDigest(scope: nfc, kind: .skill, name: "deploy"), Self.digest1)
    XCTAssertEqual(reopened.trustedDigest(scope: nfd, kind: .skill, name: "deploy"), Self.digest2)
    XCTAssertTrue(try reopened.revokeTrust(scope: nfd, kind: .skill, name: "deploy"))
    XCTAssertFalse(try reopened.revokeTrust(scope: nfd, kind: .skill, name: "deploy"))
    XCTAssertEqual(reopened.trustedDigest(scope: nfc, kind: .skill, name: "deploy"), Self.digest1)
    reopened.close()

    let afterRevoke = HarnessConfigStore.open(folder: folder)
    defer { afterRevoke.close() }
    XCTAssertNil(afterRevoke.trustedDigest(scope: nfd, kind: .skill, name: "deploy"))
    XCTAssertEqual(
      afterRevoke.trustedDigest(scope: nfc, kind: .skill, name: "deploy"), Self.digest1)
  }

  /// 書込時バリデーションが不正名・予約スキル名 `model`・不正 SHA-256・不正な優先順・不正なプール ID を拒否し、
  /// 状態を変えない。
  func testWriteValidationRejectsInvalidInputsWithoutMutatingState() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let scope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/val"))

    assertStoreError(
      try store.setTrust(scope: scope, kind: .skill, name: "model", digestSHA256: Self.digest1),
      .invalidTargetName("model"))
    assertStoreError(
      try store.setTrust(scope: scope, kind: .role, name: "Bad", digestSHA256: Self.digest1),
      .invalidTargetName("Bad"))
    assertStoreError(
      try store.setTrust(
        scope: scope, kind: .skill, name: "ok", digestSHA256: String(repeating: "A", count: 64)),
      .invalidDigest(String(repeating: "A", count: 64)))
    assertStoreError(
      try store.setTrust(scope: scope, kind: .skill, name: "ok", digestSHA256: "short"),
      .invalidDigest("short"))

    let valid = HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6")
    assertStoreError(
      try store.setRoleFallbackPriority([valid], for: "Bad", scope: .global),
      .invalidRoleName("Bad"))
    assertStoreError(
      try store.setGlobalFallbackPriority([valid, valid], scope: .global), .invalidFallbackChain)
    let tooLong = (0...HarnessFallbackCandidate.maxChainCount).map {
      HarnessFallbackCandidate(kind: .codex, model: "m\($0)")
    }
    assertStoreError(
      try store.setGlobalFallbackPriority(tooLong, scope: .global), .invalidFallbackChain)

    let maxModel = String(repeating: "あ", count: 256)
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: maxModel)], for: "model", scope: .global)
    XCTAssertEqual(store.snapshot().fallback.globalRoleChains["model"]?.first?.model, maxModel)

    for badModel in ["", " lead", "trail ", maxModel + "い", "a\tb", "a\nb", "a\u{202E}b"] {
      assertStoreError(
        try store.setGlobalFallbackPriority(
          [HarnessFallbackCandidate(kind: .claude, model: badModel)], scope: .global),
        .invalidModel(badModel))
      assertStoreError(
        try store.recordManualSelection(kind: .claude, model: badModel), .invalidModel(badModel))
    }
    for badPool in ["", " plan", "extra_usage", "credits", "a\u{200B}b"] {
      assertStoreError(
        try store.setPoolReserved(true, kind: .claude, poolId: badPool), .invalidPoolId(badPool))
    }
    XCTAssertEqual(store.trustRecords(), [])
    XCTAssertEqual(store.snapshot().fallback.globalChain, [])
    XCTAssertNil(store.lastManualSelection())
    XCTAssertTrue(store.snapshot().fallback.reservedPools.isEmpty)
  }

  /// `folderOverride` 未設定時は `ORBE_STATE_DIR/harness/config` を指し、会話 DB と分離される。
  func testFolderRespectsOrbeStateDirIsolation() {
    let savedOverride = HarnessConfigPersistence.folderOverride
    let savedEnv = ProcessInfo.processInfo.environment["ORBE_STATE_DIR"]
    let customState = TestScratch.caseDir.appendingPathComponent("custom-state", isDirectory: true)
    setenv("ORBE_STATE_DIR", customState.path, 1)
    HarnessConfigPersistence.folderOverride = nil
    defer {
      HarnessConfigPersistence.folderOverride = savedOverride
      if let savedEnv { setenv("ORBE_STATE_DIR", savedEnv, 1) } else { unsetenv("ORBE_STATE_DIR") }
    }
    XCTAssertEqual(
      HarnessConfigPersistence.folder?.path,
      customState.appendingPathComponent("harness/config").path)
  }

  func quarantinedNames(for folder: URL) throws -> [String] {
    let parent = folder.deletingLastPathComponent()
    guard FileManager.default.fileExists(atPath: parent.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: parent.path)
      .filter { $0.hasPrefix("config-broken-") }
      .sorted()
  }

  func assertStoreError<T>(
    _ expression: @autoclosure () throws -> T,
    _ expected: HarnessConfigStoreError,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    do {
      _ = try expression()
      XCTFail("期待エラー \(expected) が発生しなかった", file: file, line: line)
    } catch let error as HarnessConfigStoreError {
      XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
      XCTFail("想定外エラー: \(error)", file: file, line: line)
    }
  }
}
